import AppKit
import SwiftUI

/// Precision vector brand icons for Claude, Antigravity, and Codex —
/// usable in both SwiftUI (popover cards & hero rings) and AppKit (Retina menu bar).
enum BrandIconDrawer {
    static func draw(_ provider: ProviderID, in rect: NSRect, color: NSColor) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }

        switch provider {
        case .claude:
            drawClaudeStarburst(in: rect, color: color)
        case .antigravity:
            drawAntigravityMark(in: rect, color: color)
        case .codex:
            drawCodexBlossom(in: rect, color: color)
        }
    }

    /// Anthropic Claude 10-ray organic starburst
    private static func drawClaudeStarburst(in rect: NSRect, color: NSColor) {
        let cx = rect.midX
        let cy = rect.midY
        let rOuter = min(rect.width, rect.height) * 0.48
        let rInner = rOuter * 0.22
        let rayCount = 10

        color.setStroke()
        color.setFill()

        // Slight organic length variation matching Claude's spark mark
        let lengths: [CGFloat] = [1.0, 0.86, 0.96, 0.84, 1.0, 0.88, 0.95, 0.84, 0.98, 0.86]
        for i in 0..<rayCount {
            let angle = (CGFloat(i) / CGFloat(rayCount)) * 2.0 * .pi + 0.18
            let len = rOuter * lengths[i % lengths.count]
            let x1 = cx + cos(angle) * rInner * 0.45
            let y1 = cy + sin(angle) * rInner * 0.45
            let x2 = cx + cos(angle) * len
            let y2 = cy + sin(angle) * len

            let path = NSBezierPath()
            path.move(to: NSPoint(x: x1, y: y1))
            path.line(to: NSPoint(x: x2, y: y2))
            path.lineWidth = max(1.35, rect.width * 0.13)
            path.lineCapStyle = .round
            path.stroke()
        }

        let core = NSRect(x: cx - rInner * 0.72, y: cy - rInner * 0.72, width: rInner * 1.44, height: rInner * 1.44)
        NSBezierPath(ovalIn: core).fill()
    }

    /// Google Antigravity stylized curved orbital 'A' apex + floating spark
    private static func drawAntigravityMark(in rect: NSRect, color: NSColor) {
        let w = rect.width
        let h = rect.height
        let x0 = rect.minX
        let y0 = rect.minY

        let path = NSBezierPath()
        // Smooth sweeping delta / inverted-V ribbon (flipped: false => y0 is bottom)
        path.move(to: NSPoint(x: x0 + w * 0.16, y: y0 + h * 0.16))
        path.curve(
            to: NSPoint(x: x0 + w * 0.50, y: y0 + h * 0.88),
            controlPoint1: NSPoint(x: x0 + w * 0.26, y: y0 + h * 0.52),
            controlPoint2: NSPoint(x: x0 + w * 0.39, y: y0 + h * 0.88)
        )
        path.curve(
            to: NSPoint(x: x0 + w * 0.84, y: y0 + h * 0.16),
            controlPoint1: NSPoint(x: x0 + w * 0.61, y: y0 + h * 0.88),
            controlPoint2: NSPoint(x: x0 + w * 0.74, y: y0 + h * 0.52)
        )

        path.lineWidth = max(1.6, w * 0.165)
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        color.setStroke()
        path.stroke()

        // Orbital gravity arc cutting across the lower-mid body
        let arc = NSBezierPath()
        arc.move(to: NSPoint(x: x0 + w * 0.28, y: y0 + h * 0.34))
        arc.curve(
            to: NSPoint(x: x0 + w * 0.72, y: y0 + h * 0.44),
            controlPoint1: NSPoint(x: x0 + w * 0.44, y: y0 + h * 0.46),
            controlPoint2: NSPoint(x: x0 + w * 0.58, y: y0 + h * 0.48)
        )
        arc.lineWidth = max(1.3, w * 0.125)
        arc.lineCapStyle = .round
        arc.stroke()
    }

    /// OpenAI Codex interlocking 6-petal hexagonal knot
    private static func drawCodexBlossom(in rect: NSRect, color: NSColor) {
        let cx = rect.midX
        let cy = rect.midY
        let r = min(rect.width, rect.height) * 0.24
        let orbit = min(rect.width, rect.height) * 0.22
        let strokeW = max(0.95, rect.width * 0.075)

        color.setStroke()
        for i in 0..<6 {
            let angle = (CGFloat(i) / 6.0) * 2.0 * .pi + (.pi / 6.0)
            let px = cx + cos(angle) * orbit
            let py = cy + sin(angle) * orbit
            let petal = NSBezierPath(ovalIn: NSRect(x: px - r, y: py - r, width: r * 2, height: r * 2))
            petal.lineWidth = strokeW
            petal.stroke()
        }
    }
}

/// SwiftUI view wrapping our crisp vector brand icon
struct BrandVectorIcon: View {
    let provider: ProviderID
    let size: CGFloat
    var color: Color = .white

    var body: some View {
        Image(nsImage: renderedImage)
            .renderingMode(.template)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(width: size, height: size)
            .foregroundStyle(color)
    }

    private var renderedImage: NSImage {
        let px = max(24, ceil(size * 2))
        let img = NSImage(size: NSSize(width: px, height: px), flipped: false) { rect in
            BrandIconDrawer.draw(provider, in: rect.insetBy(dx: px * 0.08, dy: px * 0.08), color: .black)
            return true
        }
        img.isTemplate = true
        return img
    }
}
