import AppKit
import Carbon.HIToolbox
import SwiftUI

/// System-wide hotkeys via Carbon's RegisterEventHotKey, which (unlike event taps)
/// needs no Accessibility permission.
@MainActor
final class HotKeyCenter {
    static let shared = HotKeyCenter()

    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var handlers: [UInt32: () -> Void] = [:]
    private var handlerInstalled = false
    /// Paused while a shortcut is being recorded so the old combination doesn't fire.
    var isPaused = false

    /// Returns false if macOS refused the combination (usually taken by another app).
    @discardableResult
    func register(id: UInt32, shortcut: Shortcut?, handler: @escaping () -> Void) -> Bool {
        unregister(id: id)
        guard let shortcut else { return true }
        installHandlerIfNeeded()
        var ref: EventHotKeyRef?
        let hotKeyId = EventHotKeyID(signature: OSType(0x4353_4841), id: id) // 'CSHA'
        let status = RegisterEventHotKey(shortcut.keyCode, shortcut.carbonModifiers, hotKeyId,
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { return false }
        refs[id] = ref
        handlers[id] = handler
        return true
    }

    func unregister(id: UInt32) {
        if let ref = refs.removeValue(forKey: id) { UnregisterEventHotKey(ref) }
        handlers[id] = nil
    }

    fileprivate func fire(_ id: UInt32) {
        guard !isPaused else { return }
        handlers[id]?()
    }

    private func installHandlerIfNeeded() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hotKeyId = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyId)
            guard status == noErr else { return status }
            let id = hotKeyId.id
            DispatchQueue.main.async {
                MainActor.assumeIsolated { HotKeyCenter.shared.fire(id) }
            }
            return noErr
        }, 1, &spec, nil, nil)
    }
}

/// Click, then press the new combination. Esc cancels. At least one of ⌘ ⌥ ⌃ is required
/// so a plain letter can't hijack typing everywhere.
struct ShortcutRecorder: View {
    let shortcut: Shortcut?
    let onChange: (Shortcut?) -> Void
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        HStack(spacing: 4) {
            Button {
                recording ? stopRecording() : startRecording()
            } label: {
                Text(recording ? "Type shortcut…" : (shortcut?.displayString ?? "Record shortcut"))
                    .monospaced()
                    .frame(minWidth: 130)
            }
            .tint(recording ? .accentColor : nil)
            if shortcut != nil && !recording {
                Button { onChange(nil) } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Clear shortcut")
            }
        }
        .onDisappear(perform: stopRecording)
    }

    private func startRecording() {
        recording = true
        HotKeyCenter.shared.isPaused = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if Int(event.keyCode) == kVK_Escape {
                stopRecording()
                return nil
            }
            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
            guard !mods.subtracting(.shift).isEmpty else {
                NSSound.beep()
                return nil
            }
            let key = Shortcut.keyLabel(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers)
            onChange(Shortcut(keyCode: UInt32(event.keyCode), modifiers: mods.rawValue, key: key))
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        recording = false
        HotKeyCenter.shared.isPaused = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
