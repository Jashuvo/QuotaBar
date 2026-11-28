import AppKit
import SwiftUI

@MainActor
final class FloatingHUDController {
    private var panel: NSPanel?
    private weak var store: UsageStore?

    var isVisible: Bool {
        panel?.isVisible ?? false
    }

    init(store: UsageStore) {
        self.store = store
    }

    func toggle() {
        if isVisible {
            hide()
        } else {
            show()
        }
    }

    func show() {
        guard let store else { return }
        if panel == nil {
            let contentView = FloatingHUDView(store: store) { [weak self] in
                self?.hide()
            }
            let hosting = NSHostingController(rootView: contentView)
            hosting.view.wantsLayer = true
            hosting.view.layer?.backgroundColor = NSColor.clear.cgColor

            let p = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 290, height: 54),
                styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            p.level = .floating
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.isMovableByWindowBackground = true
            p.hidesOnDeactivate = false
            p.contentViewController = hosting

            if let screen = NSScreen.main {
                let vis = screen.visibleFrame
                p.setFrameOrigin(NSPoint(x: vis.maxX - 310, y: vis.maxY - 68))
            }
            self.panel = p
        }
        panel?.orderFrontRegardless()
    }

    func hide() {
        panel?.orderOut(nil)
    }
}

private struct FloatingHUDView: View {
    @ObservedObject var store: UsageStore
    let onClose: () -> Void
    @State private var isHovered = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let now = context.date
            let enabled = ProviderID.allCases.filter { store.settings.enabledProviders.contains($0) }
            let showRem = store.settings.showRemainingInsteadOfUsed

            HStack(spacing: 12) {
                ForEach(enabled) { id in
                    let snap = store.snapshots[id]
                    let primaryWin = snap?.primaryWindow
                    let weeklyWin = snap?.secondaryWindow
                    let bottleneck = snap?.bottleneckPercent(now: now)
                    let displayPct = bottleneck.map { showRem ? max(0, 100 - $0) : $0 }

                    HStack(spacing: 6) {
                        ZStack {
                            Circle()
                                .stroke(Color.primary.opacity(0.12), lineWidth: 2.6)
                                .frame(width: 28, height: 28)

                            if let primaryWin {
                                let frac = primaryWin.fillFraction(showRemaining: showRem, now: now)
                                Circle()
                                    .trim(from: 0, to: CGFloat(frac))
                                    .stroke(
                                        colorFor(primaryWin.effectiveUsedPercent(now: now), provider: id),
                                        style: StrokeStyle(lineWidth: 2.6, lineCap: .round)
                                    )
                                    .rotationEffect(.degrees(-90))
                                    .frame(width: 28, height: 28)
                            }

                            if let weeklyWin {
                                let frac = weeklyWin.fillFraction(showRemaining: showRem, now: now)
                                Circle()
                                    .trim(from: 0, to: CGFloat(frac))
                                    .stroke(
                                        colorFor(weeklyWin.effectiveUsedPercent(now: now), provider: id).opacity(0.85),
                                        style: StrokeStyle(lineWidth: 2.0, lineCap: .round)
                                    )
                                    .rotationEffect(.degrees(-90))
                                    .frame(width: 21, height: 21)
                            }

                            BrandVectorIcon(
                                provider: id,
                                size: 10,
                                color: bottleneck != nil ? id.accentColor : .secondary
                            )
                        }

                        VStack(alignment: .leading, spacing: 0.5) {
                            Text(displayPct.map { "\(Int($0.rounded()))%" } ?? "–")
                                .font(.system(size: 12, weight: .bold, design: .monospaced))
                                .foregroundStyle(bottleneck.map { textColor(for: $0) } ?? .secondary)
                            Text(id.shortCode)
                                .font(.system(size: 8.5, weight: .semibold, design: .rounded))
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if isHovered {
                    HStack(spacing: 4) {
                        Button {
                            store.refreshNow()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 20, height: 20)
                                .background(Circle().fill(Color.primary.opacity(0.08)))
                        }
                        .buttonStyle(.plain)

                        Button(action: onClose) {
                            Image(systemName: "xmark")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(.secondary)
                                .frame(width: 20, height: 20)
                                .background(Circle().fill(Color.primary.opacity(0.08)))
                        }
                        .buttonStyle(.plain)
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.85)))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(
                Capsule(style: .continuous)
                    .fill(.ultraThickMaterial)
                    .overlay(
                        Capsule(style: .continuous)
                            .stroke(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.42), Color.white.opacity(0.08)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.85
                            )
                    )
            )
            .shadow(color: Color.black.opacity(0.28), radius: 14, y: 6)
            .padding(6)
            .onHover { hovering in
                withAnimation(.easeInOut(duration: 0.16)) {
                    isHovered = hovering
                }
            }
        }
    }

    private func colorFor(_ used: Double, provider: ProviderID) -> Color {
        if used >= 90 { return Color(red: 0.96, green: 0.32, blue: 0.34) }
        if used >= 75 { return Color(red: 0.98, green: 0.64, blue: 0.18) }
        return provider.accentColor
    }

    private func textColor(for used: Double) -> Color {
        if used >= 90 { return Color(red: 0.96, green: 0.32, blue: 0.34) }
        if used >= 75 { return Color(red: 0.98, green: 0.64, blue: 0.18) }
        return .primary
    }
}
