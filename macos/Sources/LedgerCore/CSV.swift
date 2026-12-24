import Foundation

public enum CSV {
    /// Parses CSV text into rows of trimmed fields. Quotes inside unquoted fields are kept as they are,
    /// since bank exports are often sloppy. Blank lines are skipped.
    public static func parse(_ text: String, separator: Character = ",") -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var wasQuoted = false

        func endField() {
            row.append(field.trimmingCharacters(in: .whitespacesAndNewlines))
            field = ""
            wasQuoted = false
        }
        func endRow() {
            endField()
            if row.count > 1 || row[0] != "" { rows.append(row) }
            row = []
        }

        // "\r\n" is a single Character in Swift, and so is matched by isNewline.
        let characters = Array(text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text)
        var index = 0
        while index < characters.count {
            let c = characters[index]
            if quoted {
                if c == "\"" {
                    if index + 1 < characters.count, characters[index + 1] == "\"" {
                        field.append("\"")
                        index += 1
                    } else {
                        quoted = false
                    }
                } else {
                    field.append(c)
                }
            } else if c == "\"" && !wasQuoted && field.allSatisfy(\.isWhitespace) {
                field = ""
                quoted = true
                wasQuoted = true
            } else if c == separator {
                endField()
            } else if c.isNewline {
                endRow()
            } else {
                field.append(c)
            }
            index += 1
        }
        if !field.isEmpty || !row.isEmpty { endRow() }
        return rows
    }

    public static func write(_ rows: [[String]]) -> String {
        rows.map { $0.map(escape).joined(separator: ",") }.joined(separator: "\n") + "\n"
    }

    private static func escape(_ field: String) -> String {
        guard field.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) || field.first == " " || field.last == " " else { return field }
        return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

/// How an import file writes dates.
public enum DateFormat: String, CaseIterable, Identifiable, Sendable {
    case mdySlash = "MM/DD/YYYY"
    case dmySlash = "DD/MM/YYYY"
    case ymdDash = "YYYY-MM-DD"
    case mdyDash = "MM-DD-YYYY"
    case dmyDash = "DD-MM-YYYY"
    case dmyDot = "DD.MM.YYYY"
    case ymdSlash = "YYYY/MM/DD"
    case ymdDot = "YYYY.MM.DD"
    case ymdCompact = "YYYYMMDD"

    public var id: String { rawValue }

    /// Accepts one-digit days and months. A time after the date is not accepted.
    public func parse(_ text: String) -> Day? {
        if self == .ymdCompact {
            let digits = text.trimmingCharacters(in: .whitespaces)
            guard digits.count == 8, digits.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(digits) else { return nil }
            return Day(validYear: number / 10_000, month: number / 100 % 100, day: number % 100)
        }
        let separator = rawValue.first { !$0.isLetter }!
        let names = rawValue.split(separator: separator)
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: separator, omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var year = 0, month = 0, day = 0
        for (name, part) in zip(names, parts) {
            guard part.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(part) else { return nil }
            switch name {
            case "YYYY":
                guard part.count == 4 else { return nil }
                year = number
            case "MM": month = number
            default: day = number
            }
        }
        return Day(validYear: year, month: month, day: day)
    }

    /// The first format that reads every sample.
    public static func detect(_ samples: [String]) -> DateFormat? {
        let samples = samples.filter { !$0.isEmpty }
        return samples.isEmpty ? nil : allCases.first { format in samples.allSatisfy { format.parse($0) != nil } }
    }
}

/// How an import file punctuates numbers.
public enum NumberFormat: String, CaseIterable, Identifiable, Sendable {
    case commaDot = "1,234.56"
    case dotComma = "1.234,56"
    case spaceComma = "1 234,56"
    case comma = "1,234"

    public var id: String { rawValue }

    /// Ignores currency symbols. Parentheses mean a negative amount, as in accounting exports.
    public func parse(_ text: String) -> Decimal? {
        let (separator, delimiter): (Character?, Character) = switch self {
        case .commaDot: (".", ",")
        case .dotComma: (",", ".")
        case .spaceComma: (",", " ")
        case .comma: (nil, ",")
        }
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let isParenthesized = trimmed.hasPrefix("(") && trimmed.hasSuffix(")")
        var cleaned = isParenthesized ? "-" : ""
        for c in trimmed {
            if c == delimiter { continue }
            if self == .comma && c == "." { return nil }
            if c == separator { cleaned.append(".") } else if c == "-" || c == "\u{2212}" { cleaned.append("-") } else if c.isASCII && c.isNumber { cleaned.append(c) }
        }
        return Decimal(plain: cleaned)
    }
}
