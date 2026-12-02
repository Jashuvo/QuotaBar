import AppKit
import SwiftUI

struct PopoverView: View {
    @ObservedObject var store: UsageStore
    var onToggleHUD: (() -> Void)? = nil
    @State private var copiedFeedback: String?
    @State private var hudPinned = false
    @Namespace private var tabNamespace

    var body: some View {
        let enabledCount = max(1, store.settings.enabledProviders.count)
        let targetWidth: CGFloat = enabledCount >= 3 ? 588 : (enabledCount == 2 ? 472 : 360)

        VStack(spacing: 0) {
            topBar
                .padding(.horizontal, 18)
                .padding(.top, 14)
                .padding(.bottom, 12)

            Group {
                switch store.selectedTab {
                case .overview:
                    bentoOverview
                case .trends:
                    AnalyticsTabView(store: store)
                case .settings:
                    settingsView
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider().opacity(0.22)
                .padding(.horizontal, 18)

            bottomBar
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
        }
        .frame(width: targetWidth, height: 468)
        .background(Color.clear)
        .onChange(of: store.snapshotTriggerCount) { _ in
            copyCleanSnapshotToClipboard()
        }
    }

    // MARK: - Minimal Apple Control Center Top Bar

    private var topBar: some View {
        HStack(spacing: 12) {
            // Left: Clean typographic wordmark + live dot
            HStack(spacing: 7) {
                Circle()
                    .fill(store.isRefreshing ? Color.blue : Color(red: 0.20, green: 0.80, blue: 0.50))
                    .frame(width: 7, height: 7)
                    .shadow(color: (store.isRefreshing ? Color.blue : Color(red: 0.20, green: 0.80, blue: 0.50)).opacity(0.55), radius: 3)

                VStack(alignment: .leading, spacing: 0.5) {
                    Text("QuotaBar")
                        .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                    if store.isRefreshing {
                        Text("Syncing…")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                    } else if let last = store.lastRefreshDate {
                        if Date().timeIntervalSince(last) < 10 {
                            Text("Just now")
                                .font(.system(size: 9.5))
                                .foregroundStyle(.secondary)
                        } else {
                            Text("\(last, style: .relative) ago")
                                .font(.system(size: 9.5))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Spacer()

            // Center: Sleek compact segmented pill (Tab cycles)
            HStack(spacing: 2) {
                ForEach(PopoverTab.allCases) { tab in
                    let isSelected = store.selectedTab == tab
                    Button {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
                            store.selectedTab = tab
                        }
                    } label: {
                        Text(tab.rawValue)
                            .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? .primary : .secondary)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 4.5)
                            .background {
                                if isSelected {
                                    Capsule(style: .continuous)
                                        .fill(.regularMaterial)
                                        .overlay(
                                            Capsule(style: .continuous)
                                                .stroke(
                                                    LinearGradient(
                                                        colors: [Color.white.opacity(0.38), Color.white.opacity(0.10)],
                                                        startPoint: .top,
                                                        endPoint: .bottom
                                                    ),
                                                    lineWidth: 0.7
                                                )
                                        )
                                        .shadow(color: Color.black.opacity(0.12), radius: 3, y: 1)
                                        .matchedGeometryEffect(id: "TabPillV5", in: tabNamespace)
                                }
                            }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                }
            }
            .padding(2.5)
            .background(Capsule(style: .continuous).fill(Color.primary.opacity(0.07)))

            Spacer()

            // Right: Minimal Pin + Refresh icon buttons
            HStack(spacing: 6) {
                if let onToggleHUD {
                    HeaderIconBtn(
                        systemName: hudPinned ? "pin.fill" : "pin",
                        help: hudPinned ? "Hide Floating HUD (⌘P)" : "Pin Floating Mini-HUD (⌘P)",
                        highlighted: hudPinned
                    ) {
                        hudPinned.toggle()
                        onToggleHUD()
                    }
                }

                HeaderIconBtn(
                    systemName: "arrow.clockwise",
                    help: "Refresh (R or ⌘R)",
                    spinning: store.isRefreshing
                ) {
                    store.refreshNow()
                }
                .disabled(store.isRefreshing)
            }
        }
    }

    // MARK: - Wide Landscape Bento Overview

    private var bentoOverview: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let now = context.date
            let enabled = store.settings.orderedEnabledProviders
            let best = store.bestProviderNow

            HStack(alignment: .top, spacing: 12) {
                ForEach(Array(enabled.enumerated()), id: \.element) { idx, id in
                    ProviderBentoColumn(
                        provider: id,
                        shortcutIndex: idx + 1,
                        snapshot: store.snapshots[id],
                        forecast: store.snapshots[id]?.primaryWindow.flatMap { store.paceForecast(for: id, window: $0) },
                        sparklineSamples: store.recentSamples(for: id, hours: 3.0),
                        isBestNow: best == id,
                        isActiveApp: store.activeProvider == id,
                        bestAlternative: (best != nil && best != id) ? best : nil,
                        otherAccounts: otherAccounts(for: id),
                        showRemaining: store.settings.showRemainingInsteadOfUsed,
                        privacyMode: store.settings.privacyMode,
                        isRefreshing: store.isRefreshing,
                        now: now,
                        onOpenProvider: { store.openMacApp(for: $0) },
                        onRefresh: { store.refreshNow() }
                    )
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 12)
        }
    }

    private func otherAccounts(for id: ProviderID) -> [ClaudeAccountRecord] {
        let activeEmail = (store.snapshots[id]?.cleanedAccountLabel ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        // Never misclassify the active account as "+1 other acct" when activeEmail is unknown
        guard !activeEmail.isEmpty else { return [] }
        var seen = Set<String>()
        return store.accounts(for: id).filter { acc in
            let norm = acc.normalizedEmail
            guard !norm.isEmpty, norm != activeEmail else { return false }
            return seen.insert(norm).inserted
        }
    }

    // MARK: - Clean Borderless Settings

    private var settingsView: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 14) {
                // Providers row with custom order arrows
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("PROVIDERS & ORDER")
                            .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                            .tracking(0.6)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("Use ← → to reorder · Keys 1–3 open")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.tertiary)
                    }

                    HStack(spacing: 10) {
                        let order = store.settings.providerOrder + ProviderID.allCases.filter { !store.settings.providerOrder.contains($0) }
                        ForEach(Array(order.enumerated()), id: \.element) { idx, id in
                            let on = store.settings.enabledProviders.contains(id)
                            HStack(spacing: 2) {
                                if idx > 0 {
                                    Image(systemName: "chevron.left")
                                        .font(.system(size: 8.5, weight: .bold))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 16, height: 22)
                                        .contentShape(Rectangle())
                                        .onTapGesture { store.moveProvider(id, offset: -1) }
                                }
                                HStack(spacing: 5) {
                                    BrandVectorIcon(provider: id, size: 12, color: on ? id.accentColor : .secondary)
                                    Text(id.displayName)
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(on ? .primary : .secondary)
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .contentShape(Rectangle())
                                .onTapGesture { store.toggleProvider(id) }
                                if idx < order.count - 1 {
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 8.5, weight: .bold))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 16, height: 22)
                                        .contentShape(Rectangle())
                                        .onTapGesture { store.moveProvider(id, offset: 1) }
                                }
                            }
                            .padding(.horizontal, 4)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(on ? Color.primary.opacity(0.09) : Color.primary.opacity(0.03))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .stroke(on ? id.accentColor.opacity(0.45) : Color.primary.opacity(0.07), lineWidth: 0.8)
                                    )
                            )
                        }
                    }
                }

                // Display & Behavior Liquid Glass Bento Cards
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("MENU BAR & GAUGES")
                            .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                            .tracking(0.6)
                            .foregroundStyle(.secondary)

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Menu bar style")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                            Picker("Style", selection: $store.settings.displayMode) {
                                ForEach(MenuBarDisplayMode.allCases) { mode in
                                    Text(mode.title).tag(mode)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Menu bar window (⌘+Click cycles)")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                            Picker("Window", selection: $store.settings.menuBarWindow) {
                                ForEach(MenuBarWindowPreference.allCases) { win in
                                    Text(win.title).tag(win)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                        }

                        alignedSettingToggle("Remaining % (Fuel)", isOn: $store.settings.showRemainingInsteadOfUsed)
                        alignedSettingToggle("Menu bar countdowns", isOn: $store.settings.showResetCountdownInMenuBar)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(settingsCardBackground)

                    VStack(alignment: .leading, spacing: 10) {
                        Text("ALERTS & SYSTEM")
                            .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                            .tracking(0.6)
                            .foregroundStyle(.secondary)

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Session source")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                            Picker("Session source", selection: $store.settings.claudeSource) {
                                ForEach(ClaudeSourcePreference.allCases) { src in
                                    Text(src.title).tag(src)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                        }

                        HStack {
                            Text("Refresh interval")
                                .font(.system(size: 11.5))
                            Spacer()
                            Picker("Interval", selection: $store.settings.refreshIntervalSeconds) {
                                Text("1m").tag(60)
                                Text("3m").tag(180)
                                Text("5m").tag(300)
                                Text("15m").tag(900)
                                Text("Manual").tag(0)
                            }
                            .labelsHidden()
                            .frame(width: 82)
                        }

                        alignedSettingToggle("Limit & reset alerts", isOn: $store.settings.notificationsEnabled)
                        alignedSettingToggle("Privacy mode (⌘⇧H)", isOn: $store.settings.privacyMode)
                        alignedSettingToggle("Launch at Login", isOn: Binding(
                            get: { store.launchAtLogin },
                            set: { store.setLaunchAtLogin($0) }
                        ))
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(settingsCardBackground)
                }

                // Subtle power-user gesture legend
                HStack(spacing: 12) {
                    Text("⌥+Click icon: Refresh")
                    Text("·")
                    Text("⌘+Click icon: Cycle 5h/7d")
                    Text("·")
                    Text("↵ Opens Best")
                    Text("·")
                    Text("Tab: Switch tab")
                }
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(.tertiary)
                .padding(.top, 2)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 6)
        }
    }

    private func alignedSettingToggle(_ title: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 11.5))
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
    }

    private var settingsCardBackground: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(.regularMaterial)
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.white.opacity(0.14), lineWidth: 0.75)
            )
    }

    // MARK: - Clean Unified Bottom Bar

    private var bottomBar: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            HStack(spacing: 10) {
                if let next = store.nextResetSummary {
                    let tmp = QuotaWindow(label: next.label, usedPercent: 0, resetsAt: next.date)
                    let str = tmp.formattedResetCountdown(now: context.date) ?? ""
                    HStack(spacing: 5) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(next.provider.accentColor)
                        Text("Next reset:")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        Text("\(next.provider.displayName) · \(str)")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.primary.opacity(0.88))
                            .lineLimit(1)
                    }
                } else {
                    Text("⌘⇧U Toggle · ↵ Best · Tab Switch")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if let copiedFeedback {
                    Text(copiedFeedback)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color(red: 0.20, green: 0.80, blue: 0.50))
                        .transition(.opacity)
                }

                Button {
                    copyCleanSnapshotToClipboard()
                } label: {
                    Image(systemName: "camera")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help("Share Clean Snapshot (⌘⇧S · auto-masks emails)")

                Button {
                    store.copySummaryToClipboard()
                    flashCopied("Summary copied")
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help("Copy usage summary")

                Button {
                    store.copyDiagnosticsToClipboard()
                    flashCopied("Diagnostics copied")
                } label: {
                    Image(systemName: "stethoscope")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help("Copy diagnostics")

                Button {
                    NSApplication.shared.terminate(nil)
                } label: {
                    Text("Quit")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .focusable(false)
            }
        }
    }

    private func copyCleanSnapshotToClipboard() {
        let enabled = store.settings.orderedEnabledProviders
        let best = store.bestProviderNow
        let now = Date()
        let snapView = ShareSnapshotCardView(
            providers: enabled,
            snapshots: store.snapshots,
            forecasts: Dictionary(uniqueKeysWithValues: enabled.compactMap { id in
                store.snapshots[id]?.primaryWindow.flatMap { store.paceForecast(for: id, window: $0) }.map { (id, $0) }
            }),
            sparklines: Dictionary(uniqueKeysWithValues: enabled.map { ($0, store.recentSamples(for: $0, hours: 3.0)) }),
            bestProvider: best,
            showRemaining: store.settings.showRemainingInsteadOfUsed,
            now: now
        )
        let renderer = ImageRenderer(content: snapView)
        renderer.scale = 2.0
        if let nsImage = renderer.nsImage {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.writeObjects([nsImage])
            if let tiff = nsImage.tiffRepresentation,
               let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                pb.setData(png, forType: .png)
            }
            flashCopied("Snapshot copied")
        }
    }

    private func flashCopied(_ text: String) {
        withAnimation(.easeOut(duration: 0.15)) { copiedFeedback = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            withAnimation(.easeOut(duration: 0.2)) { copiedFeedback = nil }
        }
    }
}

// MARK: - Studio-Framed Clean Snapshot Renderer (Auto-Masked Privacy)

private struct ShareSnapshotCardView: View {
    let providers: [ProviderID]
    let snapshots: [ProviderID: ProviderSnapshot]
    let forecasts: [ProviderID: PaceForecast]
    let sparklines: [ProviderID: [UsageSample]]
    let bestProvider: ProviderID?
    let showRemaining: Bool
    let now: Date

    var body: some View {
        let count = max(1, providers.count)
        let innerWidth: CGFloat = count >= 3 ? 588 : (count == 2 ? 472 : 360)

        ZStack {
            // Studio dark gradient backdrop
            LinearGradient(
                colors: [
                    Color(red: 0.08, green: 0.09, blue: 0.13),
                    Color(red: 0.11, green: 0.12, blue: 0.17),
                    Color(red: 0.07, green: 0.08, blue: 0.11)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [Color(red: 0.28, green: 0.56, blue: 0.99).opacity(0.18), Color.clear],
                center: .topTrailing,
                startRadius: 20,
                endRadius: 340
            )
            RadialGradient(
                colors: [Color(red: 0.20, green: 0.80, blue: 0.50).opacity(0.12), Color.clear],
                center: .bottomLeading,
                startRadius: 20,
                endRadius: 300
            )

            VStack(spacing: 12) {
                HStack {
                    HStack(spacing: 7) {
                        Circle()
                            .fill(Color(red: 0.20, green: 0.80, blue: 0.50))
                            .frame(width: 7, height: 7)
                        Text("QuotaBar")
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white)
                    }
                    Spacer()
                    Text(formattedTimestamp)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.55))
                }
                .padding(.horizontal, 6)

                HStack(alignment: .top, spacing: 12) {
                    ForEach(Array(providers.enumerated()), id: \.element) { idx, id in
                        ProviderBentoColumn(
                            provider: id,
                            shortcutIndex: idx + 1,
                            snapshot: snapshots[id],
                            forecast: forecasts[id],
                            sparklineSamples: sparklines[id] ?? [],
                            isBestNow: bestProvider == id,
                            isActiveApp: false,
                            bestAlternative: (bestProvider != nil && bestProvider != id) ? bestProvider : nil,
                            otherAccounts: [],
                            showRemaining: showRemaining,
                            privacyMode: true, // Always mask emails in shared snapshots
                            isRefreshing: false,
                            now: now,
                            onOpenProvider: { _ in },
                            onRefresh: {}
                        )
                    }
                }
                .frame(height: 368)
            }
            .padding(16)
            .frame(width: innerWidth)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Color(red: 0.13, green: 0.14, blue: 0.16).opacity(0.92))
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .stroke(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.24), Color.white.opacity(0.06)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 1
                            )
                    )
                    .shadow(color: Color.black.opacity(0.45), radius: 22, y: 12)
            )
            .padding(26)
        }
        .environment(\.colorScheme, .dark)
    }

    private var formattedTimestamp: String {
        let df = DateFormatter()
        df.dateFormat = "MMM d · h:mm a"
        return df.string(from: now)
    }
}

// MARK: - Single Unified Provider Bento Column

private struct ProviderBentoColumn: View {
    let provider: ProviderID
    let shortcutIndex: Int
    let snapshot: ProviderSnapshot?
    let forecast: PaceForecast?
    let sparklineSamples: [UsageSample]
    let isBestNow: Bool
    let isActiveApp: Bool
    let bestAlternative: ProviderID?
    let otherAccounts: [ClaudeAccountRecord]
    let showRemaining: Bool
    let privacyMode: Bool
    let isRefreshing: Bool
    let now: Date
    let onOpenProvider: (ProviderID) -> Void
    let onRefresh: () -> Void

    @State private var isHovered = false
    @State private var showTrace = false
    @State private var showAccounts = false
    @State private var copiedCLI = false

    private var currentBottleneckUsed: Double {
        guard let snap = snapshot, snap.status == .ok else { return 0 }
        return snap.bottleneckPercent(now: now) ?? 0
    }

    /// 0.2-second visual hierarchy rim tint: critical crimson, warning amber, or emerald for ★ Best
    private var hierarchyTint: Color? {
        guard let snap = snapshot, snap.status == .ok else { return nil }
        let used = snap.bottleneckPercent(now: now) ?? 0
        if used >= 90 { return UsageLevel.critical.color }
        if used >= 75 { return UsageLevel.warning.color }
        if isBestNow { return Color(red: 0.20, green: 0.80, blue: 0.50) }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: showAccounts ? 6 : 9) {
            // Identity Row + LIVE / ★ Best micro-badge (badge sits on title row so email gets full width)
            HStack(alignment: .top, spacing: 7) {
                BrandVectorIcon(provider: provider, size: 15, color: provider.accentColor)
                    .frame(width: 24, height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(provider.accentColor.opacity(0.15))
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .stroke(provider.accentColor.opacity(0.28), lineWidth: 0.6)
                            )
                    )
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 4) {
                        Text(provider.displayName)
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .lineLimit(1)

                        Spacer(minLength: 2)

                        if isActiveApp {
                            HStack(spacing: 3.5) {
                                Circle()
                                    .fill(provider.accentColor)
                                    .frame(width: 5, height: 5)
                                    .shadow(color: provider.accentColor.opacity(0.8), radius: 2.5)
                                Text("LIVE")
                                    .font(.system(size: 8, weight: .bold, design: .rounded))
                                    .tracking(0.4)
                                    .foregroundStyle(provider.accentColor)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(provider.accentColor.opacity(0.14))
                                    .overlay(
                                        Capsule(style: .continuous)
                                            .stroke(provider.accentColor.opacity(0.32), lineWidth: 0.6)
                                    )
                            )
                            .help("\(provider.displayName) is your active app")
                        } else if isBestNow {
                            HStack(spacing: 3) {
                                Image(systemName: "star.fill")
                                    .font(.system(size: 7.5))
                                Text("Best")
                                    .font(.system(size: 8.5, weight: .bold, design: .rounded))
                            }
                            .foregroundStyle(Color(red: 0.20, green: 0.80, blue: 0.50))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(Color(red: 0.20, green: 0.80, blue: 0.50).opacity(0.13))
                                    .overlay(
                                        Capsule(style: .continuous)
                                            .stroke(Color(red: 0.20, green: 0.80, blue: 0.50).opacity(0.30), lineWidth: 0.6)
                                    )
                            )
                            .help("Most headroom right now · Press Return to open")
                        }
                    }

                    Text(subtitleText)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(subtitleText)
                }
            }

            if let snap = snapshot, snap.status == .ok {
                let primaryWin = snap.primaryWindow
                let weeklyWin = snap.secondaryWindow
                let primaryUsed = primaryWin?.effectiveUsedPercent(now: now) ?? 0
                let weeklyUsed = weeklyWin?.effectiveUsedPercent(now: now) ?? 0
                let isWeeklyMaxed = weeklyWin != nil && weeklyUsed >= 99.5
                let isFiveHourMaxed = primaryWin != nil && primaryUsed >= 99.5
                let bottleneckUsed = snap.bottleneckPercent(now: now) ?? 0
                let headlineVal = showRemaining ? max(0, 100 - bottleneckUsed) : bottleneckUsed
                let unitLabel = showRemaining ? "left" : "used"
                let haloColor = ringGlowColor(for: bottleneckUsed, provider: provider)
                let captionColor = statusCaptionColor(bottleneckUsed: bottleneckUsed, isStale: snap.isCachedStale, forecast: forecast)
                let captionText = statusCaption(
                    bottleneckUsed: bottleneckUsed,
                    isFiveHourMaxed: isFiveHourMaxed,
                    isWeeklyMaxed: isWeeklyMaxed,
                    isStale: snap.isCachedStale,
                    forecast: forecast
                )

                VStack(spacing: 6) {
                    // Luminous Dual-Ring Precision Gauge
                    ZStack {
                        // Soft radial ambient glow behind rings
                        Circle()
                            .fill(
                                RadialGradient(
                                    colors: [haloColor.opacity(0.20), haloColor.opacity(0.04), Color.clear],
                                    center: .center,
                                    startRadius: 6,
                                    endRadius: 46
                                )
                            )
                            .frame(width: 88, height: 88)

                        // Outer track (5-Hour)
                        Circle()
                            .stroke(Color.primary.opacity(0.09), lineWidth: 5.4)
                            .frame(width: 70, height: 70)

                        if let primaryWin {
                            let fill = primaryWin.fillFraction(showRemaining: showRemaining, now: now)
                            if isWeeklyMaxed {
                                // Dim outer 5-Hour ring when Weekly is 0% so the gauge never looks full/ready
                                Circle()
                                    .trim(from: 0, to: CGFloat(fill))
                                    .stroke(
                                        Color.primary.opacity(0.18),
                                        style: StrokeStyle(lineWidth: 5.4, lineCap: .round)
                                    )
                                    .rotationEffect(.degrees(-90))
                                    .frame(width: 70, height: 70)
                            } else {
                                Circle()
                                    .trim(from: 0, to: CGFloat(fill))
                                    .stroke(
                                        ringStroke(for: primaryUsed, provider: provider),
                                        style: StrokeStyle(lineWidth: 5.4, lineCap: .round)
                                    )
                                    .rotationEffect(.degrees(-90))
                                    .frame(width: 70, height: 70)
                                    .shadow(color: ringGlowColor(for: primaryUsed, provider: provider).opacity(0.38), radius: 4, y: 0)
                                    .animation(.spring(response: 0.5, dampingFraction: 0.85), value: fill)
                            }
                        }

                        // Inner track (Weekly)
                        Circle()
                            .stroke(Color.primary.opacity(0.08), lineWidth: 4.0)
                            .frame(width: 53, height: 53)

                        if let weeklyWin {
                            let fill = weeklyWin.fillFraction(showRemaining: showRemaining, now: now)
                            Circle()
                                .trim(from: 0, to: CGFloat(fill))
                                .stroke(
                                    ringStroke(for: weeklyUsed, provider: provider).opacity(isFiveHourMaxed ? 0.35 : 0.88),
                                    style: StrokeStyle(lineWidth: 4.0, lineCap: .round)
                                )
                                .rotationEffect(.degrees(-90))
                                .frame(width: 53, height: 53)
                                .animation(.spring(response: 0.5, dampingFraction: 0.85), value: fill)
                        }

                        // Machined inner glass medallion
                        Circle()
                            .fill(Color.primary.opacity(0.045))
                            .overlay(
                                Circle()
                                    .stroke(Color.white.opacity(0.10), lineWidth: 0.6)
                            )
                            .frame(width: 37, height: 37)

                        BrandVectorIcon(provider: provider, size: 17, color: provider.accentColor)
                    }
                    .frame(height: 76)

                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text("\(Int(headlineVal.rounded()))%")
                            .font(.system(size: 22.5, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .foregroundStyle(headlineColor(used: bottleneckUsed))
                        Text(unitLabel)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }

                    // Frosted Status Pill
                    HStack(spacing: 4.5) {
                        Circle()
                            .fill(captionColor)
                            .frame(width: 4.5, height: 4.5)
                        Text(captionText)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(captionColor)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(captionColor.opacity(0.11))
                            .overlay(
                                Capsule(style: .continuous)
                                    .stroke(captionColor.opacity(0.24), lineWidth: 0.6)
                            )
                    )

                    if sparklineSamples.count >= 2 {
                        MicroBurnSparkline(
                            samples: sparklineSamples,
                            showRemaining: showRemaining,
                            color: isWeeklyMaxed ? UsageLevel.critical.color : provider.accentColor
                        )
                        .frame(height: 16)
                        .padding(.horizontal, 10)
                        .padding(.top, 1)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 1)

                Divider().opacity(0.18)

                // Clean Typographic 5h & Weekly Fuel Bars with Pace Tick
                VStack(spacing: 9) {
                    if let primaryWin {
                        FuelMetricRow(
                            title: shortWindowTitle(primaryWin.label, fallback: "5-Hour"),
                            window: primaryWin,
                            showRemaining: showRemaining,
                            blockedByNote: isWeeklyMaxed ? "Blocked by Weekly" : nil,
                            now: now
                        )
                    }
                    if let weeklyWin {
                        FuelMetricRow(
                            title: shortWindowTitle(weeklyWin.label, fallback: "Weekly"),
                            window: weeklyWin,
                            showRemaining: showRemaining,
                            dailyBudgetNote: dailySafeBudgetNote(for: weeklyWin, now: now),
                            now: now
                        )
                    }
                }

                Spacer(minLength: 3)

                // Subtle bottom footer inside column (includes 1-click Switch when maxed)
                HStack(spacing: 6) {
                    if !otherAccounts.isEmpty {
                        Button {
                            withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                                showAccounts.toggle()
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Text(showAccounts ? "Hide accounts" : "+\(otherAccounts.count) other acct")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Image(systemName: showAccounts ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 7.5, weight: .bold))
                            }
                            .foregroundStyle(provider.accentColor)
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                    } else if bottleneckUsed >= 90, let alt = bestAlternative {
                        Button {
                            onOpenProvider(alt)
                        } label: {
                            Text("Use \(alt.displayName) ↗")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(Color(red: 0.20, green: 0.80, blue: 0.50))
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                    } else if let plan = snap.cleanedPlanLabel {
                        Text(plan)
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button {
                        onOpenProvider(provider)
                    } label: {
                        HStack(spacing: 3) {
                            Text("Open")
                                .font(.system(size: 10, weight: .semibold))
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 8.5, weight: .bold))
                        }
                        .foregroundStyle(isHovered ? Color.primary.opacity(0.88) : Color.secondary)
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .help("Open \(provider.displayName) (Press \(shortcutIndex))")
                }

                if showAccounts, !otherAccounts.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(otherAccounts.prefix(3)) { acc in
                            let h5 = acc.effectiveFiveHourUsed(now: now).map { showRemaining ? Int((100 - $0).rounded()) : Int($0.rounded()) }
                            let wk = acc.effectiveWeeklyUsed(now: now).map { showRemaining ? Int((100 - $0).rounded()) : Int($0.rounded()) }
                            let displayName = privacyMode ? "other@example.com" : (acc.email.split(separator: "@").first.map(String.init) ?? acc.email)
                            let resetNote = secondaryAccountResetNote(for: acc, now: now)
                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 4) {
                                    Text(displayName)
                                        .font(.system(size: 9.5, weight: .medium))
                                        .foregroundStyle(.primary.opacity(0.88))
                                        .lineLimit(1)
                                    Spacer(minLength: 2)
                                    Text("5h \(h5.map { "\($0)%" } ?? "–") · 7d \(wk.map { "\($0)%" } ?? "–")")
                                        .font(.system(size: 9, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                                if let resetNote {
                                    Text(resetNote)
                                        .font(.system(size: 8.5))
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                    .padding(.top, 2)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            } else if let snap = snapshot {
                // Needs Auth / Offline state
                VStack(alignment: .leading, spacing: 8) {
                    Spacer(minLength: 4)

                    Text(snap.statusMessage ?? "Unavailable")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 6) {
                        Button {
                            onOpenProvider(provider)
                        } label: {
                            Text("Open \(provider.displayName)")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(provider.accentColor))
                        }
                        .buttonStyle(.plain)
                        .focusable(false)

                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(provider.cliLoginCommand, forType: .string)
                            copiedCLI = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copiedCLI = false }
                        } label: {
                            Text(copiedCLI ? "Copied!" : "Copy CLI")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.primary.opacity(0.85))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(Color.primary.opacity(0.08)))
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                    }

                    if !snap.diagnosticTrace.isEmpty {
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) { showTrace.toggle() }
                        } label: {
                            Text(showTrace ? "Hide details" : "Check details")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .focusable(false)

                        if showTrace {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 2) {
                                    ForEach(Array(snap.diagnosticTrace.enumerated()), id: \.offset) { _, line in
                                        Text("• \(line)")
                                            .font(.system(size: 9, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .frame(maxHeight: 68)
                        }
                    }

                    Spacer(minLength: 4)
                }
            } else {
                VStack(spacing: 8) {
                    Spacer()
                    ProgressView().controlSize(.small)
                    Text(isRefreshing ? "Syncing…" : "Waiting…")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(.regularMaterial)

                // Ambient provider tint
                RadialGradient(
                    colors: [provider.accentColor.opacity(isHovered ? 0.12 : 0.065), Color.clear],
                    center: .topLeading,
                    startRadius: 2,
                    endRadius: 140
                )
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                // 0.2s hierarchy top wash (emerald for Best, amber/crimson for low headroom)
                if let tint = hierarchyTint {
                    LinearGradient(
                        colors: [tint.opacity(0.11), tint.opacity(0.02), Color.clear],
                        startPoint: .top,
                        endPoint: .center
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
        )
        .overlay(
            ZStack {
                // Crisp top-lit Liquid Glass bezel (or hierarchy status rim)
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(
                        LinearGradient(
                            colors: [
                                (hierarchyTint ?? Color.white).opacity(hierarchyTint != nil ? (isHovered ? 0.62 : 0.44) : (isHovered ? 0.38 : 0.22)),
                                (hierarchyTint ?? Color.white).opacity(hierarchyTint != nil ? 0.10 : 0.05)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: hierarchyTint != nil ? 1.0 : 0.75
                    )

                // Razor-sharp top-edge specular accent line on Best / Low cards
                if let tint = hierarchyTint {
                    VStack {
                        LinearGradient(
                            colors: [Color.clear, tint.opacity(0.85), Color.clear],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(height: 1.4)
                        .padding(.horizontal, 26)
                        Spacer()
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
        )
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.16)) { isHovered = hovering }
        }
    }

    private var subtitleText: String {
        if let account = snapshot?.cleanedAccountLabel {
            return privacyMode ? "you@example.com" : account
        }
        if let source = snapshot?.sourceName { return source }
        return "Not connected"
    }

    private func dailySafeBudgetNote(for weekly: QuotaWindow, now: Date) -> String? {
        guard let resetsAt = weekly.resetsAt else { return nil }
        let daysLeft = resetsAt.timeIntervalSince(now) / 86_400.0
        guard daysLeft >= 0.75 else { return nil }
        let rem = weekly.remainingPercent(now: now)
        guard rem >= 2 else { return nil }
        let perDay = Int((rem / daysLeft).rounded())
        return "~\(max(1, perDay))%/day"
    }

    private func secondaryAccountResetNote(for acc: ClaudeAccountRecord, now: Date) -> String? {
        if let wkReset = acc.weeklyResetsAt, wkReset > now {
            let tmp = QuotaWindow(label: "Weekly", usedPercent: acc.weeklyUsed ?? 0, resetsAt: wkReset)
            if let str = tmp.formattedResetCountdown(now: now) {
                return "Weekly resets \(str)"
            }
        }
        if let h5Reset = acc.fiveHourResetsAt, h5Reset > now {
            let tmp = QuotaWindow(label: "5-Hour", usedPercent: acc.fiveHourUsed ?? 0, resetsAt: h5Reset)
            if let str = tmp.formattedResetCountdown(now: now) {
                return "5h resets \(str)"
            }
        }
        let rel = RelativeDateTimeFormatter()
        rel.unitsStyle = .abbreviated
        return "Seen \(rel.localizedString(for: acc.lastSeenAt, relativeTo: now)) · Switch to refresh"
    }

    private func shortWindowTitle(_ raw: String, fallback: String) -> String {
        let lower = raw.lowercased()
        if lower.contains("5-hour") || lower.contains("five") { return "5-Hour" }
        if lower.contains("week") { return "Weekly" }
        return raw.count > 16 ? fallback : raw
    }

    private func headlineColor(used: Double) -> Color {
        if used >= 90 { return UsageLevel.critical.color }
        if used >= 75 { return UsageLevel.warning.color }
        return .primary
    }

    private func ringStroke(for used: Double, provider: ProviderID) -> LinearGradient {
        if used >= 90 { return UsageLevel.critical.barGradient }
        if used >= 75 { return UsageLevel.warning.barGradient }
        return provider.accentGradient
    }

    private func ringGlowColor(for used: Double, provider: ProviderID) -> Color {
        if used >= 90 { return UsageLevel.critical.color }
        if used >= 75 { return UsageLevel.warning.color }
        return provider.accentColor
    }

    private func statusCaption(
        bottleneckUsed: Double,
        isFiveHourMaxed: Bool,
        isWeeklyMaxed: Bool,
        isStale: Bool,
        forecast: PaceForecast?
    ) -> String {
        if isWeeklyMaxed { return "Weekly limit reached" }
        if isFiveHourMaxed { return "5-Hour limit reached" }
        if bottleneckUsed >= 99.5 { return "Limit reached" }
        if bottleneckUsed >= 90 { return "Nearly maxed" }
        if bottleneckUsed >= 75 { return "Running low" }
        if isStale { return "Cached" }
        return forecast?.label ?? "Available"
    }

    private func statusCaptionColor(bottleneckUsed: Double, isStale: Bool, forecast: PaceForecast?) -> Color {
        if bottleneckUsed >= 90 { return UsageLevel.critical.color }
        if bottleneckUsed >= 75 || isStale { return UsageLevel.warning.color }
        if let sev = forecast?.severity {
            switch sev {
            case .chill: return UsageLevel.normal.color
            case .steady: return UsageLevel.warning.color
            case .fast, .maxed: return UsageLevel.critical.color
            }
        }
        return UsageLevel.normal.color
    }
}

// MARK: - Clean Fuel/Battery Metric Row with Time-Elapsed Pace Marker

private struct FuelMetricRow: View {
    let title: String
    let window: QuotaWindow
    let showRemaining: Bool
    var dailyBudgetNote: String? = nil
    var blockedByNote: String? = nil
    let now: Date

    var body: some View {
        let isBlocked = blockedByNote != nil
        let fill = isBlocked ? 0.0 : window.fillFraction(showRemaining: showRemaining, now: now)
        let pct = window.displayPercent(showRemaining: showRemaining, now: now)
        let level = window.statusLevel(now: now)
        let suffix = showRemaining ? "% left" : "% used"
        let paceFrac = isBlocked ? nil : window.paceMarkerFraction(showRemaining: showRemaining, now: now)

        VStack(alignment: .leading, spacing: 3.5) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isBlocked ? Color.secondary : Color.primary.opacity(0.86))
                Spacer()
                if let blockedByNote {
                    Text(blockedByNote)
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                } else {
                    Text("\(Int(pct.rounded()))\(suffix)")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(level.color)
                }
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(Color.primary.opacity(isBlocked ? 0.08 : 0.11))

                    if fill > 0.01 {
                        Capsule(style: .continuous)
                            .fill(level.barGradient)
                            .overlay(
                                Capsule(style: .continuous)
                                    .fill(
                                        LinearGradient(
                                            colors: [Color.white.opacity(0.28), Color.clear],
                                            startPoint: .top,
                                            endPoint: .bottom
                                        )
                                    )
                            )
                            .frame(width: max(5, geo.size.width * CGFloat(fill)))
                            .animation(.spring(response: 0.45, dampingFraction: 0.85), value: fill)
                    }

                    // Subtle time-elapsed pace tick showing where even burn sits in the window
                    if let paceFrac {
                        RoundedRectangle(cornerRadius: 1, style: .continuous)
                            .fill(Color.white.opacity(0.68))
                            .frame(width: 1.5, height: 8.5)
                            .offset(x: max(1, min(geo.size.width - 2.5, geo.size.width * CGFloat(paceFrac) - 0.75)))
                            .shadow(color: Color.black.opacity(0.45), radius: 1)
                    }
                }
            }
            .frame(height: 6.0)

            if let reset = window.formattedResetCountdown(now: now) {
                HStack(spacing: 4) {
                    Text("Resets \(reset)")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let dailyBudgetNote {
                        Spacer(minLength: 2)
                        Text(dailyBudgetNote)
                            .font(.system(size: 9, weight: .medium, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .fixedSize()
                    }
                }
            }
        }
    }
}

// MARK: - Micro 3-Hour Burn-Rate Sparkline

private struct MicroBurnSparkline: View {
    let samples: [UsageSample]
    let showRemaining: Bool
    let color: Color

    var body: some View {
        GeometryReader { geo in
            let pts = normalizedPoints(size: geo.size)
            if pts.count >= 2 {
                ZStack {
                    Path { path in
                        path.move(to: CGPoint(x: pts.first!.x, y: geo.size.height))
                        for pt in pts { path.addLine(to: pt) }
                        path.addLine(to: CGPoint(x: pts.last!.x, y: geo.size.height))
                        path.closeSubpath()
                    }
                    .fill(
                        LinearGradient(
                            colors: [color.opacity(0.24), color.opacity(0.02)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                    Path { path in
                        path.move(to: pts[0])
                        for pt in pts.dropFirst() { path.addLine(to: pt) }
                    }
                    .stroke(color.opacity(0.85), style: StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round))
                }
            }
        }
    }

    private func normalizedPoints(size: CGSize) -> [CGPoint] {
        let slice = Array(samples.suffix(24))
        guard slice.count >= 2 else { return [] }
        let minT = slice.first!.timestamp.timeIntervalSince1970
        let maxT = max(minT + 1, slice.last!.timestamp.timeIntervalSince1970)
        return slice.map { sample in
            let x = CGFloat((sample.timestamp.timeIntervalSince1970 - minT) / (maxT - minT)) * size.width
            let val = showRemaining ? max(0, 100 - sample.primaryUsed) : sample.primaryUsed
            let y = size.height - (CGFloat(min(max(val / 100.0, 0), 1)) * (size.height - 2) + 1)
            return CGPoint(x: x, y: y)
        }
    }
}

// MARK: - Minimal Header Icon Button

private struct HeaderIconBtn: View {
    let systemName: String
    let help: String
    var spinning: Bool = false
    var highlighted: Bool = false
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(highlighted ? Color.accentColor.opacity(0.18) : (hovered ? Color.primary.opacity(0.10) : Color.primary.opacity(0.05)))
                    .frame(width: 26, height: 26)

                if spinning {
                    ProgressView().controlSize(.small).scaleEffect(0.65)
                } else {
                    Image(systemName: systemName)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(highlighted ? Color.accentColor : .primary.opacity(0.85))
                }
            }
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help(help)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) { hovered = hovering }
        }
    }
}
