import Foundation

public enum SubscriptionCycle: String, Codable, CaseIterable, Sendable {
    case fiveHours, sixHours, daily, weekly, monthly, reported, unknown
}

public enum SubscriptionBoundarySource: String, Codable, Sendable {
    case reported, duration, calendar, previousReset, firstObservation, unknown
    public var label: String {
        switch self {
        case .reported: String(localized: "来源给出起止", bundle: .module)
        case .duration: String(localized: "按重置时间和时长推算", bundle: .module)
        case .calendar: String(localized: "按来源时区和日历推算", bundle: .module)
        case .previousReset: String(localized: "按相邻观测重置推算", bundle: .module)
        case .firstObservation: String(localized: "部分周期 · 从首次读数起", bundle: .module)
        case .unknown: String(localized: "窗口边界不完整", bundle: .module)
        }
    }
}

public enum SubscriptionObservationOrigin: String, Codable, Sendable {
    case provider, manual, localLog, codexRPC
    public var label: String {
        switch self {
        case .provider: String(localized: "服务商快照", bundle: .module)
        case .manual: String(localized: "手动录入", bundle: .module)
        case .localLog: String(localized: "本地日志", bundle: .module)
        case .codexRPC: String(localized: "Codex 官方观测 · 账户身份未提供", bundle: .module)
        }
    }
}

public struct SubscriptionAmount: Equatable, Sendable {
    public let value: Double
    public let unit: String
    public let isDerived: Bool
}

public struct SubscriptionWindowSample: Equatable, Codable, Sendable {
    public let plan: SubscriptionPlan
    public let pool: SubscriptionPool
    public let scope: String
    public let windowKey: String
    public let label: String
    public let cycle: SubscriptionCycle
    public let observedAt: Date
    public let startsAt: Date?
    public let resetsAt: Date?
    public let durationMinutes: Int?
    public let timeZoneID: String?
    public let percentUsed: Double?
    public let cap: Double?
    public let used: Double?
    public let remaining: Double?
    public let unit: String?
    public let origin: SubscriptionObservationOrigin

    public init(plan: SubscriptionPlan, pool: SubscriptionPool, scope: String, windowKey: String, label: String,
                cycle: SubscriptionCycle, observedAt: Date, startsAt: Date? = nil, resetsAt: Date? = nil,
                durationMinutes: Int? = nil, timeZoneID: String? = nil, percentUsed: Double? = nil,
                cap: Double? = nil, used: Double? = nil, remaining: Double? = nil, unit: String? = nil,
                origin: SubscriptionObservationOrigin = .provider) {
        self.plan = plan; self.pool = pool; self.scope = scope; self.windowKey = windowKey; self.label = label
        self.cycle = cycle; self.observedAt = observedAt; self.startsAt = startsAt; self.resetsAt = resetsAt
        self.durationMinutes = durationMinutes.flatMap { $0 > 0 && $0 <= 527_040 ? $0 : nil }
        self.timeZoneID = timeZoneID.flatMap { TimeZone(identifier:$0)?.identifier }
        self.percentUsed = percentUsed.flatMap { $0.isFinite && (0...100).contains($0) ? $0 : nil }
        self.unit = unit?.trimmingCharacters(in:.whitespacesAndNewlines).nilForWindowIfEmpty
        self.cap = Self.valid(cap); self.used = Self.valid(used); self.remaining = Self.valid(remaining)
        self.origin = origin
    }

    private static func valid(_ value: Double?) -> Double? { value.flatMap { $0 >= 0 && $0.isFinite ? $0 : nil } }

    public func scopedForHistory(_ scope: String, origin: SubscriptionObservationOrigin) -> Self {
        Self(plan:plan,pool:pool,scope:scope,windowKey:windowKey,label:label,cycle:cycle,observedAt:observedAt,
             startsAt:startsAt,resetsAt:resetsAt,durationMinutes:durationMinutes,timeZoneID:timeZoneID,
             percentUsed:percentUsed,cap:cap,used:used,remaining:remaining,unit:unit,origin:origin)
    }

    private func quantity(_ value: Double?, derived: Bool) -> SubscriptionAmount? {
        guard let value = Self.valid(value), let unit else { return nil }
        return SubscriptionAmount(value:value,unit:unit,isDerived:derived)
    }
    public var resolvedCap: SubscriptionAmount? {
        if let cap { return quantity(cap,derived:false) }
        if plan == .factory { return nil }
        if let used, let remaining { return quantity(used + remaining,derived:true) }
        if let p = percentUsed, p > 0, let used { return quantity(used / (p/100),derived:true) }
        if let p = percentUsed, p < 100, let remaining { return quantity(remaining / (1-p/100),derived:true) }
        return nil
    }
    public var resolvedUsed: SubscriptionAmount? {
        if let used { return quantity(used,derived:false) }
        if plan == .factory { return nil }
        guard let cap = resolvedCap?.value else { return nil }
        if let remaining { return quantity(cap - remaining,derived:true) }
        return quantity(percentUsed.map { cap * ($0/100) },derived:true)
    }
    public var resolvedRemaining: SubscriptionAmount? {
        if let remaining { return quantity(remaining,derived:false) }
        if plan == .factory { return nil }
        guard let cap = resolvedCap?.value else { return nil }
        if let used { return quantity(cap - used,derived:true) }
        return quantity(percentUsed.map { cap * (1-$0/100) },derived:true)
    }

    var bounds: (start: Date?, end: Date?, kind: SubscriptionBoundarySource) {
        if let start = startsAt, let end = resetsAt {
            return start < end ? (start,end,.reported) : (nil,nil,.unknown)
        }
        guard let end = resetsAt else { return (startsAt,nil,.unknown) }
        if let minutes = durationMinutes {
            return (end.addingTimeInterval(-Double(minutes)*60),end,.duration)
        }
        if cycle == .fiveHours { return (end.addingTimeInterval(-5*3600),end,.duration) }
        if cycle == .sixHours { return (end.addingTimeInterval(-6*3600),end,.duration) }
        guard let timeZoneID, let zone = TimeZone(identifier:timeZoneID) else { return (nil,end,.unknown) }
        var cal = Calendar(identifier:.gregorian)
        cal.timeZone = zone
        switch cycle {
        case .daily: return (cal.date(byAdding:.day,value:-1,to:end),end,.calendar)
        case .weekly: return (cal.date(byAdding:.day,value:-7,to:end),end,.calendar)
        case .monthly:
            // The prior month of a clipped anniversary (e.g. Feb 28) is
            // ambiguous without an official start. Only infer a calendar month
            // when reset actually hits the start of a month in the source zone.
            if let month = cal.dateInterval(of:.month,for:end.addingTimeInterval(-1)), month.end == end {
                return (month.start,end,.calendar)
            }
            fallthrough
        default: return (nil,end,.unknown)
        }
    }

    var hasMeasurements: Bool {
        percentUsed != nil || (unit != nil && [cap,used,remaining].contains(where:{ $0 != nil }))
    }

    var reportsNoUsage: Bool {
        if let percentUsed { return percentUsed == 0 && (used ?? 0) == 0 }
        if let used { return used == 0 }
        if let cap, let remaining { return remaining >= cap }
        return false
    }

    var seriesKey: String { windowKey }
    var bucketID: String {
        let b = bounds
        let outside = b.end.map { observedAt >= $0 } == true || b.start.map { observedAt < $0 } == true
        let isolate = b.end == nil || outside ? observedAt : nil
        func code(_ date:Date?) -> String { date.map { String($0.timeIntervalSince1970.bitPattern) } ?? "-" }
        return [plan.rawValue,pool.rawValue,scope,seriesKey,cycle.rawValue,code(b.end),code(isolate)]
            .map { "\($0.utf8.count):\($0)" }.joined(separator:"/")
    }
}

private extension String {
    var nilForWindowIfEmpty: String? { isEmpty ? nil : self }
}

public struct SubscriptionWindowRecord: Identifiable, Equatable, Sendable {
    public let id: String
    public let first: SubscriptionWindowSample
    public let latest: SubscriptionWindowSample
    public private(set) var start: Date?
    public private(set) var end: Date?
    public private(set) var boundarySource: SubscriptionBoundarySource
    public let observationCount: Int
    public let isOutsideWindow: Bool
    public private(set) var isSupersededForecast: Bool
    public private(set) var endedEarly = false
    public private(set) var truncatedAtObservation = false
    /// Every reading was unused and the window would start at the first reading.
    public private(set) var isUnstarted = false
    /// Every reading reported no usage.
    private var isIdle = false
    public let capSample: SubscriptionWindowSample?
    public var plan: SubscriptionPlan { latest.plan }
    public var pool: SubscriptionPool { latest.pool }
    public var scope: String { latest.scope }
    public var windowKey: String { latest.windowKey }
    public var label: String { latest.label }
    public var cycle: SubscriptionCycle { latest.cycle }
    /// Older archives stored nonstandard durations under reported.
    public var displayCycle: SubscriptionCycle {
        latest.cycle == .reported && latest.durationMinutes == 360 ? .sixHours : latest.cycle
    }
    public var resolvedCap: SubscriptionAmount? {
        let current = latest.resolvedCap
        if let current, !current.isDerived { return current }
        guard let observed = capSample?.resolvedCap, !observed.isDerived,
              latest.unit == nil || observed.unit == latest.unit else { return current }
        if let current, current.value != observed.value { return current }
        if latest.unit != nil, (latest.used ?? 0) > observed.value || (latest.remaining ?? 0) > observed.value { return current }
        return observed
    }
    public var resolvedUsed: SubscriptionAmount? {
        if let amount = latest.resolvedUsed { return amount }
        if plan == .factory { return nil }
        guard let total = resolvedCap else { return nil }
        if let remaining = latest.remaining, latest.unit == total.unit {
            return SubscriptionAmount(value:total.value-remaining,unit:total.unit,isDerived:true)
        }
        guard let pct = latest.percentUsed else { return nil }
        return SubscriptionAmount(value:total.value * (pct / 100),unit:total.unit,isDerived:true)
    }
    public var resolvedRemaining: SubscriptionAmount? {
        if let amount = latest.resolvedRemaining { return amount }
        if plan == .factory { return nil }
        guard let total = resolvedCap else { return nil }
        if let used = latest.used, latest.unit == total.unit {
            return SubscriptionAmount(value:total.value-used,unit:total.unit,isDerived:true)
        }
        guard let pct = latest.percentUsed else { return nil }
        return SubscriptionAmount(value:total.value * (1-pct/100),unit:total.unit,isDerived:true)
    }
    /// Cost attribution is valid only for a complete, plausible, unretracted interval.
    public var interval: DateInterval? {
        guard !isSupersededForecast, !isOutsideWindow, let start, let end, start < end else { return nil }
        return DateInterval(start:start,end:end)
    }

    private struct Series: Hashable {
        let plan: SubscriptionPlan, pool: SubscriptionPool, scope: String, key: String
    }
    public static func group(_ samples: [SubscriptionWindowSample]) -> [Self] {
        let series = Dictionary(grouping: samples.filter { $0.hasMeasurements && !$0.scope.isEmpty && !$0.windowKey.isEmpty }) {
            Series(plan: $0.plan, pool: $0.pool, scope: $0.scope, key: $0.windowKey)
        }
        return series.values.flatMap(groupSeries).sorted { ($0.latest.observedAt, $0.id) > ($1.latest.observedAt, $1.id) }
    }

    private static func groupSeries(_ points: [SubscriptionWindowSample]) -> [Self] {
        let ordered = points.sorted {
            ($0.observedAt, $0.origin.rawValue, $0.resetsAt ?? .distantPast) <
            ($1.observedAt, $1.origin.rawValue, $1.resetsAt ?? .distantPast)
        }
        var windows: [Self] = [], isolated: [Self] = [], cluster: [SubscriptionWindowSample] = []
        let tolerance: TimeInterval = 120
        var earliestPrediction = Date.distantFuture
        var latestPrediction = Date.distantPast
        func makeRecord(_ samples: [SubscriptionWindowSample], outside: Bool) -> Self {
            let first = samples[0], last = samples[samples.count - 1]
            let explicitStarts = samples.compactMap(\.startsAt)
            var bounds = last.bounds
            if let low = explicitStarts.min(), let high = explicitStarts.max() {
                if high.timeIntervalSince(low) > 120 { bounds = (nil, last.resetsAt, .unknown) }
                else { bounds = (explicitStarts.last, last.resetsAt, .reported) }
            } else if bounds.start == nil, let earlier = samples.last(where: { $0.bounds.start != nil }),
                      let start = earlier.bounds.start, let previousEnd = earlier.resetsAt, let end = last.resetsAt {
                bounds = (start.addingTimeInterval(end.timeIntervalSince(previousEnd)), end, earlier.bounds.kind)
            }
            return Self(id: first.bucketID + "/" + String(first.observedAt.timeIntervalSince1970.bitPattern), first: first, latest: last, start: bounds.start, end: bounds.end,
                        boundarySource: bounds.kind, observationCount: samples.count, isOutsideWindow: outside,
                        isSupersededForecast: false, capSample: samples.last { $0.cap != nil && $0.unit != nil })
        }
        func finishCluster() {
            guard !cluster.isEmpty else { return }
            var next = makeRecord(cluster, outside: false)
            // Before first use, rolling meters report a reset one period after every reading.
            next.isIdle = cluster.allSatisfy(\.reportsNoUsage)
            next.isUnstarted = next.isIdle
                && cluster[cluster.count - 1].bounds.start.map { $0 >= cluster[0].observedAt.addingTimeInterval(-tolerance) } == true
            cluster.removeAll(keepingCapacity: true)
            // Only the newest placeholder can still describe the current state.
            if windows.last?.isUnstarted == true { windows.removeLast() }
            // After a reset some meters carry an unused window forward until they start rolling.
            // An unused window replaced before its reset carries no information.
            if let last = windows.last, last.isIdle, let end = last.end, end > next.first.observedAt { windows.removeLast() }
            if next.start == nil, let end = next.end {
                if let prior = windows.last?.end, prior <= next.first.observedAt, adjacent(prior, end, cycle: next.cycle) {
                    next.start = prior
                    next.boundarySource = .previousReset
                } else {
                    next.start = next.first.observedAt
                    next.boundarySource = .firstObservation
                }
            }
            if let i = windows.indices.last, let previousEnd = windows[i].end, let start = next.start, start < previousEnd {
                if previousEnd <= next.first.observedAt {
                    next.start = previousEnd
                    next.boundarySource = .previousReset
                } else if next.first.observedAt == windows[i].latest.observedAt {
                    windows[i].isSupersededForecast = true
                    next.isSupersededForecast = true
                } else {
                    let fromReading = next.boundarySource == .firstObservation || start <= (windows[i].start ?? .distantPast)
                    let cut = min(previousEnd, fromReading ? next.first.observedAt : start)
                    windows[i].end = cut
                    windows[i].endedEarly = cut < previousEnd
                    windows[i].truncatedAtObservation = fromReading && cut < previousEnd
                    next.start = cut
                    if fromReading { next.boundarySource = .firstObservation }
                }
            }
            windows.append(next)
        }
        for (index, point) in ordered.enumerated() {
            let bounds = point.bounds
            let outside = bounds.end.map { point.observedAt >= $0 } == true || bounds.start.map { point.observedAt < $0 } == true
            guard let reset = bounds.end, !outside else {
                isolated.append(makeRecord([point], outside: outside))
                continue
            }
            // A banked reset starts a newer window while in-flight sessions can still log the
            // replaced one. Skip those readings while later readings confirm the newer window.
            func current(_ date: Date?) -> Bool {
                date.map { $0 >= earliestPrediction.addingTimeInterval(-tolerance) && $0 <= latestPrediction.addingTimeInterval(tolerance) } == true
            }
            if !cluster.isEmpty, reset < earliestPrediction.addingTimeInterval(-tolerance),
               windows.contains(where: { window in window.latest.resetsAt.map { abs($0.timeIntervalSince(reset)) <= tolerance } == true }),
               ordered[(index + 1)...].contains(where: { current($0.resetsAt) }) {
                continue
            }
            // Gemini can briefly report an unused rolling meter inside a started window. Skip such a
            // reading when the next measured reading returns to the window and no later reading
            // confirms the rolling reset, which a banked reset would.
            func placeholder(_ sample: SubscriptionWindowSample) -> Bool {
                sample.reportsNoUsage && sample.bounds.start.map { $0 >= sample.observedAt.addingTimeInterval(-tolerance) } == true
            }
            let later = ordered[(index + 1)...].lazy
            if placeholder(point), !current(reset), cluster.contains(where: { !$0.reportsNoUsage }),
               let resumed = later.prefix(while: { $0.observedAt < latestPrediction }).first(where: { !placeholder($0) }),
               current(resumed.resetsAt),
               !later.prefix(while: { $0.observedAt < reset }).contains(where: { $0.resetsAt.map { abs($0.timeIntervalSince(reset)) <= tolerance } == true }) {
                continue
            }
            if let first = cluster.first, let anchor = first.resetsAt {
                // Codex logs can approach the same reset from both sides. Require an
                // intermediate reading within tolerance and a bounded overall spread.
                let overlapsPredictions = reset >= earliestPrediction.addingTimeInterval(-tolerance)
                    && reset <= latestPrediction.addingTimeInterval(tolerance)
                let spread = max(reset, latestPrediction).timeIntervalSince(min(reset, earliestPrediction))
                let logJitter = point.plan == .chatGPT && point.origin == .localLog
                    && point.durationMinutes == first.durationMinutes && point.observedAt < earliestPrediction
                    && overlapsPredictions && spread <= 2 * tolerance
                let matchesAnchor = abs(reset.timeIntervalSince(anchor)) <= tolerance
                    && (point.plan != .chatGPT || spread <= 2 * tolerance)
                if !matchesAnchor && !logJitter {
                    finishCluster()
                }
            }
            if cluster.isEmpty {
                earliestPrediction = reset
                latestPrediction = reset
            } else {
                earliestPrediction = min(earliestPrediction, reset)
                latestPrediction = max(latestPrediction, reset)
            }
            if cluster.last != point { cluster.append(point) }
        }
        finishCluster()
        return windows + isolated
    }

    private static func adjacent(_ previous: Date,_ next: Date,cycle: SubscriptionCycle) -> Bool {
        let span = next.timeIntervalSince(previous)
        switch cycle {
        case .daily: return abs(span - 86_400) <= 7200
        case .weekly: return abs(span - 7 * 86_400) <= 7200
        case .monthly:
            var cal = Calendar(identifier:.gregorian); cal.timeZone = TimeZone(secondsFromGMT:0)!
            guard let following = cal.date(byAdding:.month,value:1,to:previous) else { return false }
            if abs(following.timeIntervalSince(next)) <= 7200 { return true }
            // A billing anniversary can be clamped at the end of February and return
            // to the end of March. Check both month ends and the time of day.
            guard (27...32).contains(span / 86_400),
                  let a = cal.dateInterval(of:.month,for:previous), let b = cal.dateInterval(of:.month,for:next),
                  a.end == b.start, a.end.timeIntervalSince(previous) <= 86_400,
                  b.end.timeIntervalSince(next) <= 86_400 else { return false }
            return abs(a.end.timeIntervalSince(previous) - b.end.timeIntervalSince(next)) <= 7200
        default: return false
        }
    }
}
