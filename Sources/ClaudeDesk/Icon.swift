// App icon, drawn in code: a warm dark rounded square holding a tiny Claude Desk window
// (sidebar, tabs with the open one in orange, a prompt).
import AppKit

enum AppIcon {
    static func image(size: CGFloat = 1024) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: true) { _ in
            let s = size / 1024
            func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect {
                NSRect(x: x * s, y: y * s, width: w * s, height: h * s)
            }
            func fill(_ r: NSRect, _ color: NSColor, radius: CGFloat = 0) {
                color.setFill()
                NSBezierPath(roundedRect: r, xRadius: radius * s, yRadius: radius * s).fill()
            }

            // Body: macOS icon grid (824 pt square, ~185 pt corners), soft shadow, warm gradient.
            let body = rect(100, 100, 824, 824)
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
            shadow.shadowBlurRadius = 24 * s
            shadow.shadowOffset = NSSize(width: 0, height: -10 * s)
            shadow.set()
            fill(body, Theme.hex(0x262624), radius: 185)
            NSGraphicsContext.restoreGraphicsState()
            NSGradient(starting: Theme.hex(0x34332f), ending: Theme.hex(0x1f1e1d))!
                .draw(in: NSBezierPath(roundedRect: body, xRadius: 185 * s, yRadius: 185 * s), angle: -90)

            // Sidebar with session rows; the top one is live (orange dot).
            fill(rect(170, 200, 190, 624), Theme.hex(0x1a1918), radius: 28)
            for (i, width) in [130, 110, 140, 95, 120].enumerated() {
                let y = 250 + CGFloat(i) * 74
                fill(rect(200, y, CGFloat(width), 22), Theme.hex(i == 0 ? 0xfaf9f5 : 0x6f6d66), radius: 11)
            }
            fill(rect(320, 248, 26, 26), Theme.accent, radius: 13)

            // Tabs: the open one in orange.
            fill(rect(390, 200, 150, 56), Theme.accent, radius: 16)
            fill(rect(556, 200, 130, 56), Theme.hex(0x3a3936), radius: 16)
            fill(rect(702, 200, 120, 56), Theme.hex(0x3a3936), radius: 16)

            // Session area with a prompt: orange chevron, cream cursor.
            fill(rect(390, 280, 464, 544), Theme.hex(0x141312), radius: 28)
            let chevron = NSBezierPath()
            chevron.move(to: NSPoint(x: 450 * s, y: 470 * s))
            chevron.line(to: NSPoint(x: 560 * s, y: 552 * s))
            chevron.line(to: NSPoint(x: 450 * s, y: 634 * s))
            chevron.lineWidth = 46 * s
            chevron.lineCapStyle = .round
            chevron.lineJoinStyle = .round
            Theme.accent.setStroke()
            chevron.stroke()
            fill(rect(600, 610, 150, 44), Theme.foreground, radius: 22)
            return true
        }
    }

    static func writePNG(to path: String) {
        let image = image()
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: URL(fileURLWithPath: path))
    }
}
