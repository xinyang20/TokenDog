import Foundation

public enum SubscriptionCycle: String, Codable, CaseIterable, Sendable {
    case fiveHours, sixHours, daily, weekly, monthly, reported, unknown
}

public enum SubscriptionBoundarySource: String, Codable, Sendable {
    case reported, duration, calendar, previousReset, unknown
    public var label: String {
        switch self {
        case .reported: "来源给出起止"
        case .duration: "按重置时间和时长推算"
        case .calendar: "按来源时区和日历推算"
        case .previousReset: "按相邻观测重置推算"
        case .unknown: "窗口边界不完整"
        }
    }
}

public enum SubscriptionObservationOrigin: String, Codable, Sendable {
    case provider, manual, localLog, codexRPC
    public var label: String {
        switch self {
        case .provider: "服务商快照"
        case .manual: "手动录入"
        case .localLog: "本地日志"
        case .codexRPC: "Codex 官方观测 · 账户身份未提供"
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

    // The permitted RPC doesn't identify the account. Keep distinct captures independently
    // inspectable, without combining a cap or a reset from another login.
    var seriesKey: String {
        origin == .codexRPC ? windowKey + "@" + String(observedAt.timeIntervalSince1970.bitPattern) : windowKey
    }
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
    public let start: Date?
    public let end: Date?
    public let boundarySource: SubscriptionBoundarySource
    public let observationCount: Int
    public let isOutsideWindow: Bool
    public let isSupersededForecast: Bool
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
        let plan: SubscriptionPlan, pool: SubscriptionPool, scope: String, key: String, cycle: SubscriptionCycle
    }
    private struct WindowID: Hashable { let series: Series; let end: Date?; let isolated: Date? }
    public static func group(_ samples: [SubscriptionWindowSample]) -> [Self] {
        group(samples, counts:[:],supersededIDs:[],conflictingStarts:[])
    }
    static func group(_ samples:[SubscriptionWindowSample],counts:[String:Int],supersededIDs:Set<String>,conflictingStarts:Set<String>) -> [Self] {
        struct Point:Hashable { let at:Date; let origin:SubscriptionObservationOrigin }
        var groups = [WindowID:[Point:SubscriptionWindowSample]]()
        for s in samples where s.hasMeasurements && !s.scope.isEmpty && !s.windowKey.isEmpty {
            let bounds = s.bounds
            let outside = bounds.end.map { s.observedAt >= $0 } == true || bounds.start.map { s.observedAt < $0 } == true
            let series = Series(plan:s.plan,pool:s.pool,scope:s.scope,key:s.seriesKey,cycle:s.cycle)
            // No reset or stale payload: retain the point without merging it with a cycle.
            let key = WindowID(series:series,end:bounds.end,isolated:bounds.end == nil || outside ? s.observedAt : nil)
            groups[key,default:[:]][Point(at:s.observedAt,origin:s.origin)] = s
        }
        var forecasts = [Series:[Date]]()
        var simultaneous = [Series:[Date:Int]]()
        for (key, values) in groups where key.isolated == nil {
            let times = Set(values.keys.map(\.at))
            forecasts[key.series,default:[]].append(contentsOf:times)
            for date in times { simultaneous[key.series,default:[:]][date,default:0] += 1 }
        }
        for key in forecasts.keys { forecasts[key]?.sort() }
        var ambiguousStarts = conflictingStarts
        let records = groups.compactMap { key, observations -> Self? in
            let ordered = observations.values.sorted { ($0.observedAt,$0.origin.rawValue) < ($1.observedAt,$1.origin.rawValue) }
            guard let first = ordered.first, let latest = ordered.last else { return nil }
            let boundarySample = ordered.last(where:{ $0.bounds.kind == .reported }) ??
                ordered.last(where:{ $0.bounds.start != nil && $0.bounds.end != nil }) ?? latest
            var bounds = boundarySample.bounds
            // A single reset can be reported with conflicting explicit starts.
            if Set(ordered.compactMap(\.startsAt)).count > 1 { ambiguousStarts.insert(latest.bucketID) }
            if ambiguousStarts.contains(latest.bucketID) { bounds = (nil,bounds.end,.unknown) }
            let outside = bounds.end.map { latest.observedAt >= $0 } == true || bounds.start.map { first.observedAt < $0 } == true
            // A new forecast observed before the previous forecast expired may
            // be a correction. Do not count both overlapping forecasts as spend.
            let schedule = forecasts[key.series] ?? []
            var low = 0, high = schedule.count
            while low < high {
                let mid = (low+high)/2
                if schedule[mid] <= latest.observedAt { low = mid+1 } else { high = mid }
            }
            let superseded = supersededIDs.contains(latest.bucketID) || (simultaneous[key.series]?[latest.observedAt] ?? 0) > 1 ||
                (low < schedule.count && bounds.end.map { schedule[low] < $0 } == true)
            return Self(id:latest.bucketID,first:first,latest:latest,start:bounds.start,end:bounds.end,boundarySource:bounds.kind,
                        observationCount:counts[latest.bucketID] ?? ordered.count,isOutsideWindow:outside,isSupersededForecast:superseded,
                        capSample:ordered.last(where:{ $0.cap != nil && $0.unit != nil }))
        }
        let series = Dictionary(grouping: records) { r in Series(plan:r.plan,pool:r.pool,scope:r.scope,key:r.latest.seriesKey,cycle:r.cycle) }
        return series.values.flatMap { series in
            var prior: Date?
            return series.sorted { ($0.end ?? .distantFuture,$0.id) < ($1.end ?? .distantFuture,$1.id) }.map { r in
                guard !r.isOutsideWindow, !r.isSupersededForecast, let end = r.end else { return r }
                defer { prior = end }
                guard r.start == nil, !ambiguousStarts.contains(r.id), let prior, prior <= r.first.observedAt, r.latest.observedAt < end,
                      adjacent(prior,end,cycle:r.cycle) else { return r }
                return Self(id:r.id,first:r.first,latest:r.latest,start:prior,end:end,boundarySource:.previousReset,
                            observationCount:r.observationCount,isOutsideWindow:false,isSupersededForecast:false,capSample:r.capSample)
            }
        }.sorted { ($0.latest.observedAt,$0.id) > ($1.latest.observedAt,$1.id) }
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
