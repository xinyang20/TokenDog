import Combine
import Foundation
import TokenDogCore

final class MoneyDisplay: ObservableObject, @unchecked Sendable {
    static let shared = MoneyDisplay()
    let objectWillChange = ObservableObjectPublisher()
    private let lock = NSLock()
    private var mode = MoneyMode.automatic
    private var rates: [MonthlyRate] = []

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
        var labels = converted && !compact ? ["已换算"] : []
        let fallback = Set(notes.filter { $0.hasPrefix("暂用 ") }.map { String($0.prefix(10)) + " 汇率" })
        labels.append(contentsOf: fallback.sorted())
        if notes.contains("缺少月汇率，请开启汇率读取") { labels.append("缺月汇率") }
        if !compact && notes.contains("渠道未知") { labels.append("渠道未知") }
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
