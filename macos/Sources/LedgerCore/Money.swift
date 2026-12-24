import Foundation

public struct Currency: Hashable, Identifiable, Sendable {
    public let code: String
    public let name: String
    public let priority: Int
    public let symbol: String
    public let separator: String
    public let delimiter: String
    /// `%u` is the unit (symbol) and `%n` the number.
    public let format: String
    public let precision: Int

    public var id: String { code }

    private static let table: [String: Currency] = {
        var result: [String: Currency] = [:]
        for line in currencyTable.split(separator: "\n") {
            let f = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard f.count == 8 else { continue }
            result[f[0]] = Currency(
                code: f[0], name: f[1], priority: Int(f[2]) ?? 100, symbol: f[3],
                separator: f[4], delimiter: f[5], format: f[6], precision: Int(f[7]) ?? 2)
        }
        return result
    }()

    /// Most used first, then by name.
    public static let all: [Currency] = table.values.sorted { ($0.priority, $0.name) < ($1.priority, $1.name) }

    public static func find(_ code: String) -> Currency? { table[code.uppercased()] }

    /// "$" for USD, "CA$" for CAD, so that dollars can be told apart.
    public var displaySymbol: String { symbol == "$" && code != "USD" ? code.prefix(2) + "$" : symbol }
}

extension Decimal {
    /// Half away from zero, as PostgreSQL `numeric` and Ruby round.
    public func rounded(_ scale: Int) -> Decimal {
        var source = self
        var result = Decimal()
        NSDecimalRound(&result, &source, scale, .plain)
        return result
    }

    public var double: Double { NSDecimalNumber(decimal: self).doubleValue }

    /// Parses a plain machine number such as `-1234.5`. Rejects trailing junk, which `Decimal(string:)` accepts.
    public init?(plain text: String) {
        let body = text.hasPrefix("-") || text.hasPrefix("+") ? text.dropFirst() : text[...]
        let parts = body.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2, !body.isEmpty, body != ".",
              parts.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }),
              let value = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        self = value
    }

    /// Always `.` as the separator and no grouping, whatever the user's locale.
    public var plain: String { NSDecimalNumber(decimal: self).description(withLocale: Locale(identifier: "en_US_POSIX")) }
}

public enum MoneyFormat {
    public static func string(_ amount: Decimal, _ code: String, precision: Int? = nil) -> String {
        guard let currency = Currency.find(code) else { return amount.plain + " " + code }
        let digits = precision ?? currency.precision
        let rounded = amount.rounded(digits)
        let parts = abs(rounded).plain.split(separator: ".", omittingEmptySubsequences: false)

        // Euro amounts follow English punctuation in an English interface, as in the Rails app.
        let (separator, delimiter) = code == "EUR" ? (".", ",") : (currency.separator, currency.delimiter)

        var whole = ""
        for (offset, digit) in parts[0].reversed().enumerated() {
            if offset > 0 && offset % 3 == 0 { whole = delimiter + whole }
            whole = String(digit) + whole
        }
        var number = whole
        if digits > 0 {
            let fraction = parts.count > 1 ? String(parts[1]) : ""
            number += separator + fraction.padding(toLength: digits, withPad: "0", startingAt: 0)
        }
        let text = currency.format
            .replacingOccurrences(of: "%u", with: currency.displaySymbol)
            .replacingOccurrences(of: "%n", with: number)
        return rounded < 0 ? "-" + text : text
    }

    /// The price of one share or coin. Prices below 1 keep four significant digits, since some coins cost a tiny fraction of a cent.
    public static func price(_ price: Decimal, _ code: String) -> String {
        var digits = Currency.find(code)?.precision ?? 2
        guard price != 0, abs(price) < 1 else { return string(price, code) }
        while digits < 12, abs(price).rounded(digits) != abs(price), abs(price) * pow(10, digits) < 1000 { digits += 1 }
        return string(price, code, precision: digits)
    }
}

public struct Trend: Equatable, Sendable {
    public enum Direction: Sendable { case up, down, flat }

    public let current: Decimal
    public let previous: Decimal
    /// Growth is good for assets and bad for debts.
    public let upIsGood: Bool

    public init(current: Decimal, previous: Decimal, upIsGood: Bool = true) {
        self.current = current
        self.previous = previous
        self.upIsGood = upIsGood
    }

    public var value: Decimal { current - previous }
    public var direction: Direction { current == previous ? .flat : (current > previous ? .up : .down) }

    /// nil when unchanged, true when the change is favourable.
    public var isGood: Bool? { direction == .flat ? nil : (direction == .up) == upIsGood }

    /// Infinite when growing from zero.
    public var percent: Double {
        if previous == 0 { return current == 0 ? 0 : .infinity }
        return (value.double / previous.double * 1000).rounded() / 10
    }

    public var percentText: String { percent.isFinite ? String(format: "%.1f%%", percent) : "∞" }
}
