import SwiftUI
import TokenDogCore

struct UsageCalculator: View {
    @State private var capacity = ""
    @State private var used = ""
    @State private var percent = ""
    @State private var budget = ""
    @State private var currency = "USD"
    @State private var model = "gpt-6.1-sol"
    @State private var input = "1000"
    @State private var cached = "0"
    @State private var output = "500"

    var body: some View {
        DisclosureGroup("额度与预算换算") {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("同一额度窗口")
                    TextField("上限（原单位）", text: $capacity)
                    TextField("已用（原单位）", text: $used)
                    TextField("或已用 %", text: $percent)
                }
                Text(quotaResult).foregroundStyle(.secondary).gridCellColumns(4)
                Divider()
                GridRow {
                    Text("API 预算")
                    TextField("金额", text: $budget)
                    Picker("币种", selection: $currency) {
                        Text("美元").tag("USD"); Text("人民币").tag("CNY")
                    }
                    TextField("模型", text: $model)
                }
                GridRow {
                    Text("假设每次请求")
                    TextField("未缓存输入", text: $input)
                    TextField("缓存读取", text: $cached)
                    TextField("输出 token", text: $output)
                }
                Text(budgetResult).foregroundStyle(.secondary).gridCellColumns(4)
            }.textFieldStyle(.roundedBorder).padding(.top, 8)
        }
    }

    private var quotaResult: String {
        if !capacity.isEmpty || !used.isEmpty {
            guard let cap = number(capacity), let spent = number(used),
                  cap > 0, spent >= 0, spent <= cap else { return "请输入同一单位的上限和已用量。" }
            let left = cap - spent
            return "剩余 \(left.formatted()) 原单位，占 \((left / cap * 100).formatted())%"
        }
        if let p = number(percent), p >= 0, p <= 100 {
            return "剩余 \((100 - p).formatted())%，绝对额度未知。"
        }
        return "只有百分比时只能换算剩余比例。"
    }

    private var budgetResult: String {
        guard let spend = number(budget), spend > 0,
              let prompt = Int(input), let hits = Int(cached), let answer = Int(output),
              prompt >= 0, hits >= 0, answer >= 0 else {
            return "输入预算和假设的请求构成，按当前日期适用的价目估算。"
        }
        let event = UsageEvent(id: "budget", source: .codex, sessionID: "budget", model: model,
                               timestamp: .now, input: prompt, output: answer, cacheRead: hits, cacheWrite: 0)
        guard let tokens = event.total, tokens > 0, let rate = PriceBook.estimate(event),
              rate.amount > 0, rate.currency == currency else { return "没有与模型、币种和请求构成匹配的价目。" }
        let equivalent = Decimal(tokens) * spend / rate.amount
        return "按上述请求比例，预算约对应 \(equivalent.formatted(.number.precision(.fractionLength(0)))) token。"
    }

    private func number(_ text: String) -> Decimal? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.range(of: #"^\d+(\.\d+)?$"#, options: .regularExpression) != nil else { return nil }
        return Decimal(string: value, locale: Locale(identifier: "en_US_POSIX"))
    }
}
