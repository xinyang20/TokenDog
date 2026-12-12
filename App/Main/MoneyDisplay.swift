import Combine
import Foundation
import TokenDogCore

final class MoneyDisplay: ObservableObject, @unchecked Sendable {
    static let shared = MoneyDisplay()
    let objectWillChange = ObservableObjectPublisher()
    fileprivate let lock = NSLock()
    private var mode = MoneyMode.automatic
    fileprivate var rates: [MonthlyRate] = []

    func configure(_ mode: MoneyMode, rates: [MonthlyRate]) {
        let changed = lock.withLock {
            guard self.mode != mode || self.rates != rates else { return false }
            self.mode = mode
            self.rates = rates
            return true
        }
        if changed { objectWillChange.send() }
    }
    var usesYuan: Bool { lock.withLock { mode == .cny } }
    func value(_ money: [MoneyBucket], total: Bool = false) -> DisplayMoney {
        let (mode, rates) = lock.withLock { (self.mode, self.rates) }
        return DisplayMoney(money, mode: mode, rates: rates, total: total)
    }
}

extension DisplayMoney {
    var formatted: String {
        let values = [usd.map { ShortFormat.money($0) }, cny.map { ShortFormat.money($0, currency: "CNY") }].compactMap { $0 }
        return values.isEmpty ? "—" : values.joined(separator: " / ")
    }
    var marked: String { marked(compact: false) }
    func marked(compact: Bool) -> String {
        var labels = converted && !compact ? [String(localized: "已换算")] : []
        labels += fallbackMonths.sorted().map { String(localized: "暂用 \($0) 汇率") }
        if missingRate { labels.append(String(localized: "缺月汇率")) }
        if !compact && unknownChannel { labels.append(String(localized: "渠道未知")) }
        return ([formatted] + labels).joined(separator: " · ")
    }
}

extension LedgerDetail {
    var money: DisplayMoney {
        guard let price = estimate, let date = event.timestamp else { return MoneyDisplay.shared.value([]) }
        let value = NSDecimalNumber(decimal: price.amount).doubleValue
        let bucket = MoneyBucket(month: ExchangeRates.month(date), source: event.source, channel: event.billingChannelLabel,
                                 tier: price.tier, usd: price.currency == "USD" ? value : nil, cny: price.currency == "CNY" ? value : nil)
        return MoneyDisplay.shared.value([bucket])
    }
}

extension MoneyDisplay {
    func subscriptionValue(_ money: [MoneyBucket], price: SubscriptionPrice) -> SubscriptionValue {
        SubscriptionValue(money: money, price: price, rates: lock.withLock { rates })
    }
}
