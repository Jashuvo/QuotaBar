import AppKit
import SwiftUI

private enum PopoverTab: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case trends = "Trends"
    case settings = "Settings"

    var id: String { rawValue }
}

struct PopoverView: View {
    @ObservedObject var store: UsageStore
    var onToggleHUD: (() -> Void)? = nil
    @State private var selectedTab: PopoverTab = .overview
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
                switch selectedTab {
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
        .frame(width: targetWidth, height: 464)
        .background(Color.clear)
    }

    // MARK: - Minimal Apple Control Center Top Bar

    private var topBar: some View {
        HStack(spacing: 12) {
            // Left: Clean typographic wordmark + live dot
            HStack(spacing: 7) {
                Circle()
                    .fill(store.isRefreshing ? Color.blue : Color(red: 0.20, green: 0.80, blue: 0.50))
                    .frame(width: 7, height: 7)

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

            // Center: Sleek compact segmented pill
            HStack(spacing: 2) {
                ForEach(PopoverTab.allCases) { tab in
                    let isSelected = selectedTab == tab
                    Button {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
                            selectedTab = tab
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
                                                .stroke(Color.white.opacity(0.32), lineWidth: 0.65)
                                        )
                                        .shadow(color: Color.black.opacity(0.10), radius: 3, y: 1)
                                        .matchedGeometryEffect(id: "TabPillV4", in: tabNamespace)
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
                    help: "Refresh (⌘R)",
                    spinning: store.isRefreshing
                ) {
                    store.refreshNow()
                }
                .disabled(store.isRefreshing)
            }
        }
    }

    // MARK: - Wide Landscape Bento Overview (Zero Duplication, Zero Clipping)

    private var bentoOverview: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let now = context.date
            let enabled = store.settings.orderedEnabledProviders
            let best = store.bestProviderNow

            HStack(alignment: .top, spacing: 12) {
                ForEach(enabled) { id in
                    ProviderBentoColumn(
                        provider: id,
                        snapshot: store.snapshots[id],
                        forecast: store.snapshots[id]?.primaryWindow.flatMap { store.paceForecast(for: id, window: $0) },
                        sparklineSamples: store.recentSamples(for: id, hours: 3.0),
                        isBestNow: best == id,
                        bestAlternative: (best != nil && best != id) ? best : nil,
                        otherClaudeAccounts: {
                            let activeEmail = (store.snapshots[id]?.cleanedAccountLabel ?? "")
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                                .lowercased()
                            var seen = Set<String>()
                            return store.accounts(for: id).filter { acc in
                                let norm = acc.normalizedEmail
                                guard !norm.isEmpty, norm != activeEmail else { return false }
                                return seen.insert(norm).inserted
                            }
                        }(),
                        showRemaining: store.settings.showRemainingInsteadOfUsed,
                        privacyMode: store.settings.privacyMode,
                        isRefreshing: store.isRefreshing,
                        now: now,
                        onRefresh: { store.refreshNow() }
                    )
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 12)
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
                        Text("Use ← → to reorder")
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

                // Display & Behavior Liquid Glass Bento Cards (flush-right aligned switches)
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
                            Text("Menu bar window")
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
                        alignedSettingToggle("Privacy mode (mask emails)", isOn: $store.settings.privacyMode)
                        alignedSettingToggle("Launch at Login", isOn: Binding(
                            get: { store.launchAtLogin },
                            set: { store.setLaunchAtLogin($0) }
                        ))
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(settingsCardBackground)
                }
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

    // MARK: - Clean Unified Bottom Bar (No Heavy Buttons)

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
                    Text("⌘⇧U Toggle · ⌘R Refresh · ⌘P HUD")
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

    private func flashCopied(_ text: String) {
        withAnimation(.easeOut(duration: 0.15)) { copiedFeedback = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            withAnimation(.easeOut(duration: 0.2)) { copiedFeedback = nil }
        }
    }
}

// MARK: - Single Unified Provider Bento Column

private struct ProviderBentoColumn: View {
    let provider: ProviderID
    let snapshot: ProviderSnapshot?
    let forecast: PaceForecast?
    let sparklineSamples: [UsageSample]
    let isBestNow: Bool
    let bestAlternative: ProviderID?
    let otherClaudeAccounts: [ClaudeAccountRecord]
    let showRemaining: Bool
    let privacyMode: Bool
    let isRefreshing: Bool
    let now: Date
    let onRefresh: () -> Void

    @State private var isHovered = false
    @State private var showTrace = false
    @State private var showAccounts = false
    @State private var copiedCLI = false

    var body: some View {
        VStack(alignment: .leading, spacing: showAccounts ? 7 : 10) {
            // Identity Row
            HStack(spacing: 7) {
                BrandVectorIcon(provider: provider, size: 15, color: provider.accentColor)
                    .frame(width: 24, height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(provider.accentColor.opacity(0.14))
                    )

                VStack(alignment: .leading, spacing: 0.5) {
                    HStack(spacing: 4) {
                        Text(provider.displayName)
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                        if isBestNow {
                            Image(systemName: "star.fill")
                                .font(.system(size: 8.5))
                                .foregroundStyle(Color(red: 0.20, green: 0.80, blue: 0.50))
                                .help("Most headroom available right now")
                        }
                    }

                    Text(subtitleText)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 0)
            }

            if let snap = snapshot, snap.status == .ok {
                // Iconic Concentric Double-Ring Gauge (Outer = 5h, Inner = Weekly)
                let primaryWin = snap.primaryWindow
                let weeklyWin = snap.secondaryWindow
                let bottleneckUsed = snap.bottleneckPercent(now: now) ?? 0
                let headlineVal = showRemaining ? max(0, 100 - bottleneckUsed) : bottleneckUsed
                let unitLabel = showRemaining ? "left" : "used"

                VStack(spacing: 6) {
                    ZStack {
                        Circle()
                            .stroke(Color.primary.opacity(0.09), lineWidth: 5.2)
                            .frame(width: 68, height: 68)

                        if let primaryWin {
                            let fill = primaryWin.fillFraction(showRemaining: showRemaining, now: now)
                            Circle()
                                .trim(from: 0, to: CGFloat(fill))
                                .stroke(
                                    ringStroke(for: primaryWin.effectiveUsedPercent(now: now), provider: provider),
                                    style: StrokeStyle(lineWidth: 5.2, lineCap: .round)
                                )
                                .rotationEffect(.degrees(-90))
                                .frame(width: 68, height: 68)
                                .animation(.spring(response: 0.5, dampingFraction: 0.85), value: fill)
                        }

                        Circle()
                            .stroke(Color.primary.opacity(0.08), lineWidth: 4.0)
                            .frame(width: 52, height: 52)

                        if let weeklyWin {
                            let fill = weeklyWin.fillFraction(showRemaining: showRemaining, now: now)
                            Circle()
                                .trim(from: 0, to: CGFloat(fill))
                                .stroke(
                                    ringStroke(for: weeklyWin.effectiveUsedPercent(now: now), provider: provider).opacity(0.88),
                                    style: StrokeStyle(lineWidth: 4.0, lineCap: .round)
                                )
                                .rotationEffect(.degrees(-90))
                                .frame(width: 52, height: 52)
                                .animation(.spring(response: 0.5, dampingFraction: 0.85), value: fill)
                        }

                        BrandVectorIcon(provider: provider, size: 17, color: provider.accentColor)
                    }

                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text("\(Int(headlineVal.rounded()))%")
                            .font(.system(size: 22, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .foregroundStyle(headlineColor(used: bottleneckUsed))
                        Text(unitLabel)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }

                    Text(statusCaption(bottleneckUsed: bottleneckUsed, isStale: snap.isCachedStale, forecast: forecast))
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(statusCaptionColor(bottleneckUsed: bottleneckUsed, isStale: snap.isCachedStale, forecast: forecast))
                        .lineLimit(1)

                    if sparklineSamples.count >= 2 {
                        MicroBurnSparkline(
                            samples: sparklineSamples,
                            showRemaining: showRemaining,
                            color: provider.accentColor
                        )
                        .frame(height: 18)
                        .padding(.horizontal, 10)
                        .padding(.top, 2)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 2)

                Divider().opacity(0.18)

                // Clean Typographic 5h & Weekly Fuel Bars (Zero nested boxes!)
                VStack(spacing: 9) {
                    if let primaryWin {
                        FuelMetricRow(
                            title: shortWindowTitle(primaryWin.label, fallback: "5-Hour"),
                            window: primaryWin,
                            showRemaining: showRemaining,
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

                Spacer(minLength: 4)

                // Subtle bottom footer inside column (includes 1-click Switch when maxed)
                HStack(spacing: 6) {
                    if !otherClaudeAccounts.isEmpty {
                        Button {
                            withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                                showAccounts.toggle()
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Text(showAccounts ? "Hide accounts" : "+\(otherClaudeAccounts.count) other acct")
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
                            openMacApp(for: alt)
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
                        openMacApp(for: provider)
                    } label: {
                        HStack(spacing: 3) {
                            Text("Open")
                                .font(.system(size: 10, weight: .semibold))
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 8.5, weight: .bold))
                        }
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                }

                if showAccounts, !otherClaudeAccounts.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(otherClaudeAccounts.prefix(3)) { acc in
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
                            openMacApp(for: provider)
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
                RadialGradient(
                    colors: [provider.accentColor.opacity(isHovered ? 0.11 : 0.06), Color.clear],
                    center: .topLeading,
                    startRadius: 2,
                    endRadius: 130
                )
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(isHovered ? 0.36 : 0.22),
                            Color.white.opacity(0.05)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.75
                )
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

    private func statusCaption(bottleneckUsed: Double, isStale: Bool, forecast: PaceForecast?) -> String {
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

    private func openMacApp(for provider: ProviderID) {
        let appNames: [String]
        switch provider {
        case .claude: appNames = ["Claude"]
        case .antigravity: appNames = ["Antigravity", "Antigravity IDE"]
        case .codex: appNames = ["Codex", "ChatGPT"]
        }
        Task {
            for name in appNames {
                let res = await ShellRunner.run(executablePath: "/usr/bin/open", arguments: ["-a", name], timeout: 4.0)
                if res.exitCode == 0 { return }
            }
            if let url = provider.usageWebURL {
                _ = await MainActor.run { NSWorkspace.shared.open(url) }
            }
        }
    }
}

// MARK: - Clean Fuel/Battery Metric Row

private struct FuelMetricRow: View {
    let title: String
    let window: QuotaWindow
    let showRemaining: Bool
    var dailyBudgetNote: String? = nil
    let now: Date

    var body: some View {
        let fill = window.fillFraction(showRemaining: showRemaining, now: now)
        let pct = window.displayPercent(showRemaining: showRemaining, now: now)
        let level = window.statusLevel(now: now)
        let suffix = showRemaining ? "% left" : "% used"

        VStack(alignment: .leading, spacing: 3.5) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.86))
                Spacer()
                Text("\(Int(pct.rounded()))\(suffix)")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(level.color)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(Color.primary.opacity(0.10))

                    if fill > 0.01 {
                        Capsule(style: .continuous)
                            .fill(level.barGradient)
                            .frame(width: max(5, geo.size.width * CGFloat(fill)))
                            .animation(.spring(response: 0.45, dampingFraction: 0.85), value: fill)
                    }
                }
            }
            .frame(height: 5.5)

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

// MARK: - Minimal Header Icon Button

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
