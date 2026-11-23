import SwiftUI
import TokenDogCore

struct QuotaCardFrames: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

struct QuotaCardDrag {
    let source: String
    let order: [String]
    let frames: [String: CGRect]
    var translation: CGSize
    var target: String?

    mutating func update(location: CGPoint, translation: CGSize) {
        self.translation = translation
        let bounds = frames.values.reduce(CGRect.null) { $0.union($1) }
        guard bounds.contains(location) else { target = nil; return }
        func distance(_ key: String) -> CGFloat {
            guard let frame = frames[key] else { return .infinity }
            if frame.contains(location) { return 0 }
            return hypot(frame.midX - location.x, frame.midY - location.y)
        }
        target = order.min { distance($0) < distance($1) }
    }

    func offset(for key: String) -> CGSize {
        if key == source { return translation }
        guard let target, let from = order.firstIndex(of: source), let to = order.firstIndex(of: target),
              let index = order.firstIndex(of: key), let frame = frames[key] else { return .zero }
        let slot: Int
        if from < index && index <= to { slot = index - 1 }
        else if to <= index && index < from { slot = index + 1 }
        else { return .zero }
        guard let destination = frames[order[slot]] else { return .zero }
        return CGSize(width: destination.minX - frame.minX, height: destination.minY - frame.minY)
    }
}

enum QuotaClock {
    static func shouldRefreshOnOpen(provider: String, lastAttempt: Date?, now: Date = .now) -> Bool {
        guard let lastAttempt else { return true }
        let interval: TimeInterval = ["devin", "cursor", "claude", "geminiWeb", "antigravity", "googleCredits"].contains(provider) ? 300 : 60
        return now.timeIntervalSince(lastAttempt) > interval
    }

    @discardableResult
    static func dispatchOnOpen(_ providers: [String], now: Date, lastActivity: (String) -> Date?,
                               request: (String) -> Void) -> Int {
        let due = providers.filter { shouldRefreshOnOpen(provider: $0, lastAttempt: lastActivity($0), now: now) }
        due.forEach(request)
        return due.count
    }

    static func nextRefresh(after lastAttempt: Date?, minutes: Int, now: Date = .now) -> Date? {
        guard [5, 15, 30].contains(minutes) else { return nil }
        return max(now, (lastAttempt ?? now).addingTimeInterval(Double(minutes * 60)))
    }

    static func remaining(until reset: Date, now: Date) -> String {
        let seconds = reset.timeIntervalSince(now)
        guard seconds > 0 else { return String(localized: "已重置") }
        let minutes = Int(seconds / 60)
        let hours = minutes / 60
        if minutes == 0 { return String(localized: "不足1分钟") }
        if hours == 0 { return String(localized: "\(minutes)分钟") }
        if hours < 24 {
            return minutes % 60 == 0 ? String(localized: "\(hours)小时") : String(localized: "\(hours)小时\(minutes % 60)分钟")
        }
        return hours % 24 == 0 ? String(localized: "\(hours / 24)天") : String(localized: "\(hours / 24)天\(hours % 24)小时")
    }

    static func time(_ date: Date) -> String {
        date.formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
            .locale(AppLanguage.locale))
    }

    static func resetDescription(_ reset: Date, now: Date, calendar: Calendar = .current) -> String {
        let clock = Date.FormatStyle(locale: AppLanguage.locale, calendar: calendar, timeZone: calendar.timeZone)
            .hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
        let localTime = reset.formatted(clock)
        let stamp: String
        if calendar.component(.year, from: now) != calendar.component(.year, from: reset) {
            stamp = reset.formatted(clock.year().month(.wide).day())
        } else if calendar.isDate(reset, inSameDayAs: now) {
            stamp = String(localized: "今天 \(localTime)")
        } else if let tomorrow = calendar.dateInterval(of: .day, for: now)?.end,
                  calendar.isDate(reset, inSameDayAs: tomorrow) {
            stamp = String(localized: "明天 \(localTime)")
        } else {
            stamp = reset.formatted(clock.month(.wide).day())
        }
        guard reset > now else { return String(localized: "\(stamp) 已重置，等待新数据") }
        return String(localized: "\(remaining(until: reset, now: now))后重置 · \(stamp)")
    }

    static func resetCountdown(_ reset: Date, now: Date, calendar: Calendar = .current) -> String {
        guard reset > now else { return resetDescription(reset, now: now, calendar: calendar) }
        return String(localized: "\(remaining(until: reset, now: now))后重置")
    }
}

struct AdaptiveCardGrid: Layout {
    var minimumWidth: CGFloat = 255
    var columnSpacing = Theme.spacing
    var rowSpacing = Theme.spacing
    var uniformHeight = false

    private func dimensions(_ available: CGFloat, _ subviews: Subviews) -> (columns: Int, width: CGFloat, heights: [CGFloat]) {
        let capacity = (available + columnSpacing) / (minimumWidth + columnSpacing)
        let columns = Int(max(1, min(CGFloat(subviews.count), capacity)))
        let width = max(0, (available - CGFloat(columns - 1) * columnSpacing) / CGFloat(columns))
        let proposal = ProposedViewSize(width: width, height: nil)
        var heights = Array(repeating: CGFloat.zero, count: (subviews.count + columns - 1) / columns)
        for (index, item) in subviews.enumerated() {
            let row = index / columns
            heights[row] = max(heights[row], item.sizeThatFits(proposal).height)
        }
        if uniformHeight, let tallest = heights.max() {
            heights = Array(repeating: tallest, count: heights.count)
        }
        return (columns, width, heights)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? minimumWidth
        let heights = dimensions(width, subviews).heights
        return CGSize(width: width, height: heights.reduce(0, +) + CGFloat(max(0, heights.count - 1)) * rowSpacing)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (columns, width, heights) = dimensions(bounds.width, subviews)
        var y = bounds.minY
        for (index, item) in subviews.enumerated() {
            let row = index / columns, column = index % columns
            if column == 0 && row > 0 { y += heights[row - 1] + rowSpacing }
            let x = bounds.minX + CGFloat(column) * (width + columnSpacing)
            item.place(at: CGPoint(x: x, y: y), anchor: .topLeading,
                       proposal: ProposedViewSize(width: width, height: heights[row]))
        }
    }
}

struct QuotaVisibilitySheet: View {
    @ObservedObject var center: QuotaCenter
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spacing) {
            PageHeading(title: String(localized: "显示方案与窗口"), subtitle: String(localized: "选择额度页、菜单栏与灵动岛中可见的项目。历史观测仍可在窗口账本查看。"))
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.spacing) {
                    ForEach(center.cardOrder, id: \.self) { key in
                        VStack(alignment: .leading, spacing: 8) {
                            Toggle(QuotaProvider(rawValue: key)?.label ?? key.capitalized, isOn: binding(key))
                                .font(Theme.heading)
                            ForEach(center.lines(for: key)) { line in
                                Toggle(line.label, isOn: binding(key, line.id))
                                    .disabled(!center.isVisible(key)).padding(.leading, 20)
                            }
                            if key == "codex", center.liveCodex?.bankedResets != nil {
                                Toggle(isOn: binding(key, QuotaCenter.bankedResetKey)) { Text(verbatim: "Banked Reset") }
                                    .disabled(!center.isVisible(key)).padding(.leading, 20)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            HStack { Spacer(); Button("完成") { dismiss() }.keyboardShortcut(.defaultAction) }
        }.padding(22).frame(width: 440, height: 510)
    }

    private func binding(_ provider: String, _ line: String? = nil) -> Binding<Bool> {
        Binding(get: { center.isVisible(provider, line: line) },
                set: { center.setVisible($0, provider: provider, line: line) })
    }
}
