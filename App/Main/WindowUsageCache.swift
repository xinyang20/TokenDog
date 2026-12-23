import Combine
import Foundation
import TokenDogCore

@MainActor final class WindowUsageCache: ObservableObject {
    struct Key: Hashable {
        let plan: SubscriptionPlan
        let pool: SubscriptionPool
        let interval: DateInterval
    }
    private weak var center: QuotaCenter?
    init(center: QuotaCenter? = nil) { self.center = center }

    private weak var owner: TokenDogService?
    private var generation = -1
    private var refresh = -1
    private var values: [Key: SubscriptionWindowUsage] = [:]

    func load(_ keys: [Key], service: TokenDogService, revision: Int, reload: Int) async throws -> [DateInterval: SubscriptionWindowUsage] {
        if owner !== service || generation != revision || refresh != reload {
            owner = service
            generation = revision
            refresh = reload
            values.removeAll()
        }
        let missing = keys.filter { values[$0] == nil }
        if let first = missing.first {
            if first.plan == .chatGPT { await center?.waitForCreditHistory() }
            let rows = try await service.subscriptionUsage(plan: first.plan, pool: first.pool, intervals: missing.map(\.interval),
                                                           creditExclusions: center?.creditHistory.exclusions ?? [])
            try Task.checkCancellation()
            guard owner === service, generation == revision, refresh == reload else { throw CancellationError() }
            for (key, row) in zip(missing, rows) { values[key] = row }
        }
        return keys.reduce(into: [:]) { $0[$1.interval] = values[$1] }
    }
}
