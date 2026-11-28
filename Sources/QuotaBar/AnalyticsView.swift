import AppKit
import SwiftUI

private enum TrendMetric: String, CaseIterable, Identifiable {
    case fiveHour = "5H"
    case weekly = "7D"

    var id: String { rawValue }
}

struct UsageSparklineView: View {
    let samples: [UsageSample]
    let tint: Color
    var height: CGFloat = 46

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height

            if samples.count < 2 {
                HStack(spacing: 5) {
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                    Text("Collecting trend samples…")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let minT = samples.first!.timestamp.timeIntervalSince1970
                let maxT = max(minT + 60, samples.last!.timestamp.timeIntervalSince1970)
                let points: [CGPoint] = samples.map { s in
                    let xFrac = (s.timestamp.timeIntervalSince1970 - minT) / (maxT - minT)
                    let yFrac = min(max(s.primaryUsed / 100.0, 0), 1)
                    return CGPoint(x: CGFloat(xFrac) * w, y: h - CGFloat(yFrac) * (h - 6) - 3)
                }

                ZStack {
                    Path { p in
                        let y50 = h * 0.5
                        p.move(to: CGPoint(x: 0, y: y50))
                        p.addLine(to: CGPoint(x: w, y: y50))
                    }
                    .stroke(Color.primary.opacity(0.08), style: StrokeStyle(lineWidth: 0.6, dash: [3, 3]))

                    Path { p in
                        guard let first = points.first, let last = points.last else { return }
                        p.move(to: CGPoint(x: first.x, y: h))
                        p.addLine(to: first)
                        for i in 1..<points.count {
                            let prev = points[i - 1]
                            let cur = points[i]
                            let midX = (prev.x + cur.x) / 2
                            p.addCurve(to: cur, control1: CGPoint(x: midX, y: prev.y), control2: CGPoint(x: midX, y: cur.y))
                        }
                        p.addLine(to: CGPoint(x: last.x, y: h))
                        p.closeSubpath()
                    }
                    .fill(
                        LinearGradient(
                            colors: [tint.opacity(0.28), tint.opacity(0.02)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                    Path { p in
                        guard let first = points.first else { return }
                        p.move(to: first)
                        for i in 1..<points.count {
                            let prev = points[i - 1]
                            let cur = points[i]
                            let midX = (prev.x + cur.x) / 2
                            p.addCurve(to: cur, control1: CGPoint(x: midX, y: prev.y), control2: CGPoint(x: midX, y: cur.y))
                        }
                    }
                    .stroke(tint, style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))

                    if let last = points.last {
                        Circle()
                            .fill(tint)
                            .frame(width: 5.5, height: 5.5)
                            .overlay(Circle().stroke(Color.white.opacity(0.8), lineWidth: 1))
                            .position(last)
                    }
                }
            }
        }
        .frame(height: height)
    }
}

struct AnalyticsTabView: View {
    @ObservedObject var store: UsageStore
    @State private var rangeHours: Double = 24
    @State private var metric: TrendMetric = .weekly
    @State private var exportedMessage: String?

    var body: some View {
        let enabled = ProviderID.allCases.filter { store.settings.enabledProviders.contains($0) }

        VStack(spacing: 10) {
            // Interactive Multi-Provider Chart Card (auto-zooms X-axis to recorded window)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Usage Trends (\(metric == .weekly ? "Weekly" : "5-Hour"))")
                            .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        Text("Hover chart to scrub · Stored locally")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    // 5H / 7D metric pill
                    HStack(spacing: 2) {
                        ForEach(TrendMetric.allCases) { m in
                            pillButton(m.rawValue, active: metric == m) {
                                withAnimation(.easeInOut(duration: 0.16)) { metric = m }
                            }
                        }
                    }
                    .padding(2)
                    .background(Capsule().fill(Color.primary.opacity(0.07)))

                    // 24H / 7D timeframe pill
                    HStack(spacing: 2) {
                        pillButton("24H", active: rangeHours == 24) {
                            withAnimation(.easeInOut(duration: 0.16)) { rangeHours = 24 }
                        }
                        pillButton("7D", active: rangeHours == 168) {
                            withAnimation(.easeInOut(duration: 0.16)) { rangeHours = 168 }
                        }
                    }
                    .padding(2)
                    .background(Capsule().fill(Color.primary.opacity(0.07)))
                }

                CombinedTrendChart(store: store, hours: rangeHours, metric: metric)
                    .frame(height: 118)

                HStack(spacing: 10) {
                    ForEach(enabled) { id in
                        HStack(spacing: 4.5) {
                            Circle()
                                .fill(id.accentColor)
                                .frame(width: 6, height: 6)
                            Text(id.displayName)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                    }

                    Spacer()

                    Button {
                        exportCSV()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: exportedMessage != nil ? "checkmark" : "square.and.arrow.up")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text(exportedMessage ?? "Export CSV")
                                .font(.system(size: 9.5, weight: .semibold))
                        }
                        .foregroundStyle(exportedMessage != nil ? UsageLevel.normal.color : .secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.primary.opacity(0.07)))
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                }
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(.regularMaterial)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .stroke(Color.white.opacity(0.22), lineWidth: 0.75)
            )

            // 3-Column Horizontal Provider Stat Cards — Zero Scrolling!
            HStack(spacing: 10) {
                ForEach(enabled) { id in
                    CompactProviderStatTile(
                        provider: id,
                        snapshot: store.snapshots[id],
                        samples: store.recentSamples(for: id, hours: rangeHours)
                    )
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 12)
    }

    private func pillButton(_ label: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                .foregroundStyle(active ? .primary : .secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(active ? Color.primary.opacity(0.14) : Color.clear))
        }
        .buttonStyle(.plain)
        .focusable(false)
    }

    private func exportCSV() {
        var rows = ["timestamp,provider,primary_used_percent,secondary_used_percent"]
        let iso = ISO8601DateFormatter()
        for id in ProviderID.allCases {
            for sample in store.recentSamples(for: id, hours: 168) {
                let sec = sample.secondaryUsed.map { String(format: "%.1f", $0) } ?? ""
                rows.append("\(iso.string(from: sample.timestamp)),\(id.rawValue),\(String(format: "%.1f", sample.primaryUsed)),\(sec)")
            }
        }

        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        let filename = "QuotaBar-Usage-\(df.string(from: Date())).csv"
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let target = downloads.appendingPathComponent(filename)

        do {
            try rows.joined(separator: "\n").write(to: target, atomically: true, encoding: .utf8)
            withAnimation(.easeOut(duration: 0.15)) { exportedMessage = "Saved to Downloads" }
        } catch {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(rows.joined(separator: "\n"), forType: .string)
            withAnimation(.easeOut(duration: 0.15)) { exportedMessage = "Copied CSV" }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
            withAnimation(.easeOut(duration: 0.2)) { exportedMessage = nil }
        }
    }
}

private struct CombinedTrendChart: View {
    @ObservedObject var store: UsageStore
    let hours: Double
    let metric: TrendMetric
    @State private var hoverX: CGFloat?

    private func valueFor(_ sample: UsageSample) -> Double {
        metric == .weekly ? (sample.secondaryUsed ?? sample.primaryUsed) : sample.primaryUsed
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let leftPad: CGFloat = 28
            let plotW = max(10, w - leftPad - 6)
            let enabled = ProviderID.allCases.filter { store.settings.enabledProviders.contains($0) }

            let allSamples = enabled.flatMap { store.recentSamples(for: $0, hours: hours) }
            let hasAny = enabled.contains { store.recentSamples(for: $0, hours: hours).count >= 2 }

            // Auto-zoom X-axis to actual recorded time span so early history fills the chart cleanly
            let maxT = allSamples.map { $0.timestamp.timeIntervalSince1970 }.max() ?? Date().timeIntervalSince1970
            let rawMinT = allSamples.map { $0.timestamp.timeIntervalSince1970 }.min() ?? (maxT - 600)
            let span = max(180, maxT - rawMinT)
            let start = maxT - span

            ZStack(alignment: .topLeading) {
                ForEach([0.0, 0.25, 0.50, 0.75, 1.0], id: \.self) { level in
                    let y = h - CGFloat(level) * (h - 20) - 10
                    Path { p in
                        p.move(to: CGPoint(x: leftPad, y: y))
                        p.addLine(to: CGPoint(x: w, y: y))
                    }
                    .stroke(Color.primary.opacity(level == 0 ? 0.14 : 0.07), lineWidth: 0.6)

                    if level > 0 {
                        Text("\(Int(level * 100))%")
                            .font(.system(size: 8, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .position(x: 13, y: y)
                    }
                }

                if !hasAny {
                    VStack(spacing: 4) {
                        Image(systemName: "chart.xyaxis.line")
                            .font(.system(size: 16))
                            .foregroundStyle(.tertiary)
                        Text("History builds automatically as QuotaBar refreshes")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ForEach(enabled) { id in
                        let pts = store.recentSamples(for: id, hours: hours).map { s -> CGPoint in
                            let xFrac = max(0, min(1, (s.timestamp.timeIntervalSince1970 - start) / span))
                            let yFrac = max(0, min(1, valueFor(s) / 100.0))
                            return CGPoint(x: leftPad + CGFloat(xFrac) * plotW, y: h - CGFloat(yFrac) * (h - 20) - 10)
                        }
                        if pts.count >= 2 {
                            Path { p in
                                p.move(to: CGPoint(x: pts[0].x, y: h - 10))
                                p.addLine(to: pts[0])
                                for i in 1..<pts.count {
                                    let prev = pts[i - 1]
                                    let cur = pts[i]
                                    let midX = (prev.x + cur.x) / 2
                                    p.addCurve(to: cur, control1: CGPoint(x: midX, y: prev.y), control2: CGPoint(x: midX, y: cur.y))
                                }
                                p.addLine(to: CGPoint(x: pts.last!.x, y: h - 10))
                                p.closeSubpath()
                            }
                            .fill(
                                LinearGradient(
                                    colors: [id.accentColor.opacity(0.16), id.accentColor.opacity(0.01)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )

                            Path { p in
                                p.move(to: pts[0])
                                for i in 1..<pts.count {
                                    let prev = pts[i - 1]
                                    let cur = pts[i]
                                    let midX = (prev.x + cur.x) / 2
                                    p.addCurve(to: cur, control1: CGPoint(x: midX, y: prev.y), control2: CGPoint(x: midX, y: cur.y))
                                }
                            }
                            .stroke(id.accentColor, style: StrokeStyle(lineWidth: 2.0, lineCap: .round, lineJoin: .round))

                            if let last = pts.last {
                                Circle()
                                    .fill(id.accentColor)
                                    .frame(width: 5.5, height: 5.5)
                                    .overlay(Circle().stroke(Color.white.opacity(0.9), lineWidth: 1))
                                    .position(last)
                            }
                        }
                    }

                    if let hx = hoverX, hx >= leftPad, hx <= w {
                        let frac = Double((hx - leftPad) / plotW)
                        let hoverDate = Date(timeIntervalSince1970: start + frac * span)

                        Path { p in
                            p.move(to: CGPoint(x: hx, y: 8))
                            p.addLine(to: CGPoint(x: hx, y: h - 10))
                        }
                        .stroke(Color.primary.opacity(0.32), style: StrokeStyle(lineWidth: 0.9, dash: [2, 2]))

                        scrubTooltip(date: hoverDate, enabled: enabled)
                            .position(x: min(max(hx, 84), w - 84), y: 18)
                    }
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let loc): hoverX = loc.x
                case .ended: hoverX = nil
                }
            }
        }
    }

    private func scrubTooltip(date: Date, enabled: [ProviderID]) -> some View {
        let df = DateFormatter()
        df.timeStyle = .short
        df.dateStyle = hours > 24 ? .short : .none

        return HStack(spacing: 7) {
            Text(df.string(from: date))
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)

            ForEach(enabled) { id in
                let samples = store.recentSamples(for: id, hours: hours)
                if let nearest = samples.min(by: { abs($0.timestamp.timeIntervalSince(date)) < abs($1.timestamp.timeIntervalSince(date)) }) {
                    HStack(spacing: 2.5) {
                        Circle().fill(id.accentColor).frame(width: 5, height: 5)
                        Text("\(Int(valueFor(nearest).rounded()))%")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            Capsule(style: .continuous)
                .fill(.ultraThickMaterial)
                .overlay(Capsule().stroke(Color.white.opacity(0.28), lineWidth: 0.6))
        )
        .shadow(color: Color.black.opacity(0.18), radius: 5, y: 2)
    }
}

private struct CompactProviderStatTile: View {
    let provider: ProviderID
    let snapshot: ProviderSnapshot?
    let samples: [UsageSample]

    var body: some View {
        let now = Date()
        let bottleneck = snapshot?.bottleneckPercent(now: now)
        let usable = bottleneck.map { max(0, 100 - $0) }
        let peak5h = samples.map(\.primaryUsed).max() ?? snapshot?.primaryWindow?.effectiveUsedPercent(now: now)
        let weekly = snapshot?.secondaryWindow?.effectiveUsedPercent(now: now)

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                BrandVectorIcon(provider: provider, size: 12, color: provider.accentColor)
                    .frame(width: 20, height: 20)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(provider.accentColor.opacity(0.14)))

                Text(provider.displayName)
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .lineLimit(1)

                Spacer(minLength: 0)

                Text(statusLabel(bottleneck: bottleneck))
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(statusColor(bottleneck: bottleneck))
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(statusColor(bottleneck: bottleneck).opacity(0.14)))
            }

            HStack(spacing: 0) {
                miniStat("Usable", usable.map { "\(Int($0.rounded()))%" } ?? "–", accent: statusColor(bottleneck: bottleneck))
                Divider().frame(height: 22).opacity(0.25)
                miniStat("7d Used", weekly.map { "\(Int($0.rounded()))%" } ?? "–", accent: .primary)
                Divider().frame(height: 22).opacity(0.25)
                miniStat("Peak 5h", peak5h.map { "\(Int($0.rounded()))%" } ?? "–", accent: provider.accentColor)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(.regularMaterial)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(Color.white.opacity(0.20), lineWidth: 0.7)
        )
    }

    private func miniStat(_ title: String, _ value: String, accent: Color) -> some View {
        VStack(spacing: 1.5) {
            Text(value)
                .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                .foregroundStyle(accent)
            Text(title)
                .font(.system(size: 8.5))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func statusLabel(bottleneck: Double?) -> String {
        guard let b = bottleneck else { return "Offline" }
        if b >= 99.5 { return "Maxed" }
        if b >= 90 { return "Low" }
        if b >= 75 { return "Busy" }
        return "Ready"
    }

    private func statusColor(bottleneck: Double?) -> Color {
        guard let b = bottleneck else { return .secondary }
        if b >= 90 { return UsageLevel.critical.color }
        if b >= 75 { return UsageLevel.warning.color }
        return UsageLevel.normal.color
    }
}
