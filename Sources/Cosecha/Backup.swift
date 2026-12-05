import AppKit
import Foundation
import Observation

enum BackupLocation: String, CaseIterable, Identifiable {
    case applicationSupport, iCloudDrive, custom
    var id: String { rawValue }

    var title: String {
        switch self {
        case .applicationSupport: "Next to the database"
        case .iCloudDrive: "iCloud Drive"
        case .custom: "Custom folder…"
        }
    }

    static var iCloudDriveRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
    }

    static var iCloudDriveAvailable: Bool {
        FileManager.default.fileExists(atPath: iCloudDriveRoot.path)
    }
}

/// Daily copies of the SQLite database, keeping the newest N.
@MainActor
@Observable
final class BackupManager {
    private let store: Store
    private let settings: AppSettings
    private(set) var lastError: String?
    @ObservationIgnored private var timer: Timer?

    static let interval: TimeInterval = 24 * 3600
    static let filePrefix = "cosecha-backup-"

    init(store: Store, settings: AppSettings) {
        self.store = store
        self.settings = settings
    }

    var folder: URL {
        switch settings.backupLocation {
        case .applicationSupport:
            return defaultFolder
        case .iCloudDrive:
            return BackupLocation.iCloudDriveRoot.appendingPathComponent("Cosecha Backups", isDirectory: true)
        case .custom:
            return settings.customBackupPath.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? defaultFolder
        }
    }

    private var defaultFolder: URL {
        URL(fileURLWithPath: store.databasePath).deletingLastPathComponent()
            .appendingPathComponent("Backups", isDirectory: true)
    }

    /// Lets the user pick a folder; returns false if they cancelled.
    @discardableResult
    func chooseCustomFolder() -> Bool {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use for Backups"
        panel.directoryURL = folder
        NSApp.bringToFront()
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        settings.customBackupPath = url.path
        settings.backupLocation = .custom
        return true
    }

    /// Checks on launch and then hourly whether a backup is due.
    func start() {
        backUpIfDue()
        let timer = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.backUpIfDue() }
        }
        timer.tolerance = 300
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func backUpIfDue(now: Date = Date()) {
        guard settings.backupsEnabled, store.databasePath != ":memory:" else { return }
        if let last = settings.lastBackupAt, now.timeIntervalSince(last) < Self.interval, last <= now { return }
        backUpNow(now: now)
    }

    @discardableResult
    func backUpNow(now: Date = Date()) -> URL? {
        do {
            let url = try Self.backup(store: store, to: folder, keep: settings.backupsToKeep, now: now)
            settings.lastBackupAt = now
            lastError = nil
            return url
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    func showInFinder() {
        let folder = self.folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let newest = Self.backups(in: folder).first {
            NSWorkspace.shared.activateFileViewerSelecting([newest])
        } else {
            NSWorkspace.shared.open(folder)
        }
    }

    // MARK: - File handling (static for tests)

    static func backup(store: Store, to folder: URL, keep: Int, now: Date) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var url = folder.appendingPathComponent(fileName(for: now))
        var counter = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent(fileName(for: now, suffix: "-\(counter)"))
            counter += 1
        }
        try store.backup(to: url)
        try prune(folder, keep: keep)
        return url
    }

    static func fileName(for date: Date, suffix: String = "") -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return filePrefix + String(format: "%04d-%02d-%02d-%02d%02d%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0,
                                   c.hour ?? 0, c.minute ?? 0, c.second ?? 0) + suffix + ".sqlite"
    }

    /// Cosecha's own backups in `folder`, newest first. Other files are never touched.
    static func backups(in folder: URL) -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.lastPathComponent.hasPrefix(filePrefix) && $0.pathExtension == "sqlite" }
            // Compare without ".sqlite" so "…-120000-2" sorts after its same-second twin "…-120000".
            .sorted { $0.deletingPathExtension().lastPathComponent > $1.deletingPathExtension().lastPathComponent }
    }

    static func prune(_ folder: URL, keep: Int) throws {
        for old in backups(in: folder).dropFirst(max(1, keep)) {
            try FileManager.default.removeItem(at: old)
        }
    }
}
