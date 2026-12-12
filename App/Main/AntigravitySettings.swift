import AppKit
import SwiftUI
import TokenDogCore
import UniformTypeIdentifiers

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

struct AntigravitySettings: View {
    @ObservedObject var center: QuotaCenter
    @Environment(\.dismiss) private var dismiss
    @State private var observed = Date.now
    @State private var json = ""
    @State private var message: String?
    @State private var manualCredits = ""
    @AppStorage(AgyBilling.key, store: DemoMode.defaults) private var agyBilling = Data()

    var body: some View {
        SheetScaffold(title: String(localized: "Antigravity · 数据来源")) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let tier = center.displayedSnapshot("antigravity")?.plan { Text("Antigravity · " + tier) }
                    Toggle("自动读取 agy /usage", isOn: Binding(get: { center.desktopEnabled.contains("antigravity") },
                                                             set: { center.setDesktopEnabled("antigravity", $0) }))
                    Toggle("自动读取 agy /credits", isOn: Binding(get: { center.desktopEnabled.contains("googleCredits") },
                                                               set: { center.setDesktopEnabled("googleCredits", $0) }))
                    Toggle("将后续 agy 额度记录保存为连续的额度历史", isOn: Binding(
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
                    if let message { Text(message).font(Theme.small) }
                }.textFieldStyle(.roundedBorder)
            }.frame(maxHeight: 510)
        } actions: {
            Spacer()
            Button("关闭") { dismiss() }
        }
        .frame(width: 530)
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
