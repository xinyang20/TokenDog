import Foundation

extension UsageLedger {
    /// Called inside the schema transaction. A crash rolls back the entire migration.
    func migrateValuationStorage() throws {
        try db.execute("""
            CREATE TABLE IF NOT EXISTS price_terms(term_id INTEGER PRIMARY KEY,payload TEXT NOT NULL UNIQUE);
            """)
        let columns = try db.columns(in: "event_facts")
        guard !columns.contains("price_ref") else { return }
        try db.execute("""
            ALTER TABLE event_facts ADD COLUMN price_ref INTEGER;
            ALTER TABLE event_facts ADD COLUMN price_exact TEXT;
            CREATE TEMP TABLE legacy_codes(kind TEXT,old TEXT,code TEXT,PRIMARY KEY(kind,old)) WITHOUT ROWID;
            """)
        for (kind, vocabulary) in [("reason", LedgerVocabulary.reasons), ("channel", LedgerVocabulary.channels), ("tier", LedgerVocabulary.tiers)] {
            for (code, label) in vocabulary {
                try db.run("INSERT INTO legacy_codes VALUES(?,?,?)", [.text(kind), .text(label), .text(code)])
            }
        }
        // Use deterministic field order so the same unit prices share one reference.
        // The -> operator keeps the decimal amount's original digits, including trailing precision.
        let fields = ["cacheWriteDefault", "url", "from", "input", "output", "read", "write"]
        let terms = "json_object(" + fields.map { "'\($0)',price_detail->'$.\($0)'" }.joined(separator: ",") + ")"
        try db.execute("""
            INSERT OR IGNORE INTO price_terms(payload)
                SELECT DISTINCT \(terms) FROM event_facts WHERE price_detail IS NOT NULL;
            UPDATE event_facts SET
                price_ref=(SELECT term_id FROM price_terms WHERE payload=\(terms)),
                price_exact=price_detail->'$.amount'
                WHERE price_detail IS NOT NULL;
            ALTER TABLE event_facts DROP COLUMN price_detail;
            UPDATE event_facts SET price_version=CASE WHEN instr(price_version,'/')>0 THEN substr(price_version,1,instr(price_version,'/')-1) ELSE price_version END,
                price_reason=coalesce((SELECT code FROM legacy_codes WHERE kind='reason' AND old=price_reason),price_reason),
                price_tier=coalesce((SELECT code FROM legacy_codes WHERE kind='tier' AND old=price_tier),price_tier),
                channel=coalesce((SELECT code FROM legacy_codes WHERE kind='channel' AND old=channel),channel),
                display_name=CASE WHEN project_key='' AND display_name='未归属' THEN '' ELSE display_name END;
            DROP INDEX events_by_time;
            CREATE INDEX events_by_time ON events(event_time) WHERE source='cursor';
            """)
        let unknown = try db.prepare("""
            SELECT \(LedgerProjection.eventColumns) FROM event_facts
            WHERE (price_reason<>'' AND price_reason NOT IN (SELECT code FROM legacy_codes WHERE kind='reason'))
               OR (price_tier<>'' AND price_tier NOT IN (SELECT code FROM legacy_codes WHERE kind='tier'))
               OR channel NOT IN (SELECT code FROM legacy_codes WHERE kind='channel')
               OR (source='devinCLI' AND context_tokens IS NOT NULL AND price_reason IN ('missing_cache_read','missing_cache_write'))
            """)
        // Legacy values outside the known vocabulary are recovered from the row's metering.
        var repair: [UsageEvent] = []
        while try unknown.next() { repair.append(try LedgerProjection.raw(unknown)) }
        let pricing = try FactPricing(db, catalog: PriceBook.updates.snapshot())
        for event in repair {
            try db.run("""
                UPDATE event_facts SET currency=?,amount=?,price_status=?,price_reason=?,price_version=?,
                    price_ref=?,price_exact=?,price_tier=?,channel=? WHERE source=? AND id=?
                """, try pricing.bindings(for: event) + [.text(event.billingChannelCode), .text(event.source.rawValue), .text(event.id)])
        }
        try db.execute("DROP TABLE legacy_codes")
        try LedgerProjection.flush(db)
    }
}
