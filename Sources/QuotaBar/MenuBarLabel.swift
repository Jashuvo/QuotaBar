import AppKit
import Foundation

/// Swiss Monochrome & Stats-Stacked macOS Menu Bar renderer with glanceable
/// amber/red warning icon states and inline reset countdowns.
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
        let enabled = ProviderID.allCases.filter { store.settings.enabledProviders.contains($0) }
        let now = Date()

        let rawItems = enabled.map { id -> ItemData in
            let snap = store.snapshots[id]
            return ItemData(
                provider: id,
                primaryUsed: snap?.primaryWindow?.effectiveUsedPercent(now: now),
                secondaryUsed: snap?.secondaryWindow?.effectiveUsedPercent(now: now),
                bottleneckUsed: snap?.bottleneckPercent(now: now),
                countdown: store.settings.showResetCountdownInMenuBar ? snap?.limitingResetCountdown(now: now) : nil,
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
        let iconSize: CGFloat = 12.0
        let iconGap: CGFloat = 4.0
        let itemSpacing: CGFloat = (mode == .statsStacked) ? 9.0 : 11.0
        let sidePad: CGFloat = 4.0

        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let fg: NSColor = isDark ? NSColor.white.withAlphaComponent(0.94) : NSColor.black.withAlphaComponent(0.88)
        let fgSecondary: NSColor = isDark ? NSColor.white.withAlphaComponent(0.58) : NSColor.black.withAlphaComponent(0.54)
        let fgMuted: NSColor = isDark ? NSColor.white.withAlphaComponent(0.36) : NSColor.black.withAlphaComponent(0.32)
        let track: NSColor = isDark ? NSColor.white.withAlphaComponent(0.20) : NSColor.black.withAlphaComponent(0.16)
        let strokeColor: NSColor = isDark ? NSColor.white.withAlphaComponent(0.45) : NSColor.black.withAlphaComponent(0.38)
        let dividerColor: NSColor = isDark ? NSColor.white.withAlphaComponent(0.16) : NSColor.black.withAlphaComponent(0.14)

        let pctFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        let stackedFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .bold)
        let countdownFont = NSFont.monospacedDigitSystemFont(ofSize: 9.0, weight: .medium)
        let stackedCountdownFont = NSFont.monospacedDigitSystemFont(ofSize: 8.0, weight: .medium)

        var widths: [CGFloat] = []
        var labels: [String?] = []

        for item in items {
            let cdText = item.countdown
            let cdW: CGFloat = cdText.map { ($0 as NSString).size(withAttributes: [.font: countdownFont]).width + 3.5 } ?? 0

            switch mode {
            case .statsStacked:
                if let used = item.bottleneckUsed {
                    let val = showRemaining ? max(0, 100 - used) : used
                    let str = "\(Int(val.rounded()))%"
                    let botW = (str as NSString).size(withAttributes: [.font: stackedFont]).width
                    let topCdW: CGFloat = cdText.map { ($0 as NSString).size(withAttributes: [.font: stackedCountdownFont]).width + 2.5 } ?? 0
                    let topW = 9.5 + topCdW
                    widths.append(max(20.0, max(botW, topW) + 2.0))
                    labels.append(str)
                } else {
                    widths.append(18.0)
                    labels.append("–")
                }
            case .batteryCapsules:
                widths.append(iconSize + iconGap + 21.0 + cdW)
                labels.append(nil)
            case .dualBars:
                widths.append(iconSize + iconGap + 18.0 + cdW)
                labels.append(nil)
            case .swissNative, .highestOnly:
                if let used = item.bottleneckUsed {
                    let val = showRemaining ? max(0, 100 - used) : used
                    let str = "\(Int(val.rounded()))%"
                    let tw = (str as NSString).size(withAttributes: [.font: pctFont]).width
                    widths.append(iconSize + iconGap + tw + cdW)
                    labels.append(str)
                } else {
                    widths.append(iconSize + 2.0)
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

                if mode == .statsStacked {
                    let miniIcon: CGFloat = 9.5
                    let cdStr = item.countdown
                    let cdAttrs: [NSAttributedString.Key: Any] = [
                        .font: stackedCountdownFont,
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
                            .font: stackedFont,
                            .foregroundColor: (hasData ? fg : fgMuted).withAlphaComponent(alpha)
                        ]
                        let tSize = (str as NSString).size(withAttributes: attrs)
                        (str as NSString).draw(at: NSPoint(x: x + (itemW - tSize.width) / 2.0, y: 0.4), withAttributes: attrs)
                    }
                } else {
                    let iconRect = NSRect(x: x, y: midY - iconSize / 2.0, width: iconSize, height: iconSize)
                    BrandIconDrawer.draw(item.provider, in: iconRect, color: iconTint)

                    let contentX = x + iconSize + iconGap
                    var afterContentX = contentX

                    switch mode {
                    case .batteryCapsules:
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
                                let fillColor = statusFillColor(used: used, neutral: fg).withAlphaComponent(alpha)
                                fillColor.setFill()
                                NSBezierPath(roundedRect: fillRect, xRadius: 1.5, yRadius: 1.5).fill()
                            }
                        }
                        afterContentX = contentX + 21.0

                    case .dualBars:
                        let barW: CGFloat = 18.0
                        let topRect = NSRect(x: contentX, y: midY + 1.4, width: barW, height: 3.0)
                        let botRect = NSRect(x: contentX, y: midY - 4.2, width: barW, height: 2.6)
                        drawMiniBar(in: topRect, used: item.primaryUsed, showRemaining: showRemaining, neutral: fg, track: track, alpha: alpha)
                        drawMiniBar(in: botRect, used: item.secondaryUsed ?? item.primaryUsed, showRemaining: showRemaining, neutral: fg, track: track, alpha: alpha * 0.85)
                        afterContentX = contentX + barW

                    case .swissNative, .highestOnly, .statsStacked:
                        if let str = labels[idx] {
                            let attrs: [NSAttributedString.Key: Any] = [
                                .font: pctFont,
                                .foregroundColor: fg.withAlphaComponent(alpha)
                            ]
                            let tSize = (str as NSString).size(withAttributes: attrs)
                            (str as NSString).draw(at: NSPoint(x: contentX, y: midY - tSize.height / 2.0 - 0.3), withAttributes: attrs)
                            afterContentX = contentX + tSize.width
                        }
                    }

                    // Draw compact reset countdown right next to each bar/percentage
                    if let cdStr = item.countdown {
                        let cdAttrs: [NSAttributedString.Key: Any] = [
                            .font: countdownFont,
                            .foregroundColor: cdTint
                        ]
                        let cdSize = (cdStr as NSString).size(withAttributes: cdAttrs)
                        (cdStr as NSString).draw(
                            at: NSPoint(x: afterContentX + 3.5, y: midY - cdSize.height / 2.0 - 0.2),
                            withAttributes: cdAttrs
                        )
                    }
                }

                x += itemW
                if idx < items.count - 1 {
                    let divX = x + itemSpacing / 2.0
                    let div = NSBezierPath()
                    div.move(to: NSPoint(x: divX, y: midY - 5.2))
                    div.line(to: NSPoint(x: divX, y: midY + 5.2))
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

    /// Turns the provider icon warm amber at 75%+ used and crisp red at 90%+ used.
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
