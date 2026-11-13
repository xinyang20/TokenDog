import SwiftUI
import TokenDogCore

struct UsageCalculator: View {
    @State private var tab = 0
    @State private var capacity = ""
    @State private var used = ""
    @State private var percent: String
    @State private var budget = ""
    @State private var currency = "USD"
    @State private var model = "gpt-6.1-sol"
    @State private var input = "1000"
    @State private var cached = "0"
    @State private var output = "500"

    init(percent: Double? = nil) {
        _percent = State(initialValue: percent.map { String($0) } ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("用量换算").font(Theme.heading)
            Picker("换算目标", selection: $tab) {
                Text("订阅额度").tag(0)
                Text("API 预算").tag(1)
            }.pickerStyle(.segmented).labelsHidden()
            if tab == 0 {
                field(String(localized: "已用比例"), String(localized: "百分比"), $percent)
                Divider()
                field(String(localized: "额度上限"), String(localized: "可选，与已用量同单位"), $capacity)
                field(String(localized: "已用额度"), String(localized: "可选，与上限同单位"), $used)
                Text(quotaResult)
            } else {
                HStack {
                    TextField("预算金额", text: $budget)
                    Picker("币种", selection: $currency) {
                        Text("美元").tag("USD")
                        Text("人民币").tag("CNY")
                    }.labelsHidden().frame(width: 90)
                }
                field(String(localized: "模型"), String(localized: "输入模型名"), $model)
                field(String(localized: "未缓存输入"), String(localized: "每次请求的 token 数"), $input)
                field(String(localized: "缓存读取"), String(localized: "每次请求的 token 数"), $cached)
                field(String(localized: "输出"), String(localized: "每次请求的 token 数"), $output)
                Text(budgetResult)
            }
        }.font(Theme.label).textFieldStyle(.roundedBorder)
        .padding(16).frame(width: 325, alignment: .leading)
    }

    private func field(_ label: String, _ prompt: String, _ value: Binding<String>) -> some View {
        HStack {
            Text(label).frame(width: 75, alignment: .leading)
            TextField(prompt, text: value).accessibilityLabel(label)
        }
    }

    private var quotaResult: String {
        if !capacity.isEmpty || !used.isEmpty {
            guard let cap = number(capacity), let spent = number(used),
                  cap > 0, spent >= 0, spent <= cap else { return String(localized: "请同时填写同单位的上限和已用额度，已用额度不能超过上限。") }
            let left = cap - spent
            return String(localized: "剩余 \(left.formatted(.number.locale(AppLanguage.locale)))，占额度上限的 \((left / cap * 100).formatted(.number.locale(AppLanguage.locale)))%。")
        }
        if let p = number(percent), p >= 0, p <= 100 {
            return String(localized: "剩余 \((100 - p).formatted(.number.locale(AppLanguage.locale)))%。填写额度上限与已用量可查看绝对值。")
        }
        return String(localized: "输入 0–100 的已用百分比，或填写同一窗口的上限与已用额度。")
    }

    private var budgetResult: String {
        guard let spend = number(budget), spend > 0,
              let prompt = Int(input), let hits = Int(cached), let answer = Int(output),
              prompt >= 0, hits >= 0, answer >= 0 else {
            return String(localized: "按所选币种、模型和每次请求的 token 构成换算。")
        }
        let event = UsageEvent(id: "budget", source: .codex, sessionID: "budget", model: model,
                               timestamp: .now, input: prompt, output: answer, cacheRead: hits, cacheWrite: 0)
        guard let tokens = event.total, tokens > 0, let rate = PriceBook.estimate(event),
              rate.amount > 0, rate.currency == currency else { return String(localized: "请核对模型和币种，并填写至少一种 token。当前组合没有可用单价。") }
        let equivalent = Decimal(tokens) * spend / rate.amount
        return String(localized: "按此请求比例，预算约对应 \(equivalent.formatted(.number.locale(AppLanguage.locale).precision(.fractionLength(0)))) token。")
    }

    private func number(_ text: String) -> Decimal? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.range(of: #"^\d+(\.\d+)?$"#, options: .regularExpression) != nil else { return nil }
        return Decimal(string: value, locale: Locale(identifier: "en_US_POSIX"))
    }
}
