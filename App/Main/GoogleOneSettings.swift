import AppKit
import SwiftUI
import TokenDogCore
import UniformTypeIdentifiers

struct GoogleMembership: Codable, Equatable {
    var tier = ""
    var sharing = ""
    var price: Decimal?
    var currency = ""
    var renewal: Date?
    var observedAt = Date.now
}

enum AgyBilling {
    static let key = "usage.confirmedAgyProPeriods"
    static func periods(_ data: Data) throws -> [DateInterval] {
        data.isEmpty ? [] : try JSONDecoder().decode([DateInterval].self, from: data)
    }

    static func updated(_ data: Data, active: Bool, at time: Date) throws -> Data {
        var ranges = try periods(data)
        if let last = ranges.last, last.end == .distantFuture {
            guard !active else { return data }
            ranges.removeLast()
            if last.start < time { ranges.append(DateInterval(start: last.start, end: time)) }
        } else if active {
            ranges.append(DateInterval(start: time, end: .distantFuture))
        }
        return try JSONEncoder().encode(ranges)
    }
}

struct GoogleOneSettings: View {
    @ObservedObject var center: QuotaCenter
    @Environment(\.dismiss) private var dismiss
    @State private var draft: GoogleMembership
    @State private var price: String
    @State private var observed = Date.now
    @State private var json = ""
    @State private var message: String?
    @State private var manualWindow = false
    @State private var manualCredits = ""
    @AppStorage(AgyBilling.key, store: DemoMode.defaults) private var agyBilling = Data()

    init(center: QuotaCenter) {
        self.center = center
        let value = center.googleMembership ?? GoogleMembership()
        _draft = State(initialValue: value)
        _price = State(initialValue: value.price.map { NSDecimalNumber(decimal: $0).stringValue } ?? "")
    }

    var body: some View {
        SheetScaffold(title: "Google One · Google AI") {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Link("Google One", destination: URL(string: "https://one.google.com/")!)
                    if let tier = center.displayedSnapshot("geminiWeb")?.plan { Text("Gemini Apps · " + tier) }
                    if let tier = center.displayedSnapshot("antigravity")?.plan { Text("Antigravity · " + tier) }
                    TextField("套餐", text: $draft.tier)
                    Picker("订阅范围", selection: $draft.sharing) {
                        Text("未知").tag("")
                        Text("个人").tag("individual")
                        Text("家庭").tag("family")
                    }
                    HStack {
                        TextField("价格", text: $price)
                        TextField("货币代码", text: $draft.currency)
                    }
                    Toggle("已知续订日期", isOn: Binding(get: { draft.renewal != nil }, set: { draft.renewal = $0 ? .now : nil }))
                    if draft.renewal != nil {
                        DatePicker("续订日期", selection: Binding(get: { draft.renewal ?? .now }, set: { draft.renewal = $0 }), displayedComponents: .date)
                    }
                    DatePicker("观测时间", selection: $draft.observedAt, in: ...Date.now)
                    Button("保存套餐") { saveMembership() }
                    Toggle("将后续 agy 额度记录归入此订阅档案", isOn: Binding(
                        get: { center.agyHistoryScope != nil }, set: center.linkAgyProfile))
                    Toggle("将后续 Antigravity 本地用量归入 Google AI Pro", isOn: Binding(
                        get: { (try? AgyBilling.periods(agyBilling).last?.end) == .distantFuture },
                        set: { active in perform { agyBilling = try AgyBilling.updated(agyBilling, active: active, at: .now) } }))
                    Divider()
                    Text("Antigravity · JSON").font(.headline)
                    TextField("粘贴官方报告", text: $json, axis: .vertical).lineLimit(1...4)
                    DatePicker("报告观测时间", selection: $observed, in: ...Date.now)
                    HStack {
                        Button("导入 JSON…") { selectReports() }
                        Button("导入文本") { perform { try applyReports([Data(json.utf8)]); json = "" } }.disabled(json.isEmpty)
                    }
                    HStack {
                        TextField("Google AI credits", text: $manualCredits)
                        Button("保存余额") {
                            perform {
                                guard let n = Double(manualCredits), n >= 0, n.isFinite else { throw QuotaFailure.invalidFormat }
                                try center.importAgy(("googleCredits", .init(observedAt: observed, metrics: [.init("Google AI credits", n, "credits")])), manual: true)
                                manualCredits = ""
                            }
                        }.disabled(manualCredits.isEmpty)
                    }
                    HStack {
                        Button("选择状态栏导出…") { selectProjection() }
                        if let file = center.agyProjection {
                            Text(file.lastPathComponent)
                            Button("移除") { perform { try center.setAgyProjection(nil) } }
                        }
                    }
                    Divider()
                    HStack {
                        Link("Gemini Apps · Usage", destination: URL(string: "https://gemini.google.com/usage")!)
                        Button("录入官方窗口") { manualWindow = true }
                    }
                    if let message { Text(message).font(Theme.small) }
                }.textFieldStyle(.roundedBorder)
            }.frame(maxHeight: 510)
        } actions: {
            if center.googleMembership != nil {
                Button("移除套餐", role: .destructive) {
                    perform { try center.saveGoogleMembership(nil); draft = GoogleMembership(); price = "" }
                }
            }
            Spacer()
            Button("关闭") { dismiss() }
        }
        .frame(width: 530)
        .sheet(isPresented: $manualWindow) { OfficialWindowEntry(center: center, plan: .googleAI) }
    }

    private func saveMembership() {
        perform {
            let n = Decimal(string: price, locale: Locale(identifier: "en_US_POSIX"))
            let currency = draft.currency.trimmingCharacters(in: .whitespaces).uppercased()
            guard !draft.tier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  price.isEmpty || (price.range(of: #"^[0-9]+(\.[0-9]+)?$"#, options: .regularExpression) != nil && n != nil &&
                    currency.range(of: #"^[A-Z]{3}$"#, options: .regularExpression) != nil) else { throw QuotaFailure.invalidFormat }
            draft.price = price.isEmpty ? nil : n
            draft.currency = currency
            try center.saveGoogleMembership(draft)
        }
    }

    private func perform(_ action: () throws -> Void) {
        do { try action(); message = String(localized: "已保存") }
        catch { message = String(localized: "请核对输入的格式和观测时间。") }
    }

    private func applyReports(_ values: [Data]) throws {
        let reports = try values.map { try AgyReport.decode($0, at: observed) }
        for report in reports { try center.importAgy(report) }
    }

    private func selectReports() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { perform { try applyReports(panel.urls.map(AgyReport.readFile)) } }
    }

    private func selectProjection() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        if panel.runModal() == .OK, let file = panel.url { perform { try center.setAgyProjection(file) } }
    }
}
