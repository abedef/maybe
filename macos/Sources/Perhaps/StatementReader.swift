import LedgerCore
import PDFKit
import Vision

/// Reads a statement's words from a PDF, on this Mac. Nothing is sent anywhere.
enum StatementReader {
    /// Reads and checks a statement. Scanned pages go through text recognition, whose first use can take a minute.
    static func read(_ url: URL, password: String? = nil) async throws -> Statement {
        guard let document = PDFDocument(url: url) else { throw LedgerError("The file is not a readable PDF.") }
        if document.isLocked {
            guard let password else { throw LockedPDF() }
            guard document.unlock(withPassword: password) else { throw LedgerError("That password does not open the file.") }
        }
        var words: [StatementWord] = []
        var scanned = 0
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            var found = printedWords(page, index)
            if found.isEmpty {
                found = try await scannedWords(page, index)
                if !found.isEmpty { scanned += 1 }
            }
            words += found
        }
        var statement = try StatementParser.parse(words)
        if scanned > 0 {
            statement.warnings.append("\(scanned) scanned \(scanned == 1 ? "page was" : "pages were") read by text recognition. Compare the rows with the statement.")
        }
        return statement
    }

    struct LockedPDF: LocalizedError {
        var errorDescription: String? { "This PDF has a password." }
    }

    /// The words that the PDF holds as text. `characterBounds(at:)` would be off by one character per line,
    /// and the page's own line order follows how it was drawn, so each word is looked up by itself.
    private static func printedWords(_ page: PDFPage, _ index: Int) -> [StatementWord] {
        guard let text = page.string, let pattern = try? NSRegularExpression(pattern: "\\S+") else { return [] }
        let string = text as NSString
        return pattern.matches(in: text, range: NSRange(location: 0, length: string.length)).compactMap { match in
            guard let box = page.selection(for: match.range)?.bounds(for: page), !box.isEmpty else { return nil }
            return word(string.substring(with: match.range), box, page.bounds(for: .mediaBox), index)
        }
    }

    private static func scannedWords(_ page: PDFPage, _ index: Int) async throws -> [StatementWord] {
        let frame = page.bounds(for: .mediaBox)
        guard let image = picture(of: page, frame.size) else { throw LedgerError("Page \(index + 1) could not be drawn.") }
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        // The default skips or garbles text as small as a statement's.
        request.minimumTextHeightFraction = 0
        var words: [StatementWord] = []
        for line in try await request.perform(on: image) {
            guard let candidate = line.topCandidates(1).first else { continue }
            for range in candidate.string.ranges(of: #/\S+/#) {
                guard let box = candidate.boundingBox(for: range)?.boundingBox.toImageCoordinates(frame.size, origin: .lowerLeft) else { continue }
                words.append(word(String(candidate.string[range]), box.offsetBy(dx: frame.minX, dy: frame.minY), frame, index))
            }
        }
        return words
    }

    /// Draws a page at 300 dots per inch.
    private static func picture(of page: PDFPage, _ size: CGSize) -> CGImage? {
        let scale = 300.0 / 72
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: Int((size.width * scale).rounded()), height: Int((size.height * scale).rounded()),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        context.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: context)
        return context.makeImage()
    }

    /// PDF pages count upwards from the bottom; the parser counts down from the top.
    private static func word(_ text: String, _ box: CGRect, _ frame: CGRect, _ page: Int) -> StatementWord {
        StatementWord(text, page: page, minX: box.minX - frame.minX, maxX: box.maxX - frame.minX, minY: frame.maxY - box.maxY, maxY: frame.maxY - box.minY)
    }
}
