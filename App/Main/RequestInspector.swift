import SwiftUI
import TokenDogCore

enum RequestFormat {
    static func outcome(_ result: RequestOutcome?) -> String {
        switch result {
        case .completed: String(localized: "已完成")
        case .failed: String(localized: "失败")
        case .cancelled: String(localized: "已取消")
        case nil: String(localized: "结果未报告")
        }
    }
    static func ratio(_ value: Double?) -> String {
        value?.formatted(.percent.locale(AppLanguage.locale).precision(.fractionLength(0...2))) ?? "—"
    }
    static func speed(_ value: Double?) -> String {
        value.map { $0.formatted(.number.locale(AppLanguage.locale).precision(.fractionLength(0...1))) + " tok/s" } ?? "—"
    }
    static func count(_ value: Int?) -> String { value?.formatted(.number.locale(AppLanguage.locale)) ?? "—" }
    static func occupancy(_ event: UsageEvent) -> Double? {
        guard let used = event.contextTokens, let capacity = event.contextWindow, capacity > 0 else { return nil }
        return Double(used) / Double(capacity)
    }
    @MainActor static func occupancyTone(_ ratio: Double?) -> Color? {
        guard let ratio else { return nil }
        return ratio >= 0.95 ? Theme.danger : ratio >= 0.8 ? Theme.warning : nil
    }
    @MainActor static func outcomeTone(_ result: RequestOutcome?) -> Color {
        switch result {
        case .failed: Theme.danger
        case .cancelled: Theme.warning
        case .completed, nil: Theme.muted
        }
    }
    static func stamp(_ date: Date?) -> String? {
        date?.formatted(Date.FormatStyle(date: .numeric, time: .shortened, locale: AppLanguage.locale))
    }
}

/// The measurements, prices and source identifiers of one request, shown beside the request table.
struct RequestInspector: View {
    let detail: LedgerDetail
    var openSession: (() -> Void)?
    let close: () -> Void
    private var event: UsageEvent { detail.event }

    /// The card follows the width of the page between fixed bounds. It has no handle to resize it.
    static let minimumWidth: CGFloat = 300, maximumWidth: CGFloat = 420
    static func width(in total: CGFloat) -> CGFloat { min(max(total * 0.32, minimumWidth), maximumWidth) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.horizontal, 16).padding(.vertical, 14)
            Rectangle().fill(Theme.border).frame(height: 0.7)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    usage
                    context
                    timing
                    price
                    origin
                }.frame(maxWidth: .infinity, alignment: .leading).padding(16).textSelection(.enabled)
            }
        }
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 11))
        .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(Theme.border, lineWidth: 0.7).allowsHitTesting(false) }
    }

    private var header: some View {
        let channel = event.billingChannelLabel
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(ShortFormat.model(event.model)).font(Theme.heading).foregroundStyle(Theme.ink)
                        .lineLimit(2).truncationMode(.middle).textSelection(.enabled).help(ShortFormat.model(event.model))
                    Text([event.source.label, RequestFormat.stamp(event.timestamp), channel == event.source.label ? nil : channel]
                        .compactMap { $0 }.joined(separator: " · ")).font(Theme.small).foregroundStyle(Theme.muted)
                }
                Spacer(minLength: 0)
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.muted)
                        .frame(width: 22, height: 22).background(Theme.layer, in: Circle()).contentShape(Circle())
                }
                .buttonStyle(.plain).keyboardShortcut(.cancelAction)
                .help(String(localized: "关闭")).accessibilityLabel(String(localized: "关闭"))
            }
            if let openSession {
                Button(action: openSession) {
                    HStack(spacing: 4) {
                        Text("查看会话")
                        Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold))
                    }
                }.buttonStyle(DashboardButton())
            }
        }
    }

    private var parts: [(label: String, value: Int?, color: Color)] {
        [(String(localized: "未缓存输入"), event.input, Theme.colors[0]), (String(localized: "缓存读取"), event.cacheRead, Theme.colors[1]),
         (String(localized: "缓存写入"), event.cacheWrite, Theme.colors[4]), (String(localized: "输出"), event.output, Theme.colors[3])]
    }

    private var usage: some View {
        let sum = parts.reduce(0.0) { $0 + Double(max(0, $1.value ?? 0)) }
        return InspectorGroup(title: event.isDroidAggregate ? String(localized: "会话用量观测") : String(localized: "请求计量"),
                              trailing: RequestFormat.count(event.total) + " token") {
            if sum > 0 {
                GeometryReader { area in
                    HStack(spacing: 0) {
                        ForEach(parts.indices, id: \.self) { index in
                            parts[index].color.frame(width: area.size.width * Double(max(0, parts[index].value ?? 0)) / sum)
                        }
                    }
                }.frame(height: 6).background(Theme.layer).clipShape(Capsule()).accessibilityHidden(true).padding(.bottom, 2)
            }
            ForEach(parts.indices, id: \.self) { index in
                let part = parts[index]
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Circle().fill(part.color).frame(width: 7, height: 7).accessibilityHidden(true)
                    Text(part.label).foregroundStyle(Theme.muted)
                    Spacer(minLength: 8)
                    Text(RequestFormat.count(part.value)).monospacedDigit()
                    Text(part.value.flatMap { sum > 0 ? RequestFormat.ratio(Double(max(0, $0)) / sum) : nil } ?? "—")
                        .monospacedDigit().foregroundStyle(Theme.muted).frame(minWidth: 48, alignment: .trailing)
                }.font(Theme.label)
            }
            field(String(localized: "输入长度（含缓存）"), RequestFormat.count(event.promptTokens))
            field(String(localized: "缓存命中率"), RequestFormat.ratio(event.cacheHitRatio))
            field(String(localized: "推理长度"), RequestFormat.count(event.reasoning))
            if event.isDroidAggregate {
                field(String(localized: "Factory 点数"), event.factoryCredits.map { $0.formatted(.number.locale(AppLanguage.locale).precision(.significantDigits(1...15))) + " FSC" } ?? String(localized: "未报告"))
                field(String(localized: "用量归属区间"), RequestFormat.stamp(event.observationStart).map { $0 + " — " + (RequestFormat.stamp(event.observationEnd) ?? String(localized: "未知")) } ?? String(localized: "时间未分配"))
            }
        }
    }

    private var context: some View {
        let ratio = RequestFormat.occupancy(event)
        return InspectorGroup(title: String(localized: "上下文")) {
            field(event.source == .devinCLI ? String(localized: "输入侧上下文 / 窗口容量") : String(localized: "上下文 / 窗口容量"),
                  RequestFormat.count(event.contextTokens) + " / " + RequestFormat.count(event.contextWindow))
            field(String(localized: "窗口占用"), RequestFormat.ratio(ratio), tone: RequestFormat.occupancyTone(ratio))
            if let ratio { SignalBar(ratio: ratio, color: RequestFormat.occupancyTone(ratio) ?? Theme.good, height: 4) }
            if let used = event.contextTokens, let capacity = event.contextWindow {
                field(String(localized: "窗口剩余"), RequestFormat.count(max(0, capacity - used)))
            }
        }
    }

    private var timing: some View {
        InspectorGroup(title: String(localized: "耗时与速度")) {
            field(String(localized: "请求结果"), RequestFormat.outcome(event.outcome), tone: event.outcome == nil ? Theme.muted : RequestFormat.outcomeTone(event.outcome))
            field(String(localized: "请求首 token"), ShortFormat.latency(event.firstTokenMS))
            field(String(localized: "请求耗时"), ShortFormat.latency(event.durationMS))
            field(event.reportedSpeed == nil ? String(localized: "输出 / 请求耗时") : String(localized: "来源报告速度"), RequestFormat.speed(event.outputRate))
            field(String(localized: "输出 / 扣除首 token 等待后的耗时"), RequestFormat.speed(event.generationRate))
            if event.turnFirstTokenMS != nil || event.turnDurationMS != nil {
                Divider()
                field(String(localized: "整回合首 token"), ShortFormat.latency(event.turnFirstTokenMS.map(Double.init)))
                field(String(localized: "整回合耗时"), ShortFormat.latency(event.turnDurationMS.map(Double.init)))
                field(String(localized: "回合已记录输出"), RequestFormat.count(event.turnOutputTokens))
                field(String(localized: "回合平均速度（含等待）"), RequestFormat.speed(event.turnOutputRate))
            }
        }
    }

    @ViewBuilder private var price: some View {
        if let terms = detail.estimate {
            let day = terms.effectiveFrom.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: AppLanguage.locale))
            InspectorGroup(title: String(localized: "API 等价值"), trailing: detail.money.marked) {
                Text(([CoreLanguage.display(terms.tier)] + detail.money.notes).joined(separator: " · "))
                    .font(Theme.small).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                Text(String(localized: "每百万 token · \(terms.currency)")).font(Theme.small).foregroundStyle(Theme.muted).padding(.top, 2)
                field(String(localized: "输入"), terms.inputPerMillion.formatted(.number.locale(AppLanguage.locale)))
                field(String(localized: "输出"), terms.outputPerMillion.formatted(.number.locale(AppLanguage.locale)))
                field(String(localized: "缓存读取"), terms.cacheReadPerMillion?.formatted(.number.locale(AppLanguage.locale)) ?? String(localized: "未提供"))
                field(String(localized: "缓存写入"), terms.cacheWritePerMillion?.formatted(.number.locale(AppLanguage.locale)) ?? String(localized: "未提供"))
                HStack(spacing: 6) {
                    Text(detail.priceStatus == .carried ? String(localized: "沿用最早价目") : String(localized: "按事件时间定价")).foregroundStyle(Theme.muted)
                    Spacer(minLength: 8)
                    if terms.sourceURL.scheme == "https" { Link("价目来源 · \(day)", destination: terms.sourceURL) }
                    else { Text("手动价目 · \(day)").foregroundStyle(Theme.muted) }
                }.font(Theme.small).padding(.top, 2)
            }
        } else {
            InspectorGroup(title: String(localized: "API 等价值"), trailing: String(localized: "未估值")) {
                Text(detail.unpricedReason ?? String(localized: "没有适用的模型价目或完整计量字段。")).font(Theme.label).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var origin: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 8) {
                identifier(String(localized: "记录 ID"), event.id)
                identifier(String(localized: "会话 ID"), event.sessionID)
                identifier(String(localized: "原始项目"), event.project ?? String(localized: "未归属"))
                identifier(String(localized: "原始 provider"), event.provider ?? String(localized: "未记录"))
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
        } label: {
            Text("记录来源").font(Theme.label.weight(.semibold)).foregroundStyle(Theme.ink)
        }.tint(Theme.muted)
    }

    private func field(_ label: String, _ value: String, tone: Color? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Text(value).monospacedDigit().foregroundStyle(tone ?? (value == "—" ? Theme.muted : Theme.ink))
                .multilineTextAlignment(.trailing).layoutPriority(1)
        }.font(Theme.label)
    }

    private func identifier(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(Theme.small).foregroundStyle(Theme.muted)
            Text(value).font(Theme.mono).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct InspectorGroup<Content: View>: View {
    let title: String
    var trailing = ""
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title).font(Theme.label.weight(.semibold)).foregroundStyle(Theme.ink)
                Spacer(minLength: 0)
                if !trailing.isEmpty { Text(trailing).font(Theme.label.weight(.semibold).monospacedDigit()).foregroundStyle(Theme.ink).multilineTextAlignment(.trailing) }
            }
            content()
        }
    }
}
