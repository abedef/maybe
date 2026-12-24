import Foundation

/// A word on a page of a statement and where it stands, in points from the page's top left corner.
public struct StatementWord: Equatable, Sendable {
    public var text: String
    public var page: Int
    public var minX, maxX, minY, maxY: Double

    public init(_ text: String, page: Int, minX: Double, maxX: Double, minY: Double, maxY: Double) {
        self.text = text
        self.page = page
        self.minX = minX
        self.maxX = maxX
        self.minY = minY
        self.maxY = maxY
    }

    var height: Double { maxY - minY }
    var midY: Double { (minY + maxY) / 2 }
}

/// Reads the transactions out of a bank statement's words. It goes by position, because a PDF has no
/// columns or rows, only text at places. Knows the bank account statements of RBC, CIBC and Scotiabank, and
/// the credit card statements of RBC and CIBC.
public enum StatementParser {
    enum Bank: String, CaseIterable {
        case rbc = "RBC", cibc = "CIBC", scotiabank = "Scotiabank"

        fileprivate func isNamed(in line: Line) -> Bool {
            let text = line.text.lowercased()
            switch self {
            case .rbc: return line.has("royal", "bank") || line.has("rbc") || text.contains("rbcroyalbank")
            case .cibc: return text.contains("cibc")
            case .scotiabank: return text.contains("scotiabank") || line.has("bank", "of", "nova", "scotia")
            }
        }
    }

    public static func parse(_ words: [StatementWord]) throws -> Statement {
        let lines = self.lines(words)
        guard !lines.isEmpty else { throw LedgerError("There is no text in this file.") }
        // The first bank named is the statement's own. Others can follow, as payees.
        guard let bank = lines.lazy.compactMap({ line in Bank.allCases.first { $0.isNamed(in: line) } }).first else {
            throw LedgerError("Only statements from RBC, CIBC and Scotiabank can be read so far.")
        }
        if lines.contains(where: { BankColumns($0) != nil }) { return try bankAccount(lines, bank) }
        let isCard = switch bank {
        case .rbc: lines.contains { $0.has("activity", "description") }
        case .cibc: lines.contains { $0.has("your", "new", "charges") }
        case .scotiabank: false
        }
        if isCard { return try creditCard(lines, bank) }
        throw LedgerError(bank == .scotiabank
            ? "Only Scotiabank's bank account statements can be read so far, not its credit card statements. Import the card's CSV file instead."
            : "This \(bank.rawValue) statement has a layout that can't be read yet. Bank account and credit card statements work.")
    }

    // MARK: Lines

    struct Line {
        var words: [StatementWord]
        var page: Int { words[0].page }
        var midY: Double { words.map(\.midY).reduce(0, +) / Double(words.count) }
        var height: Double { words.map(\.height).max()! }
        var text: String { words.map(\.text).joined(separator: " ") }

        /// Where the label starts, comparing whole words without case or punctuation around them.
        func index(of label: [String], from start: Int = 0) -> Int? {
            guard words.count - start >= label.count else { return nil }
            return (start...(words.count - label.count)).first { i in
                label.indices.allSatisfy { StatementParser.plain(words[i + $0].text) == label[$0] }
            }
        }

        func has(_ label: String...) -> Bool { index(of: label) != nil }

        /// The first amount to the right of a label.
        func amount(after label: [String]) -> Decimal? {
            index(of: label).flatMap { start in
                words.indices.dropFirst(start + label.count).lazy.compactMap { index in
                    StatementParser.money(self, index).map { amount in
                        // A credit on a card can be marked with letters instead of a minus.
                        index + 1 < words.count && StatementParser.plain(words[index + 1].text) == "cr" ? -abs(amount) : amount
                    }
                }.first
            }
        }
    }

    static func plain(_ text: String) -> String {
        text.lowercased().trimmingCharacters(in: .punctuationCharacters)
    }

    /// Puts words that stand at the same height into one line, from top to bottom and left to right.
    static func lines(_ words: [StatementWord]) -> [Line] {
        var lines: [Line] = []
        for (_, words) in Dictionary(grouping: words, by: \.page).sorted(by: { $0.key < $1.key }) {
            var current: [StatementWord] = []
            func finish() {
                if !current.isEmpty { lines.append(Line(words: current.sorted { $0.minX < $1.minX })) }
                current = []
            }
            for word in words.sorted(by: { $0.midY < $1.midY }) {
                // Compares with the line's first word, so that a slightly tilted scan can't chain two lines together.
                if let first = current.first, word.midY - first.midY > min(first.height, word.height) * 0.5 { finish() }
                current.append(word)
            }
            finish()
        }
        return lines
    }

    // MARK: Amounts

    /// The amount in one word, such as "1,234.56", "$12.00", "-$5.00" or "5.00-". Whole numbers are not amounts.
    static func money(_ text: String) -> Decimal? {
        guard let match = text.wholeMatch(of: #/([-\u{2212}\u{2013}]?)\$?([-\u{2212}\u{2013}]?)((?:[0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)\.[0-9]{2})([-\u{2212}\u{2013}]?)/#) else { return nil }
        let isNegative = !match.1.isEmpty || !match.2.isEmpty || !match.4.isEmpty
        return Decimal(plain: (isNegative ? "-" : "") + match.3.replacing(",", with: ""))
    }

    /// The amount at a place in a line. Also reads a minus or a dollar sign that stands just before it as a word of its own.
    static func money(_ line: Line, _ index: Int) -> Decimal? {
        let word = line.words[index]
        guard let amount = money(word.text) else { return nil }
        var before = index - 1
        var edge = word.minX
        while before >= 0, edge - line.words[before].maxX < word.height {
            let text = line.words[before].text
            if ["-", "\u{2212}", "\u{2013}", "-$"].contains(text) { return -abs(amount) }
            guard text == "$" else { break }
            edge = line.words[before].minX
            before -= 1
        }
        return amount
    }

    // MARK: Dates

    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    private static let longMonths = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]

    static func month(_ text: String) -> Int? {
        let text = plain(text)
        return (months.firstIndex(of: text) ?? longMonths.firstIndex(of: text) ?? (text == "sept" ? 8 : nil)).map { $0 + 1 }
    }

    struct MonthDay { var month: Int, day: Int, year: Int? = nil, wordCount: Int }

    /// Reads "15 Mar", "15Mar", "MAR 15", "MAR15" or "March 15, 2025" at a place in the words.
    static func date(_ words: [StatementWord], at index: Int) -> MonthDay? {
        guard index < words.count else { return nil }
        func number(_ text: String) -> Int? { plain(text).wholeMatch(of: #/[0-9]{1,2}/#).flatMap { Int($0.output) } }
        var found: MonthDay?
        if index + 1 < words.count {
            let (a, b) = (words[index].text, words[index + 1].text)
            if let day = number(a), let month = month(b) { found = MonthDay(month: month, day: day, wordCount: 2) }
            if let month = month(a), let day = number(b) { found = MonthDay(month: month, day: day, wordCount: 2) }
        }
        if found == nil {
            let text = plain(words[index].text)
            if let match = text.wholeMatch(of: #/([0-9]{1,2})([a-z]{3,9})/#), let month = month(String(match.2)) {
                found = MonthDay(month: month, day: Int(match.1)!, wordCount: 1)
            } else if let match = text.wholeMatch(of: #/([a-z]{3,9})([0-9]{1,2})/#), let month = month(String(match.1)) {
                found = MonthDay(month: month, day: Int(match.2)!, wordCount: 1)
            }
        }
        guard var found, (1...31).contains(found.day) else { return nil }
        if index + found.wordCount < words.count, let year = Int(plain(words[index + found.wordCount].text)), (1990...2100).contains(year) {
            found.year = year
            found.wordCount += 1
        }
        return found
    }

    /// The first "<date> to <date>" on the statement. The first date often leaves out its year.
    static func period(_ lines: [Line]) throws -> DaySpan {
        for line in lines {
            for index in line.words.indices {
                guard let start = date(line.words, at: index) else { continue }
                let next = index + start.wordCount
                guard next < line.words.count, plain(line.words[next].text) == "to",
                      let end = date(line.words, at: next + 1), let year = end.year,
                      let last = Day(validYear: year, month: end.month, day: end.day) else { continue }
                let startYear = start.year ?? (start.month > end.month ? year - 1 : year)
                // No statement covers more than a quarter, but an offer printed on it can.
                if let first = Day(validYear: startYear, month: start.month, day: start.day), first <= last, last - first <= 100 { return DaySpan(first, last) }
            }
        }
        throw LedgerError("The statement's dates could not be found.")
    }

    /// Finds the year that puts a date in the period, or closest to it: a purchase can be from before the period started.
    static func day(_ date: MonthDay, in period: DaySpan) -> Day? {
        func distance(_ day: Day) -> Int { max(period.start - day, day - period.end, 0) }
        return ((period.start.year - 1)...period.end.year).compactMap { Day(validYear: $0, month: date.month, day: date.day) }
            .min { distance($0) < distance($1) }
    }

    // MARK: Bank accounts

    /// The heading and where each column stands. RBC and CIBC print "Date, Description, Withdrawals ($), Deposits ($),
    /// Balance ($)", Scotiabank "Date, Transactions, Amounts withdrawn ($), Amounts deposited ($), Balance ($)".
    struct BankColumns {
        var description: Double
        var withdrawals, deposits, balance: ClosedRange<Double>

        init?(_ line: Line) {
            func find(_ name: String) -> Int? { line.words.firstIndex { StatementParser.plain($0.text).hasPrefix(name) } }
            func column(_ name: String) -> Int? {
                find(name).map { $0 > 0 && StatementParser.plain(line.words[$0 - 1].text) == "amounts" ? $0 - 1 : $0 }
            }
            guard find("date") != nil, let text = find("description") ?? find("transactions"), let out = column("withdraw"), let into = column("deposit"),
                  let total = find("balance"), text < out, out < into, into < total else { return nil }
            func span(_ from: Int, _ to: Int) -> ClosedRange<Double> { line.words[from].minX...line.words[to - 1].maxX }
            description = line.words[text].minX
            withdrawals = span(out, into)
            deposits = span(into, total)
            // The heading ends with a "($)" of its own, which may or may not touch the word.
            balance = line.words[total].minX...line.words[min(total + 1, line.words.count - 1)].maxX
        }
    }

    /// How far apart two stretches of a line are; zero when they overlap.
    private static func gap(_ word: StatementWord, _ column: ClosedRange<Double>) -> Double {
        max(column.lowerBound - word.maxX, word.minX - column.upperBound, 0)
    }

    private static func bankAccount(_ lines: [Line], _ bank: Bank) throws -> Statement {
        struct Row {
            var date: MonthDay?
            var text: [String] = []
            var withdrawal, deposit, balance: Decimal?
            var hasAmount: Bool { withdrawal != nil || deposit != nil || balance != nil }
            var line: Line
            /// Rows that state a balance and are not transactions, even if totals stand beside it.
            func says(_ first: String, _ second: String) -> Bool { text.count >= 2 && StatementParser.plain(text[0]) == first && StatementParser.plain(text[1]) == second }
            var isOpening: Bool { says("opening", "balance") }
            var isClosing: Bool { says("closing", "balance") }
            var isForward: Bool { says("balance", "forward") }
            var isMove: Bool { (withdrawal != nil || deposit != nil) && !isOpening && !isClosing && !isForward }
        }
        let period = try self.period(lines)

        // Only lines under a heading are rows, up to the end of the page or the closing balance.
        var rows: [Row] = []
        var columns: BankColumns?
        var page = -1
        reading: for line in lines {
            if line.page != page { (page, columns) = (line.page, nil) }
            if let heading = BankColumns(line) { columns = heading; continue }
            guard let columns else { continue }
            var row = Row(line: line)
            let slack = line.height
            for (index, word) in line.words.enumerated() {
                if let amount = money(line, index), word.maxX > columns.withdrawals.lowerBound {
                    let gaps = [gap(word, columns.withdrawals), gap(word, columns.deposits), gap(word, columns.balance)]
                    switch gaps.firstIndex(of: gaps.min()!)! {
                    case 0: row.withdrawal = amount
                    case 1: row.deposit = amount
                    default: row.balance = amount
                    }
                } else if word.minX >= columns.description - slack, !(["-", "$", "\u{2212}", "\u{2013}"].contains(word.text) && word.minX > columns.withdrawals.lowerBound) {
                    row.text.append(word.text)
                }
            }
            if line.words[0].minX < columns.description - slack { row.date = date(line.words, at: 0) }
            rows.append(row)
            if row.balance != nil, row.isClosing { break reading }
        }

        // A transaction can take several lines, with its amount on the first or the last one. Every dated line starts
        // a transaction, so a dated line without an amount means that the amounts are on the last lines.
        let amountIsLast = rows.contains { $0.date != nil && !$0.hasAmount }
        var opening: Decimal?
        var closing: Decimal?
        var running: Decimal?
        var current: Day?
        var pending: [String] = []
        var found: [Statement.Line] = []
        var mismatches: [String] = []
        var previous: Line?
        for row in rows {
            if previous?.page != row.line.page { pending = [] }
            defer { previous = row.line }
            if let date = row.date {
                guard let day = self.day(date, in: period) else { throw LedgerError("The date on \"\(row.line.text)\" does not exist.") }
                current = day
                pending = []
            }
            if row.isMove {
                guard let day = current else { throw LedgerError("A transaction has no date: \"\(row.line.text)\".") }
                let amount = (row.withdrawal ?? 0) - (row.deposit ?? 0)
                found.append(Statement.Line(date: day, amount: amount, name: (pending + row.text).joined(separator: " ")))
                pending = []
                running = running.map { $0 - amount }
            } else if row.isOpening, let balance = row.balance {
                if opening == nil { (opening, running) = (balance, balance) }
                pending = []
                continue
            } else if row.isClosing, let balance = row.balance {
                closing = balance
            } else if row.isForward {
                pending = []
            } else if amountIsLast {
                pending += row.text
            } else if let above = previous, above.page == row.line.page, row.line.midY - above.midY < row.line.height * 2, !found.isEmpty, !row.text.isEmpty {
                found[found.count - 1].name += " " + row.text.joined(separator: " ")
            }
            // The balance is printed once a day. Checking each one shows where a misread is.
            if let printed = row.balance {
                if let running, running != printed, let current {
                    mismatches.append("The balance on \(current) should be \(shown(printed)), but the rows give \(shown(running)).")
                }
                running = printed
            }
        }

        var warnings = Array(mismatches.prefix(3))
        if mismatches.count > 3 { warnings.append("\(mismatches.count - 3) more balances differ from the rows.") }

        func summary(_ label: [String]) -> Decimal? { lines.lazy.compactMap { $0.amount(after: label) }.first }
        opening = opening ?? summary(["opening", "balance"])
        closing = closing ?? summary(["closing", "balance"])
        var number: String?
        for line in lines where number == nil {
            if let index = line.index(of: ["account", "number"]) { number = lastDigits(line.words.dropFirst(index + 2), line.height) }
        }
        return check(period, Statement(bank: bank.rawValue, accountNumber: number, accountKind: .depository, currency: currency(lines),
                         openingBalance: opening, openingDate: period.start, closingBalance: closing, closingDate: period.end,
                         lines: found, warnings: warnings))
    }

    // MARK: Credit cards

    private static func creditCard(_ lines: [Line], _ bank: Bank) throws -> Statement {
        let period = try self.period(lines)
        var found: [Statement.Line] = []
        var column: ClosedRange<Double>?
        /// Where CIBC's own category starts, between the description and the amount.
        var category: Double?
        // CIBC prints payments without a sign, in a section of their own.
        var isPayments = false
        var page = -1
        var lastRow: Line?
        for line in lines {
            if line.page != page {
                page = line.page
                // Left and right pages can have different margins, so a heading counts only for its own page.
                if bank == .cibc { (column, category) = (nil, nil) }
            }
            if bank == .cibc {
                func starts(_ heading: String...) -> Bool { line.index(of: heading) == 0 }
                if starts("your", "payments") { isPayments = true }
                if starts("your", "new", "charges") || starts("your", "interest") || starts("your", "installment") { isPayments = false }
                if let start = line.index(of: ["description"]), let amount = line.words.indices.last(where: { plain(line.words[$0].text).hasPrefix("amount") }), amount > start {
                    column = line.words[amount].minX...line.words.last!.maxX
                    category = line.index(of: ["spend"], from: start).map { line.words[$0].minX }
                    continue
                }
            } else if let start = line.index(of: ["activity", "description"]) {
                column = line.index(of: ["amount"], from: start).map { line.words[$0].minX...line.words[min($0 + 1, line.words.count - 1)].maxX }
                lastRow = nil
                continue
            }
            // A row starts with two dates: of the transaction and of its posting. A summary stands beside the rows
            // on the first page, so a row need not start or end where its line does.
            let start = line.words.indices.first { index in
                guard let first = date(line.words, at: index) else { return false }
                return first.year == nil && date(line.words, at: index + first.wordCount) != nil
            }
            if let start, let first = date(line.words, at: start), let second = date(line.words, at: start + first.wordCount) {
                let text = start + first.wordCount + second.wordCount
                let amounts = (text..<line.words.count).filter { money(line, $0) != nil }
                let place = column.map { column in amounts.min { gap(line.words[$0], column) < gap(line.words[$1], column) } } ?? (bank == .cibc ? amounts.last : amounts.first)
                guard let place, place > text, let day = self.day(first, in: period) else { continue }
                var name = line.words[text..<place].filter { word in category.map { word.minX < $0 - 2 } ?? true }.map(\.text)
                // CIBC marks purchases that earn extra points.
                if bank == .cibc, name.count > 1, ["Q", "\u{DD}"].contains(name[0]) { name.removeFirst() }
                while let last = name.last, ["-", "$", "-$", "\u{2212}", "\u{2013}"].contains(last) { name.removeLast() }
                let amount = money(line, place)!
                found.append(Statement.Line(date: day, amount: isPayments ? -abs(amount) : amount, name: name.joined(separator: " ")))
                lastRow = line
            } else if let row = lastRow, row.page == line.page, line.midY - row.midY < line.height * 5,
                      let index = line.words.firstIndex(where: { plain($0.text) == "foreign" }), index + 1 < line.words.count,
                      plain(line.words[index + 1].text).hasPrefix("currency") {
                let end = column.map { $0.upperBound } ?? .infinity
                found[found.count - 1].notes = line.words[index...].filter { $0.minX < end }.map(\.text).joined(separator: " ")
                lastRow = nil
            }
        }

        func summary(_ labels: [String]...) -> Decimal? {
            labels.lazy.compactMap { label in lines.lazy.compactMap { $0.amount(after: label) }.first }.first
        }
        let opening = summary(["previous", "statement", "balance"], ["previous", "account", "balance"], ["previous", "balance"])
        let closing = summary(["total", "account", "balance"], bank == .cibc ? ["total", "balance"] : ["new", "balance"], ["credit", "balance"])
        var number: String?
        for line in lines where number == nil {
            if let match = line.text.firstMatch(of: #/[0-9]{4} ?[0-9*xX]{2}[*xX]{2} ?[*xX]{4} ?([0-9]{4})/#) { number = String(match.1) }
        }
        return check(period, Statement(bank: bank.rawValue, accountNumber: number, accountKind: .creditCard, currency: currency(lines),
                         openingBalance: opening, openingDate: period.start, closingBalance: closing, closingDate: period.end,
                         lines: found))
    }

    // MARK: Shared

    /// An amount the way statements print it. Every account read here is in Canadian or US dollars.
    private static func shown(_ amount: Decimal) -> String { MoneyFormat.string(amount, "USD") }

    /// Says what is wrong when the rows don't lead from the opening balance to the closing one.
    private static func check(_ period: DaySpan, _ statement: Statement) -> Statement {
        var statement = statement
        // A card statement can have purchases from weeks before its period, but nothing from after it.
        if statement.lines.contains(where: { $0.date > period.end || $0.date < period.start - 100 }) {
            statement.warnings.append("Some dates are outside the statement's period, \(period.start) to \(period.end). Check them.")
        }
        guard let opening = statement.openingBalance, let closing = statement.closingBalance, let change = statement.change else {
            statement.warnings.append("The opening or closing balance could not be found, so the rows could not be checked. Compare them with the statement.")
            return statement
        }
        if !statement.addsUp {
            statement.warnings.append("The rows don't add up. The balance went from \(shown(opening)) to \(shown(closing)), a change of \(shown(closing - opening)), but the rows add up to \(shown(change)). A row may be missing or misread.")
        }
        return statement
    }

    /// The end of an account number that can be split into words. Whatever stands further away is something else.
    private static func lastDigits(_ words: ArraySlice<StatementWord>, _ height: Double) -> String? {
        var digits = ""
        var edge: Double?
        for word in words {
            if let edge, word.minX - edge > height { break }
            guard word.text.allSatisfy({ $0.isNumber || $0 == "-" || $0 == ":" }) else { break }
            digits += word.text.filter(\.isNumber)
            if !digits.isEmpty { edge = word.maxX }
        }
        return digits.count >= 4 ? String(digits.suffix(4)) : nil
    }

    /// The banks name the currency only on their US dollar accounts and cards. The name is on the first page; the fine print
    /// on later pages can mention US dollar cards on any statement.
    private static func currency(_ lines: [Line]) -> String {
        let isUS = lines.prefix { $0.page == lines[0].page }.contains { line in
            line.has("u.s", "personal") || line.has("us", "personal")
                || (line.has("u.s", "dollar") || line.has("us", "dollar") || line.has("us$")) && (line.has("account") || line.has("visa"))
        }
        return isUS ? "USD" : "CAD"
    }
}

extension Statement {
    /// How much the rows move the balance: a purchase raises what is owed on a card and lowers a bank account.
    var change: Decimal? {
        accountKind.map { kind in lines.reduce(0) { $0 + $1.amount } * (kind.classification == .liability ? 1 : -1) }
    }

    /// Whether the rows lead from the opening balance to the closing one.
    public var addsUp: Bool {
        guard let openingBalance, let closingBalance, let change else { return false }
        return closingBalance - openingBalance == change
    }
}
