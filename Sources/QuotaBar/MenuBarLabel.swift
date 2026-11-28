import AppKit
import Foundation

/// Swiss Monochrome & Stats-Stacked macOS Menu Bar renderer designed to blend
/// seamlessly alongside native Apple Control Center icons and utilities like Stats.
enum MenuBarLabelRenderer {
    private struct ItemData {
        let provider: ProviderID
        let primaryUsed: Double?
        let secondaryUsed: Double?
        let bottleneckUsed: Double?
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
        let fgMuted: NSColor = isDark ? NSColor.white.withAlphaComponent(0.36) : NSColor.black.withAlphaComponent(0.32)
        let track: NSColor = isDark ? NSColor.white.withAlphaComponent(0.20) : NSColor.black.withAlphaComponent(0.16)
        let strokeColor: NSColor = isDark ? NSColor.white.withAlphaComponent(0.45) : NSColor.black.withAlphaComponent(0.38)
        let dividerColor: NSColor = isDark ? NSColor.white.withAlphaComponent(0.16) : NSColor.black.withAlphaComponent(0.14)

        let pctFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        let stackedFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .bold)

        var widths: [CGFloat] = []
        var labels: [String?] = []

        for item in items {
            switch mode {
            case .statsStacked:
                if let used = item.bottleneckUsed {
                    let val = showRemaining ? max(0, 100 - used) : used
                    let str = "\(Int(val.rounded()))%"
                    let tw = (str as NSString).size(withAttributes: [.font: stackedFont]).width
                    widths.append(max(20.0, tw + 2.0))
                    labels.append(str)
                } else {
                    widths.append(18.0)
                    labels.append("–")
                }
            case .batteryCapsules:
                widths.append(iconSize + iconGap + 21.0)
                labels.append(nil)
            case .dualBars:
                widths.append(iconSize + iconGap + 18.0)
                labels.append(nil)
            case .swissNative, .highestOnly:
                if let used = item.bottleneckUsed {
                    let val = showRemaining ? max(0, 100 - used) : used
                    let str = "\(Int(val.rounded()))%"
                    let tw = (str as NSString).size(withAttributes: [.font: pctFont]).width
                    widths.append(iconSize + iconGap + tw)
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

                if mode == .statsStacked {
                    // Two-row Stats-style compact stack: crisp 9.5pt brand icon on top, bold 9.5pt % below
                    let miniIcon: CGFloat = 9.5
                    let iconRect = NSRect(x: x + (itemW - miniIcon) / 2.0, y: 11.2, width: miniIcon, height: miniIcon)
                    BrandIconDrawer.draw(item.provider, in: iconRect, color: (hasData ? fg : fgMuted).withAlphaComponent(alpha))

                    if let used = item.bottleneckUsed, used >= 75 {
                        let badgeColor = used >= 90 ? NSColor.systemRed : NSColor.systemOrange
                        let dot = NSRect(x: iconRect.maxX - 1.2, y: iconRect.maxY - 2.6, width: 3.4, height: 3.4)
                        badgeColor.withAlphaComponent(alpha).setFill()
                        NSBezierPath(ovalIn: dot).fill()
                    } else if !hasData {
                        let dot = NSRect(x: iconRect.maxX - 1.2, y: iconRect.maxY - 2.6, width: 3.4, height: 3.4)
                        NSColor.systemOrange.withAlphaComponent(0.85).setFill()
                        NSBezierPath(ovalIn: dot).fill()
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
                    BrandIconDrawer.draw(item.provider, in: iconRect, color: (hasData ? fg : fgMuted).withAlphaComponent(alpha))

                    if let used = item.bottleneckUsed, used >= 75 {
                        let badgeColor = used >= 90 ? NSColor.systemRed : NSColor.systemOrange
                        let dot = NSRect(x: iconRect.maxX - 2.2, y: iconRect.maxY - 2.6, width: 3.8, height: 3.8)
                        badgeColor.withAlphaComponent(alpha).setFill()
                        NSBezierPath(ovalIn: dot).fill()
                    } else if !hasData {
                        let dot = NSRect(x: iconRect.maxX - 2.2, y: iconRect.maxY - 2.6, width: 3.8, height: 3.8)
                        NSColor.systemOrange.withAlphaComponent(0.85).setFill()
                        NSBezierPath(ovalIn: dot).fill()
                    }

                    let contentX = x + iconSize + iconGap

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

                    case .dualBars:
                        let barW: CGFloat = 18.0
                        let topRect = NSRect(x: contentX, y: midY + 1.4, width: barW, height: 3.0)
                        let botRect = NSRect(x: contentX, y: midY - 4.2, width: barW, height: 2.6)
                        drawMiniBar(in: topRect, used: item.primaryUsed, showRemaining: showRemaining, neutral: fg, track: track, alpha: alpha)
                        drawMiniBar(in: botRect, used: item.secondaryUsed ?? item.primaryUsed, showRemaining: showRemaining, neutral: fg, track: track, alpha: alpha * 0.85)

                    case .swissNative, .highestOnly, .statsStacked:
                        if let str = labels[idx] {
                            let attrs: [NSAttributedString.Key: Any] = [
                                .font: pctFont,
                                .foregroundColor: fg.withAlphaComponent(alpha)
                            ]
                            let tSize = (str as NSString).size(withAttributes: attrs)
                            (str as NSString).draw(at: NSPoint(x: contentX, y: midY - tSize.height / 2.0 - 0.3), withAttributes: attrs)
                        }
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

    private static func statusFillColor(used: Double, neutral: NSColor) -> NSColor {
        if used >= 90 { return NSColor.systemRed }
        if used >= 75 { return NSColor.systemOrange }
        return neutral
    }
}
