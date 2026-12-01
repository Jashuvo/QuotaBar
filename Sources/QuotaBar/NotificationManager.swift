import Foundation
import UserNotifications

final class NotificationManager {
    private var alertedThresholds: [String: Int] = [:]
    private var lastKnownHigh: [ProviderID: Bool] = [:]
    private var authorizationRequested = false

    func requestAuthorizationIfNeeded() {
        guard !authorizationRequested else { return }
        authorizationRequested = true
        // Guard against running outside an .app bundle
        guard Bundle.main.bundleIdentifier != nil else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func evaluate(snapshot: ProviderSnapshot, enabled: Bool) {
        guard enabled, Bundle.main.bundleIdentifier != nil else { return }
        guard snapshot.status == .ok, !snapshot.isCachedStale else { return }
        let now = Date()
        guard let used = snapshot.headlinePercent(now: now) else { return }

        let provider = snapshot.provider
        let windowKey = "\(provider.rawValue)_\(Int(snapshot.primaryWindow?.resetsAt?.timeIntervalSince1970 ?? 0))"

        // 1. Reset Ready alert: previously >= 85% and now dropped below 15%
        if lastKnownHigh[provider] == true && used < 15 {
            lastKnownHigh[provider] = false
            alertedThresholds[windowKey] = 0
            send(
                title: "\(provider.displayName) Quota Reset",
                body: "Your \(provider.displayName) window is fresh again (\(Int(used.rounded()))% used)."
            )
            return
        }

        if used >= 85 {
            lastKnownHigh[provider] = true
        }

        // 2. Threshold alerts at 80% and 95%
        let prevThreshold = alertedThresholds[windowKey] ?? 0
        if used >= 95 && prevThreshold < 95 {
            alertedThresholds[windowKey] = 95
            let reset = snapshot.primaryWindow?.formattedResetCountdown(now: now) ?? "soon"
            send(
                title: "\(provider.displayName) at \(Int(used.rounded()))%",
                body: "Almost at your limit. \(reset)."
            )
        } else if used >= 80 && prevThreshold < 80 {
            alertedThresholds[windowKey] = 80
            let reset = snapshot.primaryWindow?.formattedResetCountdown(now: now) ?? ""
            send(
                title: "\(provider.displayName) at \(Int(used.rounded()))%",
                body: reset.isEmpty ? "Approaching your usage limit." : "Approaching your limit · \(reset)."
            )
        }

        // 3. Automatic zero-CPU "Back Online" notification when a window hits 0% left
        for win in snapshot.allWindows {
            if win.effectiveUsedPercent(now: now) >= 99.0, let resetDate = win.resetsAt, resetDate > now.addingTimeInterval(60) {
                scheduleResetReadyNotification(provider: provider, windowLabel: win.label, resetsAt: resetDate)
            }
        }
    }

    private func scheduleResetReadyNotification(provider: ProviderID, windowLabel: String, resetsAt: Date) {
        let id = "quotabar.reset.\(provider.rawValue).\(Int(resetsAt.timeIntervalSince1970 / 60))"
        let content = UNMutableNotificationContent()
        content.title = "\(provider.displayName) is fresh again (100% left)"
        content.body = "\(windowLabel) has reset and is ready to use."
        content.sound = .default

        let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: resetsAt)
        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
        let req = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
    }

    private func send(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        let req = UNNotificationRequest(
            identifier: "quotabar.\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
    }
}
