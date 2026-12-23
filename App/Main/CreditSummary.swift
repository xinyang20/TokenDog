import Charts
import SwiftUI
import TokenDogCore

enum CreditText {
    static func amount(_ amount: Decimal, exact: Bool = false) -> String {
        amount.formatted(.number.locale(AppLanguage.locale).precision(.fractionLength(2...(exact ? 18 : 6))))
    }
}

struct CreditSummary: View {
    @ObservedObject var center: QuotaCenter
    let now: Date
    let stale: Bool
    @State private var details = false

    var body: some View {
        let history = center.creditHistory
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let week = calendar.date(byAdding: .day, value: -6, to: today) ?? today
        let month = calendar.dateInterval(of: .month, for: now)?.start ?? today
        VStack(alignment: .leading, spacing: 6) {
            if center.creditHistoryFailed {
                Text("积分历史读写失败").foregroundStyle(Theme.warning)
            } else if history.points.last?.at.timeIntervalSince1970 == center.liveCodex?.snapshot.observedAt.timeIntervalSince1970 {
                HStack(spacing: 12) {
                    stat("今日消耗", history.spent(since: today, through: now))
                    stat("近 7 天消耗", history.spent(since: week, through: now))
                    stat("本月消耗", history.spent(since: month, through: now))
                }
                HStack {
                    if !stale, let end = history.exhaustion {
                        if end <= now {
                            Text(history.points.last?.balance == 0 ? "已耗尽" : "等待刷新")
                        } else {
                            Text("预计耗尽")
                            Text(end.formatted(.dateTime.year().month().day().hour().minute().locale(AppLanguage.locale)))
                        }
                    } else {
                        Text("暂无耗尽预测")
                    }
                    Spacer()
                    Button("积分历史") { details = true }.buttonStyle(.plain).foregroundStyle(Theme.accent)
                }
                .sheet(isPresented: $details) { CreditDetails(history: history) }
            } else {
                Text("暂无积分历史")
            }
        }
        .font(Theme.small).foregroundStyle(Theme.muted)
    }

    private func stat(_ title: LocalizedStringKey, _ amount: Decimal?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(amount.map { CreditText.amount($0) } ?? "—").monospacedDigit().foregroundStyle(Theme.ink)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct CreditDetails: View {
    let history: CodexCreditHistory
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Codex Credits").font(Theme.heading)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            Text("按读取时间累计余额降幅，增加额单列。预测采用近 7 天内至少 1 小时的平均消耗速度。推定使用积分的用量已从回本和窗口统计中排除。")
                .font(Theme.small).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            Chart(history.points.suffix(300), id: \.at) { point in
                if history.points.count == 1 {
                    PointMark(x: .value("Time", point.at), y: .value("Credits", NSDecimalNumber(decimal: point.balance).doubleValue))
                } else {
                    LineMark(x: .value("Time", point.at), y: .value("Credits", NSDecimalNumber(decimal: point.balance).doubleValue))
                        .interpolationMethod(.stepEnd)
                }
            }.chartYScale(domain: .automatic(includesZero: false)).foregroundStyle(Theme.accent).frame(height: 145)
            HStack {
                Text("读取时间")
                Spacer()
                Text("积分余额").frame(width: 172, alignment: .trailing)
                Text("变化").frame(width: 150, alignment: .trailing)
            }.font(Theme.label)
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(history.points.reversed(), id: \.at) { point in
                        HStack {
                            Text(MenuQuotaDetail.timestamp(point.at))
                            Spacer()
                            Text(CreditText.amount(point.balance, exact: true)).frame(width: 172, alignment: .trailing)
                            Text(point.change.map { ($0 > 0 ? "+" : "") + CreditText.amount($0, exact: true) } ?? "—")
                                .foregroundStyle((point.change ?? 0) > 0 ? Theme.good : Theme.muted)
                                .frame(width: 150, alignment: .trailing)
                        }
                    }
                }.font(Theme.label).monospacedDigit().textSelection(.enabled)
            }
        }.padding(22).frame(width: 620, height: 520)
    }
}
