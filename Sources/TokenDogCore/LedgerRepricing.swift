import Foundation

struct RateInterval {
    let key: String
    let start: Date?
    let end: Date?
}

extension PriceCatalog {
    private struct RateSource: Hashable {
        let url: URL
        let currency: String
        init(_ row: PriceRow) {
            url = row.source
            currency = row.currency
        }
    }

    /// Before the first dated tariff the existing pricing policy carries that
    /// earliest tariff backwards. A change to that tariff reaches earlier events.
    private func differences(from previous: [String: [PriceRow]], to current: [String: [PriceRow]]) -> [RateInterval] {
        var result: [RateInterval] = []
        for key in Set(previous.keys).union(current.keys) {
            let old = previous[key] ?? [], new = current[key] ?? []
            guard old != new else { continue }
            for source in Set((old + new).map(RateSource.init)) {
                let before = old.filter { RateSource($0) == source }.sorted { $0.since < $1.since }
                let after = new.filter { RateSource($0) == source }.sorted { $0.since < $1.since }
                guard before != after else { continue }
                let boundaries = Set((before + after).map(\.since)).sorted()
                for (i, date) in boundaries.enumerated() {
                    let a = before.last { $0.since <= date } ?? before.first
                    let b = after.last { $0.since <= date } ?? after.first
                    if a != b {
                        result.append(RateInterval(key: key, start: i == 0 ? nil : date,
                            end: i + 1 < boundaries.count ? boundaries[i + 1] : nil))
                    }
                }
            }
        }
        return result
    }

    func changes(in db: SQLiteConnection) throws -> [RateInterval] {
        let previous = try LedgerProjection.setting(db, "priceRows", [String: [PriceRow]].self) ?? [:]
        let bundled = try LedgerProjection.setting(db, "officialRows", [String: [PriceRow]].self) ?? official
        return differences(from: previous, to: additional) + differences(from: bundled, to: official)
    }

    func save(to db: SQLiteConnection) throws {
        try LedgerProjection.save(db, "priceRows", additional)
        try LedgerProjection.save(db, "officialRows", official)
        try LedgerProjection.save(db, "catalog", PriceBook.rulesVersion + "/" + version)
    }
}

extension UsageLedger {
    /// Runs inside the schema transaction. Records whose estimate and reason stay the same are left untouched.
    func repriceUnpricedFacts() throws {
        let pricing = try FactPricing(db, catalog: PriceBook.updates.snapshot())
        let query = try db.prepare("SELECT " + LedgerProjection.eventColumns + ",price_reason FROM event_facts WHERE amount IS NULL")
        let reason = Int32(LedgerProjection.eventColumns.split(separator: ",").count)
        var changed: [UsageEvent] = []
        while try query.next() {
            let event = try LedgerProjection.raw(query)
            let fresh = PriceBook.codedValuation(event, catalog: pricing.catalog)
            if fresh.estimate != nil || fresh.reason != query.text(reason) { changed.append(event) }
        }
        let update = try db.prepare("""
            UPDATE event_facts SET currency=?,amount=?,price_status=?,price_reason=?,price_version=?,price_ref=?,price_exact=?,price_tier=?
            WHERE source=? AND id=?
            """)
        for event in changed {
            try update.bind(try pricing.bindings(for: event) + [.text(event.source.rawValue), .text(event.id)])
            _ = try update.next()
            try update.reset()
        }
        try LedgerProjection.flush(db)
    }

    /// All candidate selection, fact edits and affected hour aggregates commit atomically.
    @discardableResult
    func applyCatalog(_ catalog: PriceCatalog, progress: @Sendable (Int, Int) -> Void = { _, _ in }) throws -> Int {
        let changes = try catalog.changes(in: db)
        guard !changes.isEmpty else { try catalog.save(to: db); return 0 }
        try db.execute("""
            CREATE TEMP TABLE IF NOT EXISTS reprice_keys(source TEXT,id TEXT,PRIMARY KEY(source,id)) WITHOUT ROWID;
            DELETE FROM reprice_keys;
            """)
        let available = try db.prepare("SELECT DISTINCT model_key FROM hourly INDEXED BY hourly_model")
        var models = Set<String>()
        while try available.next() { if let key = available.text(0) { models.insert(key) } }
        for change in changes {
            let components = change.key.split(separator: "/", maxSplits: 1).map(String.init)
            guard let last = components.last else { continue }
            let scoped = components.count == 2
            var matching = Set([change.key, last])
            // A source can store a scoped name while price lookup uses its base.
            if !scoped { for prefix in ["cursor/", "devin/", "opencode-go/"] { matching.insert(prefix + last) } }
            if !scoped, last.hasPrefix("gemini-") {
                matching.formUnion(["google/" + last, "models/" + last])
            }
            if !scoped { matching.formUnion(PriceBook.aliasPrefixes.map { $0 + last }) }
            // A changed unscoped fallback on an official Droid model also affects custom model aliases.
            if !scoped {
                matching.formUnion(models.filter { key in
                    guard key.hasPrefix("custom:") else { return false }
                    let name = String(key.dropFirst("custom:".count))
                    return name == last || (name.hasPrefix(last + "-") && Int(name.dropFirst(last.count + 1)) != nil)
                })
            }
            // Devin and Antigravity model names carry a reasoning effort or routing variant that price lookup sets aside.
            matching.formUnion(models.filter { PriceBook.withoutEffort($0) == last })
            // A Factory or Devin Fast variant without a tariff of its own uses the standard model's.
            matching.formUnion(models.filter { key in
                var name = key
                if name.hasPrefix("custom:") {
                    name.removeFirst("custom:".count)
                    if let slot = name.range(of: #"-[0-9]+$"#, options: .regularExpression) { name.removeSubrange(slot) }
                }
                guard name.hasSuffix("-fast") else { return false }
                let standard = String(name.dropLast("-fast".count))
                return standard == last || PriceBook.withoutEffort(standard) == last
            })
            for model in matching.intersection(models) {
                var predicates = ["f.model_key=?", "h.model_key=?"]
                var params: [SQLiteValue] = [.text(model), .text(model)]
                // An explicit model ID such as "route/sample" can itself match a
                // tariff. The provider is needed when matching its bare alias.
                if scoped && (model != change.key || ["cursor", "devin", "opencode-go"].contains(components[0])) {
                    let hasProvider = "f.provider=? COLLATE NOCASE"
                    if components[0] == "opencode-go" {
                        predicates.append("f.channel='opencode_go'")
                    } else {
                        predicates.append(components[0] == "devin" ? "(\(hasProvider) OR (f.source='devinDesktop' AND f.provider IS NULL))" : hasProvider)
                        params.append(.text(components[0]))
                    }
                }
                if let start = change.start {
                    predicates.append("f.event_time>=? AND h.hour>=?")
                    params += [.real(start.timeIntervalSince1970), .real(floor(start.timeIntervalSince1970 / 3600) * 3600)]
                }
                if let end = change.end {
                    predicates.append("(f.event_time<? OR (f.source='droid' AND f.observation_start<?))")
                    params += [.real(end.timeIntervalSince1970), .real(end.timeIntervalSince1970)]
                }
                try db.run("""
                    INSERT OR IGNORE INTO reprice_keys
                    SELECT f.source,f.id FROM (SELECT DISTINCT source,session_id,hour,model_key FROM hourly
                        WHERE model_key=?) h CROSS JOIN event_facts f INDEXED BY facts_by_session_hour
                    ON f.source=h.source AND f.session_id=h.session_id AND f.hour=h.hour
                    WHERE \(predicates.joined(separator: " AND "))
                    """, [.text(model)] + params)
            }
        }
        let pricing = try FactPricing(db, catalog: catalog)
        let query = try db.prepare("SELECT " + LedgerProjection.eventColumns + " FROM event_facts WHERE (source,id) IN (SELECT source,id FROM reprice_keys)")
        let update = try db.prepare("""
            UPDATE event_facts SET currency=?,amount=?,price_status=?,price_reason=?,price_version=?,price_ref=?,price_exact=?,price_tier=?
            WHERE source=? AND id=?
            """)
        let counter = try db.prepare("SELECT count(*) FROM reprice_keys")
        _ = try counter.next()
        let total = counter.integer(0) ?? 0
        var count = 0
        progress(count, total)
        while try query.next() {
            try Task.checkCancellation()
            let event = try LedgerProjection.raw(query)
            try update.bind(try pricing.bindings(for: event) + [.text(event.source.rawValue), .text(event.id)])
            _ = try update.next()
            try update.reset()
            count += 1
            if count % 512 == 0 { progress(count, total) }
        }
        try LedgerProjection.flush(db)
        try catalog.save(to: db)
        try db.execute("DELETE FROM reprice_keys")
        progress(count, total)
        return count
    }

    @discardableResult
    public func repriceChanged(progress: @Sendable (Int, Int) -> Void = { _, _ in }) throws -> Int {
        try lock.withLock {
            var count = 0
            try db.transaction { count = try applyCatalog(PriceBook.updates.snapshot(), progress: progress) }
            return count
        }
    }
}
