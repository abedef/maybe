import Foundation

/// Reads the transaction files of Canadian banks without any setup. A file is recognized by its header line, or,
/// for the banks that write none, by the shape of its rows.
enum BankFormats {
    /// A bank file in the app's own terms: ISO dates and amounts where money in is positive. A value that could
    /// not be read is passed on as it was, so that the user sees and fixes it.
    struct Table: Equatable {
        struct Line: Equatable {
            var date: String
            var amount: String
            var name: String
            var notes = ""
            var account: FileAccount
            var currency = ""
            /// Not final yet. Banks list these again, often with another date, once they are.
            var isPending = false
        }
        var bank: String
        var lines: [Line]
    }

    private typealias Read = (_ row: Cells) -> Table.Line

    /// One row, by header name or by position. Asking for a cell that isn't there gives "".
    private struct Cells {
        let cells: [String]
        let names: [String: Int]
        subscript(_ position: Int) -> String { position < cells.count ? cells[position] : "" }
        subscript(_ names: String...) -> String { names.lazy.compactMap { self.names[$0] }.first.map { self[$0] } ?? "" }
    }

    static func read(_ rows: [[String]]) -> Table? { withHeader(rows) ?? withoutHeader(rows) }

    // MARK: Files with a header

    private static func withHeader(_ rows: [[String]]) -> Table? {
        // BMO writes a line or two above the header.
        for (index, row) in rows.prefix(5).enumerated() {
            let names = Dictionary(row.enumerated().map { (normalize($1), $0) }) { first, _ in first }
            func has(_ wanted: [String]) -> Bool { wanted.allSatisfy { names[$0] != nil } }
            guard let (bank, dateNames, read) = format(has) else { continue }
            let body = rows[(index + 1)...].map { Cells(cells: $0, names: names) }
            guard !body.isEmpty else { return nil }
            let dates = DateReader(body.map { row in dateNames.lazy.compactMap { names[$0] }.first.map { row[$0] } ?? "" })
            return Table(bank: bank, lines: body.map { row in
                var line = read(row)
                line.date = dates.iso(line.date)
                return line
            })
        }
        return nil
    }

    private static func normalize(_ header: String) -> String {
        header.lowercased().folding(options: .diacriticInsensitive, locale: nil).trimmingCharacters(in: CharacterSet(charactersIn: " *"))
    }

    private static func format(_ has: ([String]) -> Bool) -> (bank: String, date: [String], read: Read)? {
        if has(["account type", "account number", "transaction date", "description 1", "cad$"]) { return ("RBC", ["transaction date"], rbc) }
        if has(["first bank card", "transaction type", "date posted", "transaction amount"]) { return ("BMO", ["date posted"], bmoAccount) }
        if has(["item #", "card #", "transaction date", "transaction amount"]) { return ("BMO", ["transaction date"], bmoCard) }
        if has(["date", "description", "sub-description", "type of transaction", "amount"]) {
            let isCard = !has(["balance"])
            return ("Scotiabank", ["date"], { scotiabank($0, isCard: isCard) })
        }
        if has(["transaction", "name", "memo", "amount"]) && (has(["date"]) || has(["transaction date"])) {
            return ("Tangerine", ["transaction date", "date"], { row in
                Table.Line(date: row["transaction date", "date"], amount: plain(row["amount"]), name: text(row["name"]), notes: text(row["memo"]),
                           account: FileAccount(bank: "Tangerine"))
            })
        }
        if has(["date", "transaction details", "funds out", "funds in"]) {
            return ("Simplii", ["date"], { row in
                Table.Line(date: row["date"], amount: net(out: row["funds out"], in: row["funds in"]), name: text(row["transaction details"]),
                           account: FileAccount(bank: "Simplii"))
            })
        }
        if has(["transfer date", "description", "amount", "balance"]) {
            return ("EQ Bank", ["transfer date"], { row in
                Table.Line(date: row["transfer date"], amount: plain(row["amount"]), name: text(row["description"]), account: FileAccount(bank: "EQ Bank"))
            })
        }
        if has(["description", "type", "card holder name", "date", "time", "amount"]) {
            return ("PC Financial", ["date"], { row in
                Table.Line(date: row["date"], amount: plain(row["amount"]), name: text(row["description"]),
                           account: FileAccount(bank: "PC Financial", label: "Mastercard", kind: .creditCard))
            })
        }
        if (has(["date", "description", "category", "debit", "credit"]) || has(["date", "description", "categorie", "debit", "credit"]))
            && (has(["balance"]) || has(["solde"]) || has(["card number"]) || has(["numero de carte"])) {
            let isCard = !(has(["balance"]) || has(["solde"]))
            return ("National Bank", ["date"], { row in
                let number = FileAccount.lastFour(row["card number", "numero de carte"])
                return Table.Line(date: row["date"], amount: net(out: row["debit"], in: row["credit"]), name: text(row["description"]),
                                  account: FileAccount(bank: "National Bank", number: number, label: isCard ? "Mastercard" : nil,
                                                       kind: isCard ? .creditCard : nil))
            })
        }
        return nil
    }

    /// One file can hold every account. Purchases are negative on cards too.
    private static func rbc(_ row: Cells) -> Table.Line {
        let type = row["account type"]
        let (kind, subtype) = accountKind(type)
        let isDollars = row["cad$"].isEmpty && !row["usd$"].isEmpty
        let first = text(row["description 1"]), second = text(row["description 2"])
        var notes: [String] = []
        if !row["cheque number"].isEmpty { notes.append("Cheque \(row["cheque number"])") }
        // On a card the second description is the foreign amount or a reference; elsewhere it is often the only useful part.
        let isCard = kind == .creditCard
        if isCard && !first.isEmpty && !second.isEmpty { notes.append(second) }
        let name = isCard && !first.isEmpty ? first : [first, second].filter { !$0.isEmpty }.joined(separator: " ")
        return Table.Line(date: row["transaction date"], amount: plain(isDollars ? row["usd$"] : row["cad$"]), name: name,
                          notes: notes.joined(separator: "\n"),
                          account: FileAccount(bank: "RBC", number: FileAccount.lastFour(row["account number"]), label: type.isEmpty ? nil : type,
                                               kind: kind, subtype: subtype, currency: isDollars ? "USD" : "CAD"),
                          currency: isDollars ? "USD" : "CAD")
    }

    /// The card in the first column is the debit card, which several accounts can share, so it doesn't tell them apart.
    private static func bmoAccount(_ row: Cells) -> Table.Line {
        var name = text(row["description"])
        // Two-letter codes such as [DN] stand for the kind of transaction.
        if name.hasPrefix("["), let end = name.firstIndex(of: "]") { name = text(String(name[name.index(after: end)...])) }
        return Table.Line(date: row["date posted"], amount: directed(row["transaction amount"], row["transaction type"]) ?? plain(row["transaction amount"]),
                          name: name, account: FileAccount(bank: "BMO"))
    }

    private static func bmoCard(_ row: Cells) -> Table.Line {
        Table.Line(date: row["transaction date"], amount: negated(row["transaction amount"]), name: text(row["description"]),
                   account: FileAccount(bank: "BMO", number: FileAccount.lastFour(row["card #"]), label: "Mastercard", kind: .creditCard))
    }

    private static func scotiabank(_ row: Cells, isCard: Bool) -> Table.Line {
        let first = text(row["description"]), second = text(row["sub-description"])
        let amount = row["amount"]
        return Table.Line(date: row["date"], amount: directed(amount, row["type of transaction"]) ?? (isCard ? negated(amount) : plain(amount)),
                          name: isCard ? first : [first, second].filter { !$0.isEmpty }.joined(separator: " "), notes: isCard ? second : "",
                          account: FileAccount(bank: "Scotiabank", number: FileAccount.lastFour(row["associated card number"]), label: isCard ? "Credit Card" : nil, kind: isCard ? .creditCard : nil),
                          isPending: row["status"].lowercased() == "pending")
    }

    // MARK: Files without one

    private static func withoutHeader(_ rows: [[String]]) -> Table? {
        let sample = rows.prefix(50)
        func all(_ test: ([String]) -> Bool) -> Bool { sample.allSatisfy(test) }
        func isAmount(_ text: String) -> Bool { NumberFormat.commaDot.parse(text) != nil && !text.contains { $0.isLetter || $0 == "*" } }
        /// Exactly one of the two holds an amount.
        func isOneSided(_ out: String, _ into: String) -> Bool { out.isEmpty ? isAmount(into) : isAmount(out) && into.isEmpty }
        func table(_ bank: String, date: Int, _ read: Read) -> Table {
            let dates = DateReader(rows.map { date < $0.count ? $0[date] : "" })
            return Table(bank: bank, lines: rows.map { row in
                var line = read(Cells(cells: row, names: [:]))
                line.date = dates.iso(line.date)
                return line
            })
        }
        func isDate(_ text: String) -> Bool { DateReader.formats.contains { $0.parse(text) != nil } }

        // Desjardins doesn't quote its descriptions, so a comma in one shifts what follows.
        if all({ $0.count >= 16 && DateFormat.ymdSlash.parse($0[3]) != nil && !$0[2].isEmpty }) {
            return table("Desjardins", date: 3) { desjardinsAccount(joining($0.cells, column: 5, width: 16)) }
        }
        if all({ (13...15).contains($0.count) && DateFormat.ymdSlash.parse($0[3]) != nil && $0[1].isEmpty && $0[2].isEmpty }) {
            return table("Desjardins", date: 3) { desjardinsCard(joining($0.cells, column: 5, width: 13)) }
        }

        if all({ $0.count == 5 && isDate($0[0]) && !isAmount($0[1]) && isOneSided($0[2], $0[3]) && isAmount($0[4]) }) {
            return table("TD", date: 0) { row in
                Table.Line(date: row[0], amount: net(out: row[2], in: row[3]), name: text(row[1]), account: FileAccount(bank: "TD"))
            }
        }

        // CIBC: date, description, debit, credit, and on cards the masked number. Its descriptions aren't always
        // quoted, so a comma in one shifts what follows.
        func isCardNumber(_ text: String) -> Bool { text.contains("*") || (text.count >= 12 && text.allSatisfy { $0.isNumber || $0 == " " }) }
        let isCard = all { isCardNumber($0.last ?? "") }
        let width = isCard ? 5 : 4
        let isCIBC = all { row in
            guard row.count >= width, isCard ? isDate(row[0]) : DateFormat.ymdDash.parse(row[0]) != nil else { return false }
            let cells = joining(row, column: 1, width: width)
            return !cells[1].isEmpty && !isAmount(cells[1]) && isOneSided(cells[2], cells[3])
        }
        guard isCIBC else { return nil }
        return table("CIBC", date: 0) { row in
            let row = joining(row.cells, column: 1, width: width)
            return Table.Line(date: row[0], amount: net(out: row[2], in: row[3]), name: text(row[1]),
                              account: FileAccount(bank: "CIBC", number: isCard ? FileAccount.lastFour(String(row[4].suffix(4))) : nil,
                                                   label: isCard ? "Credit Card" : nil, kind: isCard ? .creditCard : nil))
        }
    }

    private static func joining(_ cells: [String], column: Int, width: Int) -> Cells {
        guard cells.count > width else { return Cells(cells: cells, names: [:]) }
        let extra = cells.count - width
        let joined = cells[column...(column + extra)].joined(separator: ", ")
        return Cells(cells: Array(cells[..<column]) + [joined] + Array(cells[(column + extra + 1)...]), names: [:])
    }

    /// Branch, folio, account code, date, sequence, description, cheque, withdrawal, deposit, four loan columns, one
    /// empty, balance, message.
    private static func desjardinsAccount(_ row: Cells) -> Table.Line {
        let code = row[2].uppercased()
        let folio = FileAccount.lastFour(row[1]) ?? ""
        return Table.Line(date: row[3], amount: net(out: row[7], in: row[8]), name: text(row[5]), notes: row[6].isEmpty ? "" : "Cheque \(row[6])",
                          account: FileAccount(bank: "Desjardins", number: "\(folio) \(code)".trimmingCharacters(in: .whitespaces),
                                               kind: code.hasPrefix("PR") ? .loan : .depository))
    }

    /// Card name with its last digits, two empty, date, sequence, description, five empty, purchase, payment.
    private static func desjardinsCard(_ row: Cells) -> Table.Line {
        Table.Line(date: row[3], amount: net(out: row[11], in: row[12]), name: text(row[5]),
                   account: FileAccount(bank: "Desjardins", number: row[0].contains("*") ? FileAccount.lastFour(String(row[0].suffix(4))) : nil,
                                        label: "Credit Card", kind: .creditCard))
    }

    // MARK: Values

    /// Banks pad descriptions with spaces.
    private static func text(_ value: String) -> String { value.split(whereSeparator: \.isWhitespace).joined(separator: " ") }

    private static func plain(_ amount: String) -> String { NumberFormat.commaDot.parse(amount)?.plain ?? amount }

    private static func negated(_ amount: String) -> String { NumberFormat.commaDot.parse(amount).map { (-$0).plain } ?? amount }

    /// Takes the direction from a column that says debit or credit, since the sign differs between exports.
    private static func directed(_ amount: String, _ type: String) -> String? {
        guard let value = NumberFormat.commaDot.parse(amount) else { return nil }
        switch type.lowercased() {
        case "debit", "dr": return (-abs(value)).plain
        case "credit", "cr": return abs(value).plain
        default: return nil
        }
    }

    private static func net(out: String, in into: String) -> String {
        if out.isEmpty && into.isEmpty { return "" }
        guard let paid = out.isEmpty ? 0 : NumberFormat.commaDot.parse(out) else { return out }
        guard let received = into.isEmpty ? 0 : NumberFormat.commaDot.parse(into) else { return into }
        return (abs(received) - abs(paid)).plain
    }

    private static func accountKind(_ type: String) -> (AccountKind?, subtype: String?) {
        let type = type.lowercased()
        if type.contains("saving") { return (.depository, "savings") }
        if type.contains("chequing") || type.contains("checking") { return (.depository, "checking") }
        if ["visa", "mastercard", "card"].contains(where: { type.contains($0) }) { return (.creditCard, "credit_card") }
        if ["loan", "mortgage", "line"].contains(where: { type.contains($0) }) { return (.loan, nil) }
        return (nil, nil)
    }

    /// Finds how a whole file writes its dates, because one date such as 3/4/2026 can be read two ways.
    private struct DateReader {
        static let formats: [DateFormat] = [.mdySlash, .ymdDash, .ymdSlash, .ymdCompact, .mdyDash, .dmySlash, .dmyDash]
        let format: DateFormat?

        init(_ samples: [String]) {
            let samples = samples.filter { !$0.isEmpty }
            let fitting = samples.isEmpty ? [] : DateReader.formats.filter { format in samples.allSatisfy { format.parse($0) != nil } }
            let today = Day.today
            format = fitting.first { format in samples.allSatisfy { format.parse($0)! <= today } } ?? fitting.first
        }

        func iso(_ text: String) -> String { format?.parse(text)?.description ?? text }
    }
}
