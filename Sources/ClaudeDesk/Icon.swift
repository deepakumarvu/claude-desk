// App icon, drawn in code: a warm dark rounded square with an owl peeking over a session window,
// keeping watch over your sessions.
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

            func oval(_ r: NSRect, _ color: NSColor) { color.setFill(); NSBezierPath(ovalIn: r).fill() }
            func triangle(_ a: NSPoint, _ b: NSPoint, _ c: NSPoint, _ color: NSColor) {
                let path = NSBezierPath()
                path.move(to: NSPoint(x: a.x * s, y: a.y * s))
                path.line(to: NSPoint(x: b.x * s, y: b.y * s))
                path.line(to: NSPoint(x: c.x * s, y: c.y * s))
                path.close()
                color.setFill()
                path.fill()
            }
            let brown = Theme.hex(0x8a5a3c), ink = Theme.hex(0x1f1e1d)

            // An owl keeping watch over a session: ear tufts, head, big eyes, orange beak.
            triangle(NSPoint(x: 360, y: 300), NSPoint(x: 400, y: 200), NSPoint(x: 450, y: 290), brown)
            triangle(NSPoint(x: 574, y: 290), NSPoint(x: 624, y: 200), NSPoint(x: 664, y: 300), brown)
            oval(rect(340, 240, 344, 320), brown)
            oval(rect(372, 320, 140, 140), Theme.foreground)
            oval(rect(512, 320, 140, 140), Theme.foreground)
            oval(rect(410, 360, 64, 64), ink)
            oval(rect(550, 360, 64, 64), ink)
            oval(rect(432, 370, 18, 18), Theme.foreground)   // a glint in each eye
            oval(rect(572, 370, 18, 18), Theme.foreground)
            triangle(NSPoint(x: 492, y: 450), NSPoint(x: 532, y: 450), NSPoint(x: 512, y: 490), Theme.accent)

            // The session window it's peeking over: orange prompt, cream cursor; wings on the edge.
            fill(rect(220, 500, 584, 330), Theme.hex(0x141312), radius: 48)
            let chevron = NSBezierPath()
            chevron.move(to: NSPoint(x: 290 * s, y: 600 * s))
            chevron.line(to: NSPoint(x: 372 * s, y: 655 * s))
            chevron.line(to: NSPoint(x: 290 * s, y: 710 * s))
            chevron.lineWidth = 34 * s
            chevron.lineCapStyle = .round
            chevron.lineJoinStyle = .round
            Theme.accent.setStroke()
            chevron.stroke()
            fill(rect(410, 690, 110, 34), Theme.foreground, radius: 17)
            oval(rect(340, 470, 90, 64), brown)
            oval(rect(594, 470, 90, 64), brown)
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
