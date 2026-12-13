import SwiftUI
import TokenDogCore

/// The token lanes of several models or tools, largest first, with the share of each as a bar.
struct UsageBreakdown: View {
    struct Entry: Identifiable {
        let id: String
        let name: String
        /// A tool shows its mark. A model shows its chart color.
        var source: SourceKind?
        var tokens: Int?
        /// Some records lack a total, so the sum is a lower bound.
        var floorTokens = false
        var input: Int?
        var output: Int?
        var cacheRead: Int?
        var cacheWrite: Int?
        var reasoning: Int?
        var requests: Int?
        var extra: String?
        var value = "—"
        var valueHelp = ""

        var cacheHitRatio: Double? {
            guard let input, let cacheRead, input + cacheRead + (cacheWrite ?? 0) > 0 else { return nil }
            return Double(cacheRead) / Double(input + cacheRead + (cacheWrite ?? 0))
        }
    }

    let title: String
    let entries: [Entry]
    var valueTitle = String(localized: "API 等价值")
    var extraTitle: String?
    var showsRequests = false

    private var total: Int { entries.reduce(0) { $0 + max(0, $1.tokens ?? 0) } }
    private var showsReasoning: Bool { entries.contains { ($0.reasoning ?? 0) > 0 } }
    private var countsRequests: Bool { showsRequests && entries.contains { $0.requests != nil } }

    var body: some View {
        // A table with exact counts when the page is wide enough, then one with abbreviated counts
        // that show the exact count on hover, then two lines for each entry.
        ViewThatFits(in: .horizontal) {
            grid(exact: true)
            grid(exact: false)
            stacked
        }
    }

    private func share(_ entry: Entry) -> Double? {
        total > 0 ? entry.tokens.map { Double(max(0, $0)) / Double(total) } : nil
    }
    private func percent(_ entry: Entry) -> String {
        share(entry)?.formatted(.percent.locale(AppLanguage.locale).precision(.fractionLength(0...1))) ?? "—"
    }
    private func tint(_ entry: Entry) -> Color { entry.source.map { Theme.toolColor($0) } ?? Theme.modelColor(entry.name) }
    private func tokens(_ entry: Entry, exact: Bool) -> String {
        (entry.floorTokens && entry.tokens != nil ? "≥ " : "") + (exact ? RequestFormat.count(entry.tokens) : ShortFormat.tokens(entry.tokens))
    }

    @ViewBuilder private func mark(_ entry: Entry) -> some View {
        if let source = entry.source { SourceBrandMark(source: source, size: 16) }
        else { Circle().fill(tint(entry)).frame(width: 7, height: 7).accessibilityHidden(true) }
    }

    private func grid(exact: Bool) -> some View {
        func count(_ value: Int?) -> some View {
            Text(exact ? RequestFormat.count(value) : ShortFormat.tokens(value)).foregroundStyle(value == nil ? Theme.muted : Theme.ink)
                .fixedSize().help(exact ? "" : RequestFormat.count(value))
        }
        func heading(_ text: String) -> some View { Text(text).fixedSize() }
        return Grid(alignment: .trailing, horizontalSpacing: exact ? 16 : 12, verticalSpacing: 7) {
            GridRow {
                heading(title).gridColumnAlignment(.leading)
                // The bars take the width that the names and the counts leave.
                Text("占比").fixedSize().frame(maxWidth: .infinity, alignment: .trailing)
                heading("Token")
                heading(String(localized: "输入"))
                heading(String(localized: "输出"))
                heading(String(localized: "缓存读"))
                heading(String(localized: "缓存写"))
                heading(String(localized: "缓存命中率"))
                if showsReasoning { heading(String(localized: "推理")) }
                if countsRequests { heading(String(localized: "请求")) }
                if let extraTitle { heading(extraTitle) }
                heading(valueTitle)
            }.font(Theme.small).foregroundStyle(Theme.muted)
            ForEach(entries) { entry in
                Rectangle().fill(Theme.border.opacity(0.55)).frame(height: 0.7).gridCellUnsizedAxes(.horizontal)
                GridRow {
                    HStack(spacing: 7) {
                        mark(entry)
                        Text(entry.name).fontWeight(.medium).foregroundStyle(Theme.ink).fixedSize()
                    }
                    HStack(spacing: 6) {
                        SignalBar(ratio: share(entry) ?? 0, color: tint(entry), height: 5).frame(minWidth: 36, maxWidth: .infinity)
                        Text(percent(entry)).foregroundStyle(Theme.muted).fixedSize().frame(minWidth: 40, alignment: .trailing)
                    }
                    Text(tokens(entry, exact: exact)).fontWeight(.semibold).foregroundStyle(Theme.ink).fixedSize()
                        .help(exact ? "" : RequestFormat.count(entry.tokens))
                    count(entry.input)
                    count(entry.output)
                    count(entry.cacheRead)
                    count(entry.cacheWrite)
                    Text(RequestFormat.ratio(entry.cacheHitRatio)).foregroundStyle(entry.cacheHitRatio == nil ? Theme.muted : Theme.ink).fixedSize()
                    if showsReasoning { count(entry.reasoning) }
                    if countsRequests { count(entry.requests) }
                    if extraTitle != nil { Text(entry.extra ?? "—").foregroundStyle(entry.extra == nil ? Theme.muted : Theme.ink).fixedSize() }
                    Text(entry.value).foregroundStyle(entry.value == "—" ? Theme.muted : Theme.ink).fixedSize().help(entry.valueHelp)
                }.font(Theme.label.monospacedDigit())
            }
        }
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title).font(Theme.small).foregroundStyle(Theme.muted)
            ForEach(entries) { entry in
                let lanes = [(String(localized: "输入"), entry.input), (String(localized: "输出"), entry.output),
                             (String(localized: "缓存读"), entry.cacheRead), (String(localized: "缓存写"), entry.cacheWrite)]
                    .map { $0.0 + " " + RequestFormat.count($0.1) }
                    + [String(localized: "缓存命中率") + " " + RequestFormat.ratio(entry.cacheHitRatio)]
                    + (showsReasoning ? [String(localized: "推理") + " " + RequestFormat.count(entry.reasoning)] : [])
                    + (countsRequests ? [String(localized: "请求") + " " + RequestFormat.count(entry.requests)] : [])
                    + (extraTitle.map { [$0 + " " + (entry.extra ?? "—")] } ?? [])
                Rectangle().fill(Theme.border.opacity(0.55)).frame(height: 0.7)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        mark(entry)
                        Text(entry.name).fontWeight(.medium).foregroundStyle(Theme.ink).lineLimit(1).truncationMode(.middle).help(entry.name)
                        Spacer(minLength: 8)
                        Text(tokens(entry, exact: true) + " token").fontWeight(.semibold).foregroundStyle(Theme.ink).fixedSize()
                        Text(entry.value).foregroundStyle(entry.value == "—" ? Theme.muted : Theme.ink).fixedSize().help(entry.valueHelp)
                    }.font(Theme.label.monospacedDigit())
                    HStack(spacing: 6) {
                        SignalBar(ratio: share(entry) ?? 0, color: tint(entry), height: 5)
                        Text(percent(entry)).font(Theme.small.monospacedDigit()).foregroundStyle(Theme.muted).fixedSize().frame(minWidth: 40, alignment: .trailing)
                    }
                    Text(lanes.joined(separator: " · ")).font(Theme.small.monospacedDigit()).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
