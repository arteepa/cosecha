import AppKit
import SwiftUI

@main
struct CosechaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let store = AppState.store

    var body: some Scene {
        MenuBarExtra {
            PopoverView()
                .environment(store)
                .environment(AppState.settings)
                .environment(AppState.requests)
                .environment(AppState.manage)
        } label: {
            MenuBarLabel(store: store, settings: AppState.settings)
        }
        .menuBarExtraStyle(.window)

        Window("Cosecha", id: ManageView.windowId) {
            ManageView()
                .environment(store)
                .environment(AppState.settings)
                .environment(AppState.backups)
                .environment(AppState.manage)
        }
        .defaultSize(width: 820, height: 560)
        .windowResizability(.contentMinSize)

        Window("Reports", id: ReportsView.windowId) {
            ReportsView()
                .environment(store)
                .environment(AppState.settings)
                .environment(AppState.manage)
        }
        .defaultSize(width: 1000, height: 680)
        .windowResizability(.contentMinSize)
    }
}

@MainActor
enum AppState {
    static let store = Store.makeDefault()
    static let settings = AppSettings()
    static let requests = PopoverRequests()
    static let manage = ManageNavigation()
    static let backups = BackupManager(store: store, settings: settings)
}

struct MenuBarLabel: View {
    let store: Store
    let settings: AppSettings

    var body: some View {
        let seconds = store.summary.today
        let amount = store.todayAmount(defaultRate: settings.defaultHourlyRate)
        if store.running == nil && seconds < 1 && amount <= 0 {
            Image(systemName: "clock")
        } else {
            // The status bar draws label Text in its own proportional font and ignores
            // .monospacedDigit(), so the item jittered every second. Drawing the icon and
            // the text into one image with tabular digits keeps its width fixed.
            // The text is everything tracked today (running timer included) and what it bills.
            Image(nsImage: MenuBarIcon.image(running: store.running != nil, text: Self.text(
                seconds: seconds, amount: amount, currency: settings.currencyCode)))
        }
    }

    /// "2:15:06 · $450", or just the time when nothing billable has a rate.
    static func text(seconds: Double, amount: Double, currency: String) -> String {
        let time = DurationText.format(seconds)
        guard amount > 0 else { return time }
        return "\(time) · \(MoneyText.format(amount, currency: currency, wholeUnits: true))"
    }
}

/// Menu bar glyph followed by today's totals. While a timer runs the glyph is the timer
/// symbol with a green "live" dot in its corner; otherwise it is a plain clock. Menu bar
/// labels are drawn as monochrome templates, so the color only survives in a non-template
/// image; the glyph and text are drawn in black or white to match the menu bar's
/// appearance at draw time.
enum MenuBarIcon {
    static let liveColor = NSColor.systemGreen

    static let glyphSize = NSSize(width: 19, height: 16)
    static let spacing: CGFloat = 4
    static let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)

    /// The glyph followed by `text` ("1:02:03 · $120"). Digits are tabular, so the image
    /// width only changes when the number of characters does (e.g. 9:59:59 → 10:00:00).
    static func image(running: Bool, text clock: String) -> NSImage {
        let textWidth = ceil((clock as NSString).size(withAttributes: [.font: font]).width)
        let height = max(glyphSize.height, ceil(font.ascender - font.descender))
        let size = NSSize(width: glyphSize.width + spacing + textWidth, height: height)
        let image = NSImage(size: size, flipped: false) { rect in
            let ink = inkColor()
            drawGlyph(in: NSRect(x: 0, y: (rect.height - glyphSize.height) / 2,
                                 width: glyphSize.width, height: glyphSize.height), running: running, ink: ink)
            let textY = (rect.height - (font.ascender - font.descender)) / 2
            (clock as NSString).draw(at: NSPoint(x: glyphSize.width + spacing, y: textY),
                                     withAttributes: [.font: font, .foregroundColor: ink])
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = (running ? "Timer running, " : "") + "\(clock) today"
        return image
    }

    private static func inkColor() -> NSColor {
        let isDark = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark ? .white : .black
    }

    private static func drawGlyph(in rect: NSRect, running: Bool, ink: NSColor) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(rect: rect).addClip()
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        if let symbol = NSImage(systemSymbolName: running ? "timer" : "clock", accessibilityDescription: nil)?
            .withSymbolConfiguration(config) {
            let size = symbol.size
            let glyph = NSRect(x: rect.minX, y: rect.minY + (rect.height - size.height) / 2,
                               width: size.width, height: size.height)
            symbol.draw(in: glyph)
            ink.set()
            glyph.fill(using: .sourceAtop)
        }
        guard running else { return }
        // Punch a gap around the dot so it reads as a badge, then draw it.
        let dot = NSRect(x: rect.maxX - 6.5, y: rect.minY + 0.5, width: 6.5, height: 6.5)
        NSGraphicsContext.current?.compositingOperation = .clear
        NSBezierPath(ovalIn: dot.insetBy(dx: -1.5, dy: -1.5)).fill()
        NSGraphicsContext.current?.compositingOperation = .sourceOver
        liveColor.setFill()
        NSBezierPath(ovalIn: dot).fill()
    }
}

extension NSApplication {
    /// Menu bar apps have no Dock icon, so windows they open need an explicit nudge forward.
    func bringToFront() {
        activate(ignoringOtherApps: true)
    }
}
