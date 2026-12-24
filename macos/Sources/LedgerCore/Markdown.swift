import Foundation

/// The parts of Markdown that chat answers use, split into blocks. Styles inside a line are left to `AttributedString`.
public enum MarkdownBlock: Equatable, Sendable {
    case heading(String)
    case paragraph(String)
    /// `marker` is a bullet or a number with its dot.
    case item(marker: String, level: Int, text: String)
    case table(header: [String], rows: [[String]])
    case code(String)

    public static func parse(_ text: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))) }
            paragraph = []
        }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var index = 0
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            index += 1
            if trimmed.isEmpty || isRule(trimmed) {
                flush()
            } else if trimmed.hasPrefix("```") {
                flush()
                var code: [String] = []
                while index < lines.count, !lines[index].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    code.append(lines[index])
                    index += 1
                }
                index += 1
                blocks.append(.code(code.joined(separator: "\n")))
            } else if let match = trimmed.wholeMatch(of: #/#{1,6}\s+(.+)/#) {
                flush()
                blocks.append(.heading(String(match.1)))
            } else if trimmed.hasPrefix("|"), index < lines.count, isDivider(lines[index]) {
                flush()
                index += 1
                let header = cells(trimmed)
                var rows: [[String]] = []
                while index < lines.count, lines[index].trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                    let row = cells(lines[index])
                    // Every row gets as many cells as the header has.
                    rows.append(header.indices.map { $0 < row.count ? row[$0] : "" })
                    index += 1
                }
                blocks.append(.table(header: header, rows: rows))
            } else if let match = trimmed.wholeMatch(of: #/([-*+]|\d+[.)])\s+(.+)/#) {
                flush()
                let marker = match.1.first?.isNumber == true ? match.1.dropLast() + "." : "•"
                blocks.append(.item(marker: String(marker), level: line.prefix { $0 == " " }.count / 2, text: String(match.2)))
            } else {
                paragraph.append(trimmed)
            }
        }
        flush()
        return blocks
    }

    private static func isRule(_ line: String) -> Bool { line.count >= 3 && (Set(line) == ["-"] || Set(line) == ["*"]) }

    private static func isDivider(_ line: String) -> Bool {
        let line = line.trimmingCharacters(in: .whitespaces)
        return line.contains("-") && line.contains("|") && line.allSatisfy { "|-: ".contains($0) }
    }

    private static func cells(_ line: String) -> [String] {
        var line = line.trimmingCharacters(in: .whitespaces)[...]
        if line.hasPrefix("|") { line = line.dropFirst() }
        if line.hasSuffix("|") { line = line.dropLast() }
        return line.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
    }
}
