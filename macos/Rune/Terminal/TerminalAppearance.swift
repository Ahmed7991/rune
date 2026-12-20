import AppKit
import SwiftTerm

/// Terminal font and colours. Follows the app's light/dark appearance unless
/// the user pins one in Settings.
struct TerminalAppearance: Equatable {
    var fontName: String?
    var fontSize: CGFloat
    var dark: Bool
    var optionAsMeta: Bool

    var font: NSFont {
        if let name = fontName, !name.isEmpty, let f = NSFont(name: name, size: fontSize) { return f }
        return NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
    }

    var background: NSColor {
        dark ? NSColor(srgbRed: 0.075, green: 0.086, blue: 0.106, alpha: 1) : NSColor(srgbRed: 0.995, green: 0.995, blue: 0.997, alpha: 1)
    }
    var foreground: NSColor {
        dark ? NSColor(srgbRed: 0.90, green: 0.93, blue: 0.96, alpha: 1) : NSColor(srgbRed: 0.12, green: 0.14, blue: 0.17, alpha: 1)
    }

    private static func c(_ hex: UInt32) -> SwiftTerm.Color {
        SwiftTerm.Color(red: UInt16((hex >> 16) & 0xff) * 257, green: UInt16((hex >> 8) & 0xff) * 257, blue: UInt16(hex & 0xff) * 257)
    }

    private static let darkPalette: [UInt32] = [
        0x1d2128, 0xff6b6b, 0x43e08a, 0xffb13b, 0x6cb6ff, 0xc98cff, 0x36d3fa, 0xc9d1d9,
        0x6e7681, 0xff8e8e, 0x6fe0a8, 0xffc46b, 0x8ec5ff, 0xdcb2ff, 0x7fe4ff, 0xf0f6fc,
    ]
    private static let lightPalette: [UInt32] = [
        0x24292f, 0xcf222e, 0x116329, 0x9a6700, 0x0969da, 0x8250df, 0x1b7c83, 0x6e7781,
        0x57606a, 0xa40e26, 0x1a7f37, 0x7d4e00, 0x218bff, 0xa475f9, 0x3192aa, 0x8c959f,
    ]

    func apply(to view: TerminalView) {
        if view.font != font { view.font = font }
        view.installColors((dark ? Self.darkPalette : Self.lightPalette).map(Self.c))
        view.nativeBackgroundColor = background
        view.nativeForegroundColor = foreground
        view.caretColor = dark ? NSColor(srgbRed: 0.21, green: 0.83, blue: 0.98, alpha: 1) : NSColor.controlAccentColor
        view.selectedTextBackgroundColor = NSColor.selectedTextBackgroundColor.withAlphaComponent(dark ? 0.55 : 0.8)
        view.optionAsMetaKey = optionAsMeta
    }
}
