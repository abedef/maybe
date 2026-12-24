import Foundation

/// Fast lookup of exchange rates. Weekends and holidays have no published rate, so a day without
/// one uses the most recent earlier rate, or failing that the first later one.
public struct RateTable: Equatable, Sendable {
    private struct Pair: Hashable, Sendable { let from: String, to: String }
    private struct Point: Equatable, Sendable { let day: Day, rate: Decimal }

    private var series: [Pair: [Point]] = [:]

    public init(_ rates: some Sequence<ExchangeRate> = []) {
        for rate in rates where rate.rate > 0 {
            series[Pair(from: rate.from, to: rate.to), default: []].append(Point(day: rate.date, rate: rate.rate))
        }
        for key in Array(series.keys) { series[key]?.sort { $0.day < $1.day } }
    }

    public func rate(from: String, to: String, on day: Day) -> Decimal? {
        if from == to { return 1 }
        if let direct = lookup(Pair(from: from, to: to), day) { return direct }
        return lookup(Pair(from: to, to: from), day).map { 1 / $0 }
    }

    private func lookup(_ pair: Pair, _ day: Day) -> Decimal? {
        guard let points = series[pair], !points.isEmpty else { return nil }
        var low = 0, high = points.count
        while low < high {
            let mid = (low + high) / 2
            if points[mid].day <= day { low = mid + 1 } else { high = mid }
        }
        return points[max(low - 1, 0)].rate
    }

    /// Falls back to 1:1 when no rate is known. `Snapshot.missingRates` lists such pairs so the app can warn.
    public func convert(_ amount: Decimal, from: String, to: String, on day: Day) -> Decimal {
        from == to ? amount : amount * (rate(from: from, to: to, on: day) ?? 1)
    }
}
