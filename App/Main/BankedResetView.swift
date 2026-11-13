import SwiftUI
import TokenDogCore

extension QuotaCenter {
    static let bankedResetKey = "bankedResets"

    var visibleBankedResets: CodexBankedResets? {
        guard isVisible("codex"), isVisible("codex", line: Self.bankedResetKey) else { return nil }
        return liveCodex?.bankedResets
    }
}

struct BankedResetView: View {
    let inventory: CodexBankedResets
    let now: Date
    let retained: Bool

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
                let times = dates.map { date in
                    Calendar.current.isDate(now, equalTo: date, toGranularity: .year)
                        ? QuotaClock.time(date) : windowDate(date)
                }.joined(separator: " · ")
                Text("即将到期：\(times)").monospacedDigit()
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
