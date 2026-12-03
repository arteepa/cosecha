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
        } label: {
            MenuBarLabel(store: store)
        }
        .menuBarExtraStyle(.window)

        Window("Cosecha", id: ManageView.windowId) {
            ManageView()
                .environment(store)
        }
        .defaultSize(width: 620, height: 480)
        .windowResizability(.contentMinSize)
    }
}

@MainActor
enum AppState {
    static let store = Store.makeDefault()
}

struct MenuBarLabel: View {
    let store: Store

    var body: some View {
        if let running = store.running {
            // The status bar draws label Text in its own proportional font and ignores
            // .monospacedDigit(), so the item jittered every second. Drawing the icon and
            // the clock into one image with tabular digits keeps its width fixed.
            Image(nsImage: MenuBarIcon.running(clock: DurationText.format(running.total(at: store.now))))
        } else {
            Image(systemName: "clock")
        }
    }
}

/// Menu bar glyph shown while a timer runs: the timer symbol with a green "live" dot
/// in its corner. Menu bar labels are drawn as monochrome templates, so the color
/// only survives in a non-template image; the glyph itself is drawn in black or white
/// to match the menu bar's appearance at draw time.
enum MenuBarIcon {
    static let liveColor = NSColor.systemGreen

    static let glyphSize = NSSize(width: 19, height: 16)
    static let spacing: CGFloat = 4
    static let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)

    /// The running glyph followed by `clock` ("1:02:03"). Digits are tabular, so the image
    /// width only changes when the number of characters does (e.g. 9:59:59 → 10:00:00).
    static func running(clock: String) -> NSImage {
        let textWidth = ceil((clock as NSString).size(withAttributes: [.font: font]).width)
        let height = max(glyphSize.height, ceil(font.ascender - font.descender))
        let size = NSSize(width: glyphSize.width + spacing + textWidth, height: height)
        let image = NSImage(size: size, flipped: false) { rect in
            let ink = inkColor()
            drawGlyph(in: NSRect(x: 0, y: (rect.height - glyphSize.height) / 2,
                                 width: glyphSize.width, height: glyphSize.height), ink: ink)
            let textY = (rect.height - (font.ascender - font.descender)) / 2
            (clock as NSString).draw(at: NSPoint(x: glyphSize.width + spacing, y: textY),
                                     withAttributes: [.font: font, .foregroundColor: ink])
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = "Timer running, \(clock)"
        return image
    }

    private static func inkColor() -> NSColor {
        let isDark = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark ? .white : .black
    }

    private static func drawGlyph(in rect: NSRect, ink: NSColor) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(rect: rect).addClip()
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        if let symbol = NSImage(systemSymbolName: "timer", accessibilityDescription: nil)?
            .withSymbolConfiguration(config) {
            let size = symbol.size
            let glyph = NSRect(x: rect.minX, y: rect.minY + (rect.height - size.height) / 2,
                               width: size.width, height: size.height)
            symbol.draw(in: glyph)
            ink.set()
            glyph.fill(using: .sourceAtop)
        }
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
