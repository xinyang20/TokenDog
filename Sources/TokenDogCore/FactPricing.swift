import Foundation

/// All prices used by a write transaction are drawn from one catalog snapshot.
struct PriceCatalog: Sendable {
    let official: [String: [PriceRow]]
    let additional: [String: [PriceRow]]
    let version: String

    func candidates(model: String, provider: String?) -> [PriceRow] {
        let base = additional[PriceUpdates.key(model)] ?? []
        guard let provider else { return base }
        return (additional[PriceUpdates.key("\(provider)/\(model)")] ?? []) + base
    }
}

final class FactPricing {
    let catalog: PriceCatalog
    private let db: SQLiteConnection
    private var terms: [StoredPriceTerms: Int] = [:]
    private let encoder: JSONEncoder

    init(_ db: SQLiteConnection, catalog: PriceCatalog) throws {
        self.db = db
        self.catalog = catalog
        encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let saved = try db.prepare("SELECT term_id,payload FROM price_terms")
        while try saved.next() {
            guard let id = saved.integer(0), let payload = saved.text(1) else { throw DatabaseError.invalidLedger }
            let term = try JSONDecoder().decode(StoredPriceTerms.self, from: Data(payload.utf8))
            terms[term] = id
        }
    }

    func reference(_ term: StoredPriceTerms) throws -> Int {
        if let id = terms[term] { return id }
        let payload = String(decoding: try encoder.encode(term), as: UTF8.self)
        let row = try db.statement("INSERT INTO price_terms(payload) VALUES(?) RETURNING term_id", [.text(payload)])
        guard try row.next(), let id = row.integer(0) else { throw DatabaseError.invalidLedger }
        _ = try row.next()
        terms[term] = id
        return id
    }

    func bindings(for event: UsageEvent) throws -> [SQLiteValue] {
        let (estimate, reason) = PriceBook.codedValuation(event, catalog: catalog)
        let status = estimate.map { $0.isCarriedForward ? "carried" : "priced" } ?? "unpriced"
        return [
            .text(estimate?.currency), .real(estimate.map { NSDecimalNumber(decimal: $0.amount).doubleValue }),
            .text(status), .text(reason), .text(PriceBook.rulesVersion),
            .integer(try estimate.map { try reference(StoredPriceTerms($0)) }),
            .text(estimate.map { NSDecimalNumber(decimal: $0.amount).stringValue }),
            .text(estimate?.tierCode ?? "")
        ]
    }
}
