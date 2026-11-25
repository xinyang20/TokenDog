import SwiftUI
import TokenDogCore

extension QuotaCenter {
    static let bankedResetKey = "bankedResets"

    var visibleBankedResets: CodexBankedResets? {
        guard isVisible("codex"), isVisible("codex", line: Self.bankedResetKey) else { return nil }
        return liveCodex?.bankedResets
    }
}

extension CodexBankedResets {
    static let warningInterval: TimeInterval = 7 * 24 * 60 * 60
}

struct BankedResetView: View {
    let inventory: CodexBankedResets
    let now: Date
    let retained: Bool

    static func expirationTimes(_ dates: [Date], now: Date) -> AttributedString {
        var text = AttributedString()
        for date in dates {
            if !text.characters.isEmpty { text += AttributedString(" · ") }
            var stamp = AttributedString(Calendar.current.isDate(now, equalTo: date, toGranularity: .year)
                ? QuotaClock.time(date) : windowDate(date))
            let remaining = date.timeIntervalSince(now)
            if remaining > 0 && remaining < CodexBankedResets.warningInterval {
                stamp.foregroundColor = Theme.danger
            }
            text += stamp
        }
        return text
    }

    var body: some View {
        let count = inventory.remaining(at: now)
        let dates = inventory.nextExpirations(at: now)
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: "Codex Banked Reset")
                Spacer(minLength: 4)
                Text("剩余 \(count) 次").fontWeight(.semibold).monospacedDigit()
            }.font(Theme.label).foregroundStyle(Theme.ink)
            if !dates.isEmpty {
                Text("即将到期：\(Text(Self.expirationTimes(dates, now: now)))").monospacedDigit()
            } else if count > 0 {
                if inventory.allRemainingAreNonExpiring(at: now) { Text("无到期日") }
                else { Text("未提供到期时间") }
            }
            if retained { Text("保留的旧值").foregroundStyle(Theme.warning) }
        }
        .font(Theme.small).foregroundStyle(Theme.muted)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}
