import SwiftUI

struct CalendarField: View {
    let title: String
    @Binding var selection: Date
    var includesTime = true
    var latest: Date?
    var showsLabel = true
    @State private var expanded = false

    init(_ title: String, selection: Binding<Date>, includesTime: Bool = true, latest: Date? = nil, showsLabel: Bool = true) {
        self.title = title
        self._selection = selection
        self.includesTime = includesTime
        self.latest = latest
        self.showsLabel = showsLabel
    }

    var body: some View {
        CalendarFieldButton(title: title, date: selection, includesTime: includesTime,
                            showsLabel: showsLabel, active: expanded) { expanded.toggle() }
            .popover(isPresented: $expanded) {
                CalendarEditor(initial: selection, includesTime: includesTime, latest: latest) {
                    selection = $0
                    expanded = false
                }
            }
    }
}

struct CalendarFieldButton: View {
    let title: String
    let date: Date
    var includesTime = false
    var showsLabel = true
    var active = false
    let action: () -> Void

    private var value: String {
        date.formatted(includesTime
            ? .dateTime.year().month(.twoDigits).day(.twoDigits).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
            : .dateTime.year().month(.twoDigits).day(.twoDigits))
    }

    var body: some View {
        HStack(spacing: 8) {
            if showsLabel { Text(title).font(Theme.label).foregroundStyle(Theme.ink) }
            Button(action: action) {
                HStack(spacing: 6) {
                    Image(systemName: "calendar").foregroundStyle(Theme.accent)
                    Text(value).font(Theme.label.monospacedDigit())
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                }.padding(.horizontal, 9).padding(.vertical, 6)
                    .foregroundStyle(Theme.ink)
                    .background(active ? Theme.selection : Theme.layer, in: RoundedRectangle(cornerRadius: 7))
            }.buttonStyle(.plain).accessibilityLabel(title).accessibilityValue(value)
                .accessibilityIdentifier("calendar.field." + title)
        }
    }
}

struct CalendarEditor: View {
    enum Page { case days, months, years }

    static var civilCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        calendar.locale = AppLanguage.locale
        return calendar
    }

    let includesTime: Bool
    let latest: Date?
    let commit: (Date) -> Void
    @State private var month: Date
    @State private var day: Date
    @State private var hour: String
    @State private var minute: String
    @State private var page = Page.days
    private let calendar = CalendarEditor.civilCalendar
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 3), count: 7)

    init(initial: Date, includesTime: Bool = false, latest: Date? = nil, commit: @escaping (Date) -> Void) {
        let calendar = Self.civilCalendar
        let initial = min(initial, latest ?? initial)
        self.includesTime = includesTime
        self.latest = latest
        self.commit = commit
        _day = State(initialValue: calendar.startOfDay(for: initial))
        _month = State(initialValue: calendar.dateInterval(of: .month, for: initial)?.start ?? initial)
        _hour = State(initialValue: String(format: "%02d", calendar.component(.hour, from: initial)))
        _minute = State(initialValue: String(format: "%02d", calendar.component(.minute, from: initial)))
    }

    static func grid(for month: Date, calendar: Calendar) -> [Date] {
        guard let first = calendar.dateInterval(of: .month, for: month)?.start,
              let monday = calendar.date(byAdding: .day, value: -((calendar.component(.weekday, from: first) + 5) % 7), to: first)
        else { return [] }
        return (0..<42).compactMap { calendar.date(byAdding: .day, value: $0, to: monday) }
    }

    static func value(day: Date, hour: String, minute: String, latest: Date?, calendar: Calendar) -> Date? {
        guard let h = Int(hour), (0..<24).contains(h), let m = Int(minute), (0..<60).contains(m),
              let result = calendar.date(bySettingHour: h, minute: m, second: 0, of: day, matchingPolicy: .strict),
              calendar.isDate(result, inSameDayAs: day), latest.map({ result <= $0 }) ?? true else { return nil }
        return result
    }

    private var year: Int { calendar.component(.year, from: month) }
    private var monthNumber: Int { calendar.component(.month, from: month) }
    private var firstYear: Int { year - (year - 1) % 12 }
    private var value: Date? { Self.value(day: day, hour: hour, minute: minute, latest: latest, calendar: calendar) }
    private func allowed(_ date: Date) -> Bool { latest.map { calendar.startOfDay(for: date) <= calendar.startOfDay(for: $0) } ?? true }
    private func date(_ year: Int, _ month: Int) -> Date? {
        guard (1...9999).contains(year) else { return nil }
        return calendar.date(from: DateComponents(year: year, month: month, day: 1))
    }
    private func neighbour(_ delta: Int) -> Date? {
        switch page {
        case .days: calendar.date(byAdding: .month, value: delta, to: month)
        case .months: date(year + delta, 1)
        case .years: date(firstYear + 12 * delta, 1)
        }
    }
    private func navigate(_ delta: Int) -> some View {
        Button { if let date = neighbour(delta) { month = date } } label: {
            Image(systemName: delta < 0 ? "chevron.left" : "chevron.right")
                .font(.system(size: 11, weight: .semibold)).frame(width: 24, height: 24)
        }.buttonStyle(.plain).disabled(neighbour(delta).map(allowed) != true)
            .accessibilityLabel((delta < 0 ? String(localized: "上一") : String(localized: "下一")) + (page == .days ? String(localized: "个月") : page == .months ? String(localized: "年") : String(localized: "组年份")))
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 5) {
                if page == .years {
                    Text("\(String(firstYear))–\(String(firstYear + 11))").font(Theme.heading)
                } else {
                    Button("\(String(year))年") { page = .years }.buttonStyle(.plain).font(Theme.heading)
                    Button(calendar.standaloneMonthSymbols[monthNumber - 1]) { page = .months }.buttonStyle(.plain).font(Theme.heading)
                }
                Spacer()
                navigate(-1)
                navigate(1)
            }
            if page == .days {
                LazyVGrid(columns: columns, spacing: 2) {
                    ForEach(0..<7, id: \.self) { index in
                        Text(calendar.veryShortStandaloneWeekdaySymbols[(index + 1) % 7]).font(Theme.small).foregroundStyle(Theme.muted).frame(height: 17)
                    }
                    ForEach(Self.grid(for: month, calendar: calendar), id: \.self) { date in
                        let selected = calendar.isDate(date, inSameDayAs: day)
                        Button { select(date) } label: {
                            Text(String(calendar.component(.day, from: date))).font(Theme.label.monospacedDigit())
                                .frame(maxWidth: .infinity).frame(height: 25)
                                .foregroundStyle(selected ? Theme.surface : calendar.component(.month, from: date) == monthNumber ? Theme.ink : Theme.muted)
                                .background(selected ? Theme.accent : .clear, in: RoundedRectangle(cornerRadius: 6))
                                .overlay(alignment: .bottom) {
                                    if calendar.isDateInToday(date) { Circle().fill(selected ? Theme.surface : Theme.accent).frame(width: 3, height: 3).padding(.bottom, 2) }
                                }
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(!allowed(date)).opacity(allowed(date) ? 1 : 0.32)
                            .accessibilityLabel(date.formatted(.dateTime.locale(AppLanguage.locale).year().month().day().weekday()))
                            .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 6) {
                    ForEach(0..<12) { index in
                        let isYear = page == .years
                        let target = isYear ? date(firstYear + index, 1) : date(year, index + 1)
                        Button(isYear ? String(firstYear + index) : calendar.standaloneMonthSymbols[index]) {
                            if let target { month = target; page = isYear ? .months : .days }
                        }.buttonStyle(DashboardButton()).disabled(target.map(allowed) != true)
                    }
                }
            }
            HStack(spacing: 5) {
                Button("今天") { select(.now) }.buttonStyle(.plain).foregroundStyle(Theme.accent)
                    .accessibilityIdentifier("calendar.today")
                    .disabled(!allowed(.now))
                Spacer()
                if includesTime {
                    TextField("时", text: $hour).frame(width: 29).accessibilityLabel("小时")
                    Text(":")
                    TextField("分", text: $minute).frame(width: 29).accessibilityLabel("分钟")
                    Button("确定") { if let value { commit(value) } }.buttonStyle(DashboardButton(prominent: true))
                        .disabled(value == nil)
                }
            }.font(Theme.label.monospacedDigit()).textFieldStyle(.roundedBorder)
        }.padding(12).frame(width: 254).foregroundStyle(Theme.ink)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
    }

    private func select(_ date: Date) {
        day = calendar.startOfDay(for: date)
        month = calendar.dateInterval(of: .month, for: date)?.start ?? day
        page = .days
        if !includesTime { commit(day) }
        else if let latest, calendar.isDate(date, inSameDayAs: latest), value == nil {
            hour = String(format: "%02d", calendar.component(.hour, from: latest))
            minute = String(format: "%02d", calendar.component(.minute, from: latest))
        }
    }
}
