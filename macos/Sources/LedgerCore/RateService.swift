import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Daily exchange rates from frankfurter.dev, which is free and needs no key.
/// A request holds only two currency codes and a date range.
public struct RateService: Sendable {
    public struct Request: Hashable, Sendable {
        public let from: String
        public let to: String
        public let start: Day
        public let end: Day
    }

    public init() {}

    /// The rates the book needs and does not have yet, one request per currency pair.
    public static func needed(_ snapshot: Snapshot) -> [Request] {
        let book = snapshot.book
        var starts: [[String]: Day] = [:]
        func need(_ from: String, _ to: String, _ day: Day) {
            guard from != to else { return }
            starts[[from, to]] = min(starts[[from, to]] ?? day, day)
        }
        for account in book.accounts.all {
            let entries = snapshot.entries[account.id] ?? []
            let first = entries.first?.date ?? snapshot.today
            need(account.currency, book.currency, first)
            for entry in entries {
                need(entry.currency, account.currency, entry.date)
                need(entry.currency, book.currency, entry.date)
                for currency in snapshot.priceCurrencies[entry.trade?.securityID ?? ""] ?? [] { need(currency, account.currency, entry.date) }
            }
        }
        let known = Dictionary(grouping: book.rates.all) { [$0.from, $0.to] }.mapValues { rates in
            (first: rates.map(\.date).min()!, last: rates.map(\.date).max()!)
        }
        return starts.compactMap { pair, start -> Request? in
            var start = start
            // A week of slack: the first days of a range may fall on a weekend or holiday.
            if let range = known[pair], range.first <= start + 7 {
                guard range.last < snapshot.today - 1 else { return nil }
                start = range.last + 1
            }
            return Request(from: pair[0], to: pair[1], start: start, end: snapshot.today)
        }.sorted { ($0.from, $0.to) < ($1.from, $1.to) }
    }

    public func fetch(_ request: Request) async throws -> [ExchangeRate] {
        var url = URLComponents(string: "https://api.frankfurter.dev/v2/rates")!
        url.queryItems = [URLQueryItem(name: "from", value: request.start.description), URLQueryItem(name: "to", value: request.end.description),
                          URLQueryItem(name: "base", value: request.from), URLQueryItem(name: "quotes", value: request.to)]
        let (data, response) = try await URLSession.shared.data(from: url.url!)
        guard let status = (response as? HTTPURLResponse)?.statusCode, status == 200 else {
            throw LedgerError("No exchange rates found for \(request.from) to \(request.to).")
        }
        return try RateService.parse(data, from: request.from, to: request.to)
    }

    static func parse(_ data: Data, from: String, to: String) throws -> [ExchangeRate] {
        guard let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw LedgerError("The exchange rate service sent something unexpected.")
        }
        return rows.compactMap { row in
            guard let date = (row["date"] as? String).flatMap(Day.init(iso:)), let rate = (row["rate"] as? NSNumber).flatMap({ Decimal(plain: $0.stringValue) ?? $0.decimalValue }),
                  (row["quote"] as? String).map({ $0.uppercased() == to }) ?? true else { return nil }
            return ExchangeRate(from: from, to: to, date: date, rate: rate)
        }
    }
}
