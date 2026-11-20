import Foundation
import Combine
import TokenDogCore

@MainActor final class MenuStatusTotals: ObservableObject {
    struct Key: Hashable {
        let period: MenuPeriod
        let source: SourceKind?
        let interval: DateInterval

        init?(_ period: MenuPeriod, source: SourceKind?, now: Date, calendar: Calendar) {
            guard let interval = period.interval(at: now, calendar: calendar) else { return nil }
            self.period = period
            self.source = source?.tool
            self.interval = interval
        }
    }
    private struct Request: Equatable {
        let service: ObjectIdentifier?
        let keys: Set<Key>
        let revision: Int
    }
    @Published private(set) var values: [Key: LedgerTotals] = [:]
    private var request: Request?
    private var task: Task<Void, Never>?

    func reload(service: TokenDogService?, metrics: [MenuMetricChoice], revision: Int,
                now: Date = .now, calendar: Calendar = .current) {
        let keys = Set(metrics.compactMap { metric -> Key? in
            switch metric {
            case let .tokens(period, source), let .dollars(period, source):
                Key(period, source: source, now: now, calendar: calendar)
            default: nil
            }
        })
        let next = Request(service: service.map(ObjectIdentifier.init), keys: keys, revision: revision)
        guard request != next else { return }
        let sameLedger = request?.service == next.service
        request = next
        task?.cancel()
        values = sameLedger ? values.filter { keys.contains($0.key) } : [:]
        guard let service, !keys.isEmpty else { return }
        task = Task { [weak self] in
            var snapshot: [Key: LedgerTotals] = [:]
            for key in keys {
                guard !Task.isCancelled else { return }
                snapshot[key] = try? await service.totals(LedgerFilter(interval: key.interval, source: key.source, includesToolSources: true))
            }
            guard let self, !Task.isCancelled, request == next else { return }
            values = snapshot
        }
    }
}
