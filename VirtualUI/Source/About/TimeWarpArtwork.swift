import AppKit

extension NSColor {
    static func warp(_ rgb: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat(rgb >> 16) / 255,
                green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255,
                alpha: 1)
    }
}

@MainActor
private func gradient(_ colors: [UInt32], in rect: NSRect, radius: CGFloat = 0, angle: CGFloat = 90) {
    NSGradient(colors: colors.map(NSColor.warp))?.draw(in: NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius), angle: angle)
}

@MainActor
private func stroke(_ rect: NSRect, radius: CGFloat = 0, color: NSColor = .black, width: CGFloat = 1) {
    color.setStroke()
    let path = NSBezierPath(roundedRect: rect.insetBy(dx: width / 2, dy: width / 2), xRadius: radius, yRadius: radius)
    path.lineWidth = width
    path.stroke()
}

@MainActor
private func drawText(_ text: String, in rect: NSRect, font: NSFont, color: NSColor = .black, underline: Bool = false) {
    let string = NSAttributedString(string: text, attributes: [
        .font: font, .foregroundColor: color, .underlineStyle: underline ? NSUnderlineStyle.single.rawValue : 0
    ])
    let size = string.size()
    string.draw(at: NSPoint(x: round(rect.midX - size.width / 2), y: round(rect.midY - size.height / 2)))
}

@MainActor
extension TimeWarp.Era {
    func drawBackground(in bounds: NSRect, title: String) {
        let bar = NSRect(x: 0, y: 0, width: bounds.width, height: artworkFrame.minY)
        switch self {
        case .present:
            // Also visible during GPU warmup and when Metal is unavailable.
            NSGradient(colors: [.warp(0x231442), .warp(0x090913)])?.draw(in: bounds, relativeCenterPosition: NSPoint(x: 0, y: -0.3))
            drawLoops(center: NSPoint(x: bounds.midX, y: 144), aqua: false)
            return
        case .aqua:
            NSColor.warp(0xfdfdff).setFill()
            bounds.fill()
            for y in stride(from: bar.maxY, to: bounds.maxY, by: 4) {
                NSColor.warp(0xe4e8f0).setFill()
                NSRect(x: 0, y: y + 2, width: bounds.width, height: 1).fill()
                NSColor.warp(0xeff4fc).setFill()
                NSRect(x: 0, y: y + 3, width: bounds.width, height: 1).fill()
            }
            gradient([0xffffff, 0xecf1f7, 0xc7d1df, 0x9ca9bb], in: bar)
            for x in [29, 49] {
                let circle = NSRect(x: x, y: 5, width: 14, height: 14)
                gradient([0xafafaf, 0xeeeeee, 0x888888, 0xffffff], in: circle, radius: 7)
                stroke(circle, radius: 7, color: .warp(0x969696))
            }
        case .platinum, .monochrome:
            let platinum = self == .platinum
            let fill = platinum ? NSColor.warp(0xdddddd) : .white
            fill.setFill()
            bounds.fill()
            if platinum {
                for y in [bar.maxY, artworkFrame.maxY - 2] {
                    NSColor.warp(0x909090).setFill()
                    NSRect(x: 1, y: y, width: bounds.width - 2, height: 1).fill()
                    NSColor.white.setFill()
                    NSRect(x: 1, y: y + 1, width: bounds.width - 2, height: 1).fill()
                }
                stroke(bounds.insetBy(dx: 1, dy: 1), color: .white)
                for x in [bar.width - 40, bar.width - 20] {
                    let box = NSRect(x: x, y: 5, width: 14, height: 14)
                    gradient([0x888888, 0xffffff], in: box, angle: 45)
                    stroke(box)
                    stroke(NSRect(x: x, y: x == bar.width - 40 ? 5 : 10, width: x == bar.width - 40 ? 10 : 14, height: x == bar.width - 40 ? 10 : 4))
                }
            } else {
                NSColor.black.setFill()
                NSRect(x: 0, y: bar.maxY - 1, width: bar.width, height: 1).fill()
            }
            for y in stride(from: 4, through: platinum ? 19 : 16, by: platinum ? 3 : 2) {
                let line = NSRect(x: 22, y: y, width: Int(bar.width) - (platinum ? 65 : 25), height: 1)
                if platinum {
                    NSColor.white.setFill()
                    line.offsetBy(dx: 0, dy: 1).fill()
                }
                (platinum ? NSColor.warp(0x888888) : .black).setFill()
                line.fill()
            }
            fill.setFill()
            NSRect(x: bar.midX - 72, y: 2, width: 144, height: bar.height - 4).fill()
        }

        drawText(title, in: bar, font: .boldSystemFont(ofSize: 13))
    }

    func drawCloseButton(in bounds: NSRect, pressed: Bool, hovered: Bool) {
        let box = NSRect(x: 4, y: round(bounds.midY) - 7, width: 14, height: 14)
        switch self {
        case .aqua:
            gradient([0xe83121, 0xffaf99, 0xea130c, 0xff9f81], in: box, radius: 7)
            stroke(box, radius: 7, color: .warp(0xae3827))
            if hovered || pressed { drawText("×", in: box, font: .boldSystemFont(ofSize: 12), color: .warp(0x580500)) }
        case .platinum, .monochrome:
            if self == .platinum { gradient([0x898989, 0xeeeeee], in: box, angle: 45) }
            stroke(box)
            if pressed {
                NSColor.black.setFill()
                box.insetBy(dx: 2, dy: 2).fill()
            }
        case .present: break
        }
    }

    func drawRepositoryButton(in bounds: NSRect, pressed: Bool, hovered: Bool) {
        let box = bounds.insetBy(dx: 11, dy: 6)
        switch self {
        case .present:
            drawText("GitHub ↗", in: bounds, font: .systemFont(ofSize: 12, weight: .medium),
                     color: pressed ? .white : .warp(0xd0cbff), underline: hovered)
            return
        case .aqua:
            let pill = box.insetBy(dx: -5, dy: -1)
            gradient([0x3195e8, 0xcaf3ff, 0x76b8fc, 0x278bff, 0x7ed7ff, 0xd0f6ff], in: pill, radius: 12)
            stroke(pill, radius: 12, color: .warp(0x236fac))
        case .platinum:
            stroke(box.insetBy(dx: -4, dy: -4), radius: 7, width: 2)
            gradient([0xf0f0f0, 0xdadada, 0xbcbcbc], in: box, radius: 4)
            stroke(box, radius: 4)
        case .monochrome:
            stroke(box.offsetBy(dx: 2, dy: 2), radius: 5, width: 2)
            NSColor.white.setFill()
            NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5).fill()
            stroke(box, radius: 5, width: 1.5)
        }
        if pressed {
            NSColor.black.withAlphaComponent(0.75).setFill()
            NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5).fill()
        }
        drawText("GitHub", in: bounds, font: font(size: 13, bold: self != .aqua), color: pressed ? .white : .black)
    }

    /// The pixel-art portals include the surrounding rings in the same 232 × 146 image.
    private func pixelArtworkRect(in bounds: NSRect) -> NSRect {
        let width: CGFloat = self == .platinum ? 288 : 268
        let height = round(width * 146 / 232)
        return NSRect(x: round(bounds.midX - width / 2), y: round(bounds.midY - height / 2), width: width, height: height)
    }

    func iconRect(in bounds: NSRect, hover: Bool = false) -> NSRect {
        let side: CGFloat
        let centerY: CGFloat
        switch self {
        case .present:
            side = hover ? 125 : 118
            centerY = 146
        case .aqua:
            side = hover ? 108 : 103
            centerY = bounds.midY + 4
        case .platinum, .monochrome:
            let art = pixelArtworkRect(in: bounds)
            let scale = art.width / 232
            return NSRect(x: art.midX - 32 * scale, y: art.midY - 32 * scale, width: 64 * scale, height: 64 * scale)
        }
        return NSRect(x: round(bounds.midX - side / 2), y: round(centerY - side / 2), width: side, height: side)
    }

    func drawPortal(_ image: NSImage, in bounds: NSRect, hover: Bool) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let rect: NSRect
        if self == .present || self == .aqua {
            rect = iconRect(in: bounds, hover: hover)
            let shadow = NSShadow()
            if self == .aqua {
                drawLoops(center: NSPoint(x: bounds.midX, y: bounds.midY + 4), aqua: true)
                shadow.shadowBlurRadius = 6
                shadow.shadowOffset = NSSize(width: 0, height: -5)
                shadow.shadowColor = NSColor.warp(0x0e3b71).withAlphaComponent(0.35)
            } else {
                shadow.shadowBlurRadius = 20
                shadow.shadowColor = NSColor.warp(0xff7150).withAlphaComponent(hover ? 0.55 : 0.28)
            }
            shadow.set()
        } else {
            rect = pixelArtworkRect(in: bounds)
            NSGraphicsContext.current?.imageInterpolation = .none
        }
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    /// The static Aqua illustration doubles as a low-cost fallback on non-Metal displays.
    private func drawLoops(center: NSPoint, aqua: Bool) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: center.x, y: center.y)
        if aqua { context.scaleBy(x: 0.77, y: 0.77) }

        let colors: [UInt32] = aqua ? [0x305bc3, 0x148ff4, 0x04bfdc, 0x424cca, 0x359ddb, 0x1467cf]
                                    : [0x6199ff, 0x8659ff, 0xe576ff, 0xfa5596, 0xff9040, 0xffe782]
        let paint = NSGradient(colors: colors.map(NSColor.warp))!
        let count = aqua ? 90 : 173
        context.setLineWidth(aqua ? 1.3 : 0.72)
        for i in 0..<count {
            let t = 2 * CGFloat.pi * CGFloat(i) / CGFloat(count)
            let x = 88 * cos(t) + 11 * cos(3 * t + 1)
            let y = 86 * sin(t) + 8 * sin(3 * t)
            let a = 34 + 7.1 * sin(3 * t + 0.6)
            let b = 11 + 9.2 * cos(2 * t) * cos(2 * t)
            let tint = paint.interpolatedColor(atLocation: 0.5 + (x + y) / 280)
            context.saveGState()
            context.translateBy(x: x, y: y)
            context.rotate(by: t + 0.51 + 0.38 * sin(3 * t + 0.13))
            context.setStrokeColor(tint.withAlphaComponent(0.32 + 0.13 * cos(3 * t)).cgColor)
            context.strokeEllipse(in: CGRect(x: -a, y: -b, width: 2 * a, height: 2 * b))
            context.restoreGState()
        }
        guard aqua else { return }
        let bubbles: [(CGFloat, CGFloat, CGFloat)] = [(-91, -81, 8), (81, 71, 9), (-72, 90, 5), (117, -33, 6), (-120, 40, 4), (100, -88, 13)]
        for (x, y, r) in bubbles {
            gradient([0x1a73cb, 0x76bdff, 0x1473c9, 0xafebff], in: NSRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r), radius: r)
            context.setFillColor(NSColor.white.withAlphaComponent(0.85).cgColor)
            context.fillEllipse(in: NSRect(x: x - r * 0.53, y: y - r * 0.75, width: r * 0.64, height: r * 0.64))
        }
    }
}
