import Foundation

enum GoogleQuota {
    static func snapshot(_ windows: [SubscriptionWindowSample], time: Date, plan: String? = nil) -> QuotaSnapshot {
        let metrics = windows.compactMap { window in
            window.percentUsed.map { QuotaMetric(window.label, $0, "%", window.resetsAt) }
        }
        return QuotaSnapshot(observedAt: time, metrics: metrics, plan: plan, windowSamples: windows)
    }
}
