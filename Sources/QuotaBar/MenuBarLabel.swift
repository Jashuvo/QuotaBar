import AppKit
import Foundation

/// Apple-grade macOS Menu Bar renderer featuring a ringed fuel-gauge icon
/// (turning amber at 75%+ and red at 90%+) paired with a compact 2-line
/// stacked percentage + reset countdown that matches native Stats utilities.
enum MenuBarLabelRenderer {
    private struct ItemData {
        let provider: ProviderID
        let primaryUsed: Double?
        let secondaryUsed: Double?
        let bottleneckUsed: Double?
        let countdown: String?
        let isStale: Bool
    }

    @MainActor
    static func update(button: NSStatusBarButton, store: UsageStore) {
        let mode = store.settings.displayMode
        let windowPref = store.settings.menuBarWindow
        let enabled = store.settings.orderedEnabledProviders
        let now = Date()

        let rawItems = enabled.map { id -> ItemData in
            let snap = store.snapshots[id]
            let metric = snap?.menuBarMetric(for: windowPref, now: now)
            return ItemData(
                provider: id,
                primaryUsed: snap?.primaryWindow?.effectiveUsedPercent(now: now),
                secondaryUsed: snap?.secondaryWindow?.effectiveUsedPercent(now: now),
                bottleneckUsed: metric?.used,
                countdown: store.settings.showResetCountdownInMenuBar ? metric?.countdown : nil,
                isStale: snap?.isCachedStale ?? false
            )
        }

        let items: [ItemData]
        if mode == .highestOnly {
            let active = rawItems.filter { $0.bottleneckUsed != nil }
            if let top = active.max(by: { ($0.bottleneckUsed ?? 0) < ($1.bottleneckUsed ?? 0) }) {
                items = [top]
            } else {
                items = Array(rawItems.prefix(1))
            }
        } else {
            items = rawItems
        }

        let image = renderStatusBarImage(
            items: items,
            mode: mode,
            showRemaining: store.settings.showRemainingInsteadOfUsed,
            appearance: button.effectiveAppearance
        )

        button.attributedTitle = NSAttributedString(string: "")
        button.image = image
        button.imagePosition = .imageOnly
        button.toolTip = store.menuBarTooltip
    }

    private static func renderStatusBarImage(
        items: [ItemData],
        mode: MenuBarDisplayMode,
        showRemaining: Bool,
        appearance: NSAppearance
    ) -> NSImage {
        let height: CGFloat = 22
        let ringSize: CGFloat = 15.0
        let iconSize: CGFloat = 12.0
        let iconGap: CGFloat = 4.0
        let itemSpacing: CGFloat = 9.5
        let sidePad: CGFloat = 4.0

        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let fg: NSColor = isDark ? NSColor.white.withAlphaComponent(0.95) : NSColor.black.withAlphaComponent(0.88)
        let fgSecondary: NSColor = isDark ? NSColor.white.withAlphaComponent(0.60) : NSColor.black.withAlphaComponent(0.54)
        let fgMuted: NSColor = isDark ? NSColor.white.withAlphaComponent(0.36) : NSColor.black.withAlphaComponent(0.32)
        let track: NSColor = isDark ? NSColor.white.withAlphaComponent(0.18) : NSColor.black.withAlphaComponent(0.15)
        let strokeColor: NSColor = isDark ? NSColor.white.withAlphaComponent(0.45) : NSColor.black.withAlphaComponent(0.38)
        let dividerColor: NSColor = isDark ? NSColor.white.withAlphaComponent(0.16) : NSColor.black.withAlphaComponent(0.14)

        let pctFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        let topPctFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .bold)
        let subCountdownFont = NSFont.monospacedDigitSystemFont(ofSize: 8.0, weight: .medium)
        let inlineCountdownFont = NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .medium)

        var widths: [CGFloat] = []
        var labels: [String?] = []

        for item in items {
            let cdText = item.countdown

            switch mode {
            case .statsStacked:
                if let used = item.bottleneckUsed {
                    let val = showRemaining ? max(0, 100 - used) : used
                    let str = "\(Int(val.rounded()))%"
                    let botW = (str as NSString).size(withAttributes: [.font: topPctFont]).width
                    let topCdW: CGFloat = cdText.map { ($0 as NSString).size(withAttributes: [.font: subCountdownFont]).width + 2.5 } ?? 0
                    let topW = 9.5 + topCdW
                    widths.append(max(20.0, max(botW, topW) + 2.0))
                    labels.append(str)
                } else {
                    widths.append(18.0)
                    labels.append("–")
                }

            case .batteryCapsules:
                let cdW: CGFloat = cdText.map { ($0 as NSString).size(withAttributes: [.font: inlineCountdownFont]).width + 3.5 } ?? 0
                widths.append(iconSize + iconGap + 21.0 + cdW)
                labels.append(nil)

            case .dualBars:
                let cdW: CGFloat = cdText.map { ($0 as NSString).size(withAttributes: [.font: inlineCountdownFont]).width + 3.5 } ?? 0
                widths.append(iconSize + iconGap + 18.0 + cdW)
                labels.append(nil)

            case .swissNative, .highestOnly:
                // Signature Ringed-Icon + 2-line Stacked (% over countdown)
                if let used = item.bottleneckUsed {
                    let val = showRemaining ? max(0, 100 - used) : used
                    let str = "\(Int(val.rounded()))%"
                    if let cdText {
                        let topW = (str as NSString).size(withAttributes: [.font: topPctFont]).width
                        let botW = (cdText as NSString).size(withAttributes: [.font: subCountdownFont]).width
                        widths.append(ringSize + 3.5 + max(topW, botW))
                    } else {
                        let tw = (str as NSString).size(withAttributes: [.font: pctFont]).width
                        widths.append(ringSize + 4.0 + tw)
                    }
                    labels.append(str)
                } else {
                    widths.append(ringSize + 2.0)
                    labels.append(nil)
                }
            }
        }

        var totalWidth = sidePad * 2 + widths.reduce(0, +)
        if items.count > 1 {
            totalWidth += CGFloat(items.count - 1) * itemSpacing
        }

        let size = NSSize(width: max(26, ceil(totalWidth)), height: height)
        let image = NSImage(size: size, flipped: false) { rect in
            var x = sidePad
            let midY = rect.height / 2.0

            for (idx, item) in items.enumerated() {
                let itemW = widths[idx]
                let alpha: CGFloat = item.isStale ? 0.55 : 1.0
                let hasData = item.bottleneckUsed != nil
                let iconTint = iconTintColor(used: item.bottleneckUsed, hasData: hasData, fg: fg, fgMuted: fgMuted).withAlphaComponent(alpha)
                let cdTint = countdownTintColor(used: item.bottleneckUsed, fallback: fgSecondary).withAlphaComponent(alpha)

                switch mode {
                case .swissNative, .highestOnly:
                    // 1. Crisp circular fuel gauge ring wrapping the brand icon
                    let ringRect = NSRect(x: x, y: midY - ringSize / 2.0, width: ringSize, height: ringSize)
                    let center = NSPoint(x: ringRect.midX, y: ringRect.midY)
                    let radius = (ringSize - 1.8) / 2.0

                    let trackPath = NSBezierPath()
                    trackPath.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360)
                    trackPath.lineWidth = 1.4
                    let trackTint: NSColor = (item.bottleneckUsed ?? 0) >= 90
                        ? NSColor(red: 1.0, green: 0.34, blue: 0.32, alpha: 0.28)
                        : track
                    trackTint.withAlphaComponent(alpha).setStroke()
                    trackPath.stroke()

                    if let used = item.bottleneckUsed {
                        let frac = CGFloat(showRemaining ? max(0, (100 - used) / 100.0) : min(1, used / 100.0))
                        if frac > 0.01 {
                            let arc = NSBezierPath()
                            arc.appendArc(
                                withCenter: center,
                                radius: radius,
                                startAngle: 90,
                                endAngle: 90 - 360 * frac,
                                clockwise: true
                            )
                            arc.lineWidth = 1.65
                            arc.lineCapStyle = .round
                            ringArcColor(used: used).withAlphaComponent(alpha).setStroke()
                            arc.stroke()
                        }
                    }

                    // Brand icon nestled cleanly inside the ring
                    let innerIcon: CGFloat = 8.4
                    let innerRect = NSRect(
                        x: center.x - innerIcon / 2.0,
                        y: center.y - innerIcon / 2.0,
                        width: innerIcon,
                        height: innerIcon
                    )
                    BrandIconDrawer.draw(item.provider, in: innerRect, color: iconTint)

                    // 2. Stacked 2-line telemetry (% on top, reset countdown directly below)
                    let textX = x + ringSize + 3.5
                    if let str = labels[idx] {
                        if let cdStr = item.countdown {
                            let pctAttrs: [NSAttributedString.Key: Any] = [
                                .font: topPctFont,
                                .foregroundColor: fg.withAlphaComponent(alpha)
                            ]
                            let cdAttrs: [NSAttributedString.Key: Any] = [
                                .font: subCountdownFont,
                                .foregroundColor: cdTint
                            ]
                            (str as NSString).draw(at: NSPoint(x: textX, y: 10.6), withAttributes: pctAttrs)
                            (cdStr as NSString).draw(at: NSPoint(x: textX, y: 1.2), withAttributes: cdAttrs)
                        } else {
                            let attrs: [NSAttributedString.Key: Any] = [
                                .font: pctFont,
                                .foregroundColor: fg.withAlphaComponent(alpha)
                            ]
                            let tSize = (str as NSString).size(withAttributes: attrs)
                            (str as NSString).draw(at: NSPoint(x: textX + 0.5, y: midY - tSize.height / 2.0 - 0.3), withAttributes: attrs)
                        }
                    }

                case .statsStacked:
                    let miniIcon: CGFloat = 9.5
                    let cdStr = item.countdown
                    let cdAttrs: [NSAttributedString.Key: Any] = [
                        .font: subCountdownFont,
                        .foregroundColor: cdTint
                    ]
                    let cdW: CGFloat = cdStr.map { ($0 as NSString).size(withAttributes: cdAttrs).width } ?? 0
                    let topTotalW = miniIcon + (cdW > 0 ? 2.5 + cdW : 0)
                    let topStartX = x + (itemW - topTotalW) / 2.0

                    let iconRect = NSRect(x: topStartX, y: 11.2, width: miniIcon, height: miniIcon)
                    BrandIconDrawer.draw(item.provider, in: iconRect, color: iconTint)

                    if let cdStr {
                        (cdStr as NSString).draw(at: NSPoint(x: iconRect.maxX + 2.5, y: 11.0), withAttributes: cdAttrs)
                    }

                    if let str = labels[idx] {
                        let attrs: [NSAttributedString.Key: Any] = [
                            .font: topPctFont,
                            .foregroundColor: (hasData ? fg : fgMuted).withAlphaComponent(alpha)
                        ]
                        let tSize = (str as NSString).size(withAttributes: attrs)
                        (str as NSString).draw(at: NSPoint(x: x + (itemW - tSize.width) / 2.0, y: 0.4), withAttributes: attrs)
                    }

                case .batteryCapsules:
                    let iconRect = NSRect(x: x, y: midY - iconSize / 2.0, width: iconSize, height: iconSize)
                    BrandIconDrawer.draw(item.provider, in: iconRect, color: iconTint)

                    let contentX = x + iconSize + iconGap
                    let capW: CGFloat = 19.0
                    let capH: CGFloat = 9.0
                    let capRect = NSRect(x: contentX, y: midY - capH / 2.0, width: capW, height: capH)
                    let outerPath = NSBezierPath(roundedRect: capRect, xRadius: 2.8, yRadius: 2.8)
                    strokeColor.withAlphaComponent(alpha).setStroke()
                    outerPath.lineWidth = 1.0
                    outerPath.stroke()

                    let nub = NSRect(x: capRect.maxX + 0.8, y: midY - 1.8, width: 1.4, height: 3.6)
                    strokeColor.withAlphaComponent(alpha).setFill()
                    NSBezierPath(roundedRect: nub, xRadius: 0.7, yRadius: 0.7).fill()

                    if let used = item.bottleneckUsed {
                        let frac = CGFloat(showRemaining ? max(0, (100 - used) / 100.0) : min(1, used / 100.0))
                        let innerMaxW = capW - 3.0
                        let fillW = frac > 0.01 ? max(2.2, innerMaxW * frac) : 0
                        if fillW > 0 {
                            let fillRect = NSRect(x: capRect.minX + 1.5, y: capRect.minY + 1.5, width: fillW, height: capH - 3.0)
                            statusFillColor(used: used, neutral: fg).withAlphaComponent(alpha).setFill()
                            NSBezierPath(roundedRect: fillRect, xRadius: 1.5, yRadius: 1.5).fill()
                        }
                    }

                    if let cdStr = item.countdown {
                        let cdAttrs: [NSAttributedString.Key: Any] = [
                            .font: inlineCountdownFont,
                            .foregroundColor: cdTint
                        ]
                        let cdSize = (cdStr as NSString).size(withAttributes: cdAttrs)
                        (cdStr as NSString).draw(at: NSPoint(x: contentX + 24.5, y: midY - cdSize.height / 2.0 - 0.2), withAttributes: cdAttrs)
                    }

                case .dualBars:
                    let iconRect = NSRect(x: x, y: midY - iconSize / 2.0, width: iconSize, height: iconSize)
                    BrandIconDrawer.draw(item.provider, in: iconRect, color: iconTint)

                    let contentX = x + iconSize + iconGap
                    let barW: CGFloat = 18.0
                    let topRect = NSRect(x: contentX, y: midY + 1.4, width: barW, height: 3.0)
                    let botRect = NSRect(x: contentX, y: midY - 4.2, width: barW, height: 2.6)
                    drawMiniBar(in: topRect, used: item.primaryUsed, showRemaining: showRemaining, neutral: fg, track: track, alpha: alpha)
                    drawMiniBar(in: botRect, used: item.secondaryUsed ?? item.primaryUsed, showRemaining: showRemaining, neutral: fg, track: track, alpha: alpha * 0.85)

                    if let cdStr = item.countdown {
                        let cdAttrs: [NSAttributedString.Key: Any] = [
                            .font: inlineCountdownFont,
                            .foregroundColor: cdTint
                        ]
                        let cdSize = (cdStr as NSString).size(withAttributes: cdAttrs)
                        (cdStr as NSString).draw(at: NSPoint(x: contentX + barW + 3.5, y: midY - cdSize.height / 2.0 - 0.2), withAttributes: cdAttrs)
                    }
                }

                x += itemW
                if idx < items.count - 1 {
                    let divX = x + itemSpacing / 2.0
                    let div = NSBezierPath()
                    div.move(to: NSPoint(x: divX, y: midY - 5.5))
                    div.line(to: NSPoint(x: divX, y: midY + 5.5))
                    div.lineWidth = 0.75
                    dividerColor.setStroke()
                    div.stroke()
                    x += itemSpacing
                }
            }

            return true
        }

        image.isTemplate = false
        return image
    }

    private static func drawMiniBar(
        in rect: NSRect,
        used: Double?,
        showRemaining: Bool,
        neutral: NSColor,
        track: NSColor,
        alpha: CGFloat
    ) {
        let r = rect.height / 2.0
        track.setFill()
        NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()

        guard let used else { return }
        let frac = CGFloat(showRemaining ? max(0, (100 - used) / 100.0) : min(1, used / 100.0))
        guard frac > 0.01 else { return }

        let fillW = max(rect.height, rect.width * frac)
        let fillRect = NSRect(x: rect.minX, y: rect.minY, width: fillW, height: rect.height)
        statusFillColor(used: used, neutral: neutral).withAlphaComponent(alpha).setFill()
        NSBezierPath(roundedRect: fillRect, xRadius: r, yRadius: r).fill()
    }

    private static func ringArcColor(used: Double) -> NSColor {
        if used >= 90 { return NSColor(red: 1.0, green: 0.34, blue: 0.32, alpha: 1.0) }
        if used >= 75 { return NSColor(red: 0.99, green: 0.68, blue: 0.16, alpha: 1.0) }
        return NSColor(red: 0.20, green: 0.84, blue: 0.54, alpha: 1.0)
    }

    private static func iconTintColor(used: Double?, hasData: Bool, fg: NSColor, fgMuted: NSColor) -> NSColor {
        guard hasData, let used else { return fgMuted }
        if used >= 90 { return NSColor(red: 1.0, green: 0.34, blue: 0.32, alpha: 1.0) }
        if used >= 75 { return NSColor(red: 0.99, green: 0.68, blue: 0.16, alpha: 1.0) }
        return fg
    }

    private static func countdownTintColor(used: Double?, fallback: NSColor) -> NSColor {
        guard let used else { return fallback }
        if used >= 90 { return NSColor(red: 1.0, green: 0.44, blue: 0.42, alpha: 0.92) }
        if used >= 75 { return NSColor(red: 0.99, green: 0.72, blue: 0.24, alpha: 0.92) }
        return fallback
    }

    private static func statusFillColor(used: Double, neutral: NSColor) -> NSColor {
        if used >= 90 { return NSColor(red: 1.0, green: 0.34, blue: 0.32, alpha: 1.0) }
        if used >= 75 { return NSColor(red: 0.99, green: 0.68, blue: 0.16, alpha: 1.0) }
        return neutral
    }
}
