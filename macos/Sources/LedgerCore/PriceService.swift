import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Daily closing prices of cryptocurrencies from Coinbase's public market data, which needs no key.
/// A request holds only a coin's ticker and a date range.
public struct PriceService: Sendable {
    public struct Request: Hashable, Sendable {
        public let securityID: String
        public let ticker: String
        public let start: Day
        public let end: Day
    }

    static let currency = "USD"
    /// The most days Coinbase sends at once.
    static let pageLength = 300

    public init() {}

    /// The securities traded in crypto accounts and nowhere else, by ticker.
    ///
    /// Some funds share a coin's ticker (BTC and ETH are also ETFs), so a ticker that is also traded
    /// in an investment account is not taken for a coin.
    public static func coins(_ snapshot: Snapshot) -> [Security] {
        var kinds: [String: Set<AccountKind>] = [:]
        for account in snapshot.book.accounts.all {
            for entry in snapshot.entries[account.id] ?? [] {
                if let trade = entry.trade { kinds[trade.securityID, default: []].insert(account.kind) }
            }
        }
        return kinds.filter { $0.value == [.crypto] }.compactMap { snapshot.book.securities[$0.key] }
            .sorted { ($0.ticker, $0.id) < ($1.ticker, $1.id) }
    }

    /// The coins with days that have no price yet, from the first trade until yesterday or until all of it was sold.
    public static func needed(_ snapshot: Snapshot) -> [Request] {
        let coins = coins(snapshot)
        guard !coins.isEmpty else { return [] }
        let trades = Dictionary(grouping: snapshot.book.entries.all.filter { $0.trade != nil }, by: { $0.trade!.securityID })
        let known = Dictionary(grouping: snapshot.book.prices.all, by: \.securityID).mapValues { Set($0.map(\.date)) }
        return coins.compactMap { coin -> Request? in
            let own = trades[coin.id] ?? []
            guard let first = own.map(\.date).min(), let lastTrade = own.map(\.date).max() else { return nil }
            let isHeld = own.reduce(0) { $0 + $1.trade!.quantity } != 0
            let last = isHeld ? snapshot.today - 1 : min(lastTrade, snapshot.today - 1)
            let missing = Day.days(from: first, through: last).filter { known[coin.id]?.contains($0) != true }
            guard let start = missing.first, let end = missing.last else { return nil }
            return Request(securityID: coin.id, ticker: coin.ticker, start: start, end: end)
        }
    }

    public func fetch(_ request: Request) async throws -> [SecurityPrice] {
        guard !request.ticker.isEmpty, request.ticker.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            throw LedgerError("\(request.ticker) is not a coin's ticker, such as BTC.")
        }
        var prices: [SecurityPrice] = []
        var start = request.start
        while start <= request.end {
            let end = min(start + (PriceService.pageLength - 1), request.end)
            var url = URLComponents(string: "https://api.exchange.coinbase.com/products/\(request.ticker)-\(PriceService.currency)/candles")!
            url.queryItems = [URLQueryItem(name: "granularity", value: "86400"),
                              URLQueryItem(name: "start", value: "\(start)T00:00:00Z"), URLQueryItem(name: "end", value: "\(end)T00:00:00Z")]
            let (data, response) = try await URLSession.shared.data(from: url.url!)
            switch (response as? HTTPURLResponse)?.statusCode {
            case 200: prices += try PriceService.parse(data, for: request)
            case 404: throw LedgerError("Coinbase has no US dollar price for \(request.ticker).")
            default: throw LedgerError("The prices of \(request.ticker) could not be updated.")
            }
            start = end + 1
        }
        return prices
    }

    /// Each row is `[time, low, high, open, close, volume]`, where time is the start of the day in UTC, in seconds.
    static func parse(_ data: Data, for request: Request, now: Date = Date()) throws -> [SecurityPrice] {
        guard let rows = try? JSONSerialization.jsonObject(with: data) as? [[NSNumber]] else {
            throw LedgerError("The price service sent something unexpected.")
        }
        return rows.compactMap { row in
            guard row.count >= 5, let close = Decimal(string: row[4].stringValue, locale: Locale(identifier: "en_US_POSIX")), close > 0 else { return nil }
            let day = Day(number: row[0].intValue / 86_400)
            // A day that is not over has no closing price yet.
            guard day >= request.start, day <= request.end, now.timeIntervalSince1970 >= Double((day.number + 1) * 86_400) else { return nil }
            return SecurityPrice(securityID: request.securityID, date: day, price: close, currency: currency, isDownloaded: true)
        }
    }
}
