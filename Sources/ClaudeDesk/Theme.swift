// Ghostty's "Aura" theme (Ghostty.app/Contents/Resources/ghostty/themes/Aura), so sessions look
// the same here as in Ghostty.
import AppKit
import SwiftTerm

enum Theme {
    static let background = hex(0x15141b)
    static let foreground = hex(0xedecee)
    static let accent = hex(0xa277ff)

    static let palette: [UInt32] = [
        0x110f18, 0xff6767, 0x61ffca, 0xffca85, 0xa277ff, 0xa277ff, 0x61ffca, 0xedecee,
        0x4d4d4d, 0xffca85, 0xa277ff, 0xffca85, 0xa277ff, 0xa277ff, 0x61ffca, 0xedecee,
    ]

    static func apply(to terminal: TerminalView) {
        terminal.installColors(palette.map { rgb in
            // SwiftTerm colors are 16-bit per channel
            SwiftTerm.Color(red: UInt16((rgb >> 16) & 0xff) * 257,
                            green: UInt16((rgb >> 8) & 0xff) * 257,
                            blue: UInt16(rgb & 0xff) * 257)
        })
        terminal.nativeBackgroundColor = background
        terminal.nativeForegroundColor = foreground
        terminal.caretColor = accent
        terminal.caretTextColor = foreground
        terminal.selectedTextBackgroundColor = accent.withAlphaComponent(0.5)
    }

    static func hex(_ rgb: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((rgb >> 16) & 0xff) / 255,
                green: CGFloat((rgb >> 8) & 0xff) / 255,
                blue: CGFloat(rgb & 0xff) / 255, alpha: 1)
    }
}
