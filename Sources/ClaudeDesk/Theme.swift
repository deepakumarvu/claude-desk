// Colors: Claude's warm dark look for the app and the terminal background; the terminal's 16 ANSI
// colors are Ghostty's "Aura" theme, so Claude Code's own colors look as they do in Ghostty.
import AppKit
import SwiftTerm

enum Theme {
    static let background = hex(0x262624)   // middle area and terminal
    static let sidebar = hex(0x1f1e1d)      // side columns, tab bar
    static let border = hex(0x3a3936)
    static let selected = hex(0x3a3936)
    static let foreground = hex(0xfaf9f5)
    static let dim = hex(0x9c9a92)
    static let accent = hex(0xd97757)       // Claude orange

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
