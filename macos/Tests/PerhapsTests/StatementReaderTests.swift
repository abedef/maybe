import AppKit
import LedgerCore
import PDFKit
import XCTest
@testable import Perhaps

/// Draws invented statements as PDFs and reads them back.
final class StatementReaderTests: XCTestCase {
    private typealias Piece = (x: Double, y: Double, text: String)

    private let bankStatement: [Piece] = [
        (40, 40, "Royal Bank of Canada"),
        (40, 60, "From December 13, 2024 to January 14, 2025"),
        (40, 80, "Your account number: 01234-5550199"),
        (40, 120, "Date"), (110, 120, "Description"), (310, 120, "Withdrawals ($)"), (410, 120, "Deposits ($)"), (505, 120, "Balance ($)"),
        (110, 136, "Opening balance"), (-560, 136, "1,000.00"),
        (40, 152, "16 Dec"), (110, 152, "Interac purchase - 4821"),
        (110, 164, "MAPLE GROCER"), (-375, 164, "45.50"),
        (110, 180, "Monthly fee"), (-375, 180, "10.00"), (-560, 180, "944.50"),
        (40, 196, "2 Jan"), (110, 196, "Payroll Deposit ACME WIDGETS"), (-465, 196, "1,500.00"), (-560, 196, "2,444.50"),
        (110, 212, "Closing balance"), (-560, 212, "$2,444.50"),
    ]

    /// A negative x is where the text ends. The column order is not the reading order, as in many real PDFs.
    private func draw(_ pieces: [Piece]) -> Data {
        pdf { context in
            for piece in pieces.sorted(by: { abs($0.x) < abs($1.x) }) {
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: piece.text, attributes: [.font: NSFont(name: "Helvetica", size: 9)!]))
                let x = piece.x < 0 ? -piece.x - CTLineGetTypographicBounds(line, nil, nil, nil) : piece.x
                context.textPosition = CGPoint(x: x, y: 792 - piece.y)
                CTLineDraw(line, context)
            }
        }
    }

    private func pdf(_ body: (CGContext) -> Void) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        context.beginPDFPage(nil)
        body(context)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    private func read(_ data: Data) async throws -> Statement {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try await StatementReader.read(url)
    }

    private func check(_ statement: Statement) {
        XCTAssertEqual(statement.lines.map(\.name), ["Interac purchase - 4821 MAPLE GROCER", "Monthly fee", "Payroll Deposit ACME WIDGETS"])
        XCTAssertEqual(statement.lines.map(\.amount), [Decimal(string: "45.5")!, 10, -1500])
        XCTAssertEqual(statement.lines.map(\.date), [Day(2024, 12, 16), Day(2024, 12, 16), Day(2025, 1, 2)])
        XCTAssertEqual(statement.closingBalance, Decimal(string: "2444.5")!)
    }

    func testReadsPrintedText() async throws {
        let statement = try await read(draw(bankStatement))
        check(statement)
        XCTAssertEqual(statement.warnings, [])
    }

    /// Text recognition takes about a minute the first time a new build uses it, so this runs only when asked for.
    func testReadsScans() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["PERHAPS_TEST_SCANS"] != nil, "Set PERHAPS_TEST_SCANS to run this.")
        let page = PDFDocument(data: draw(bankStatement))!.page(at: 0)!
        let context = CGContext(data: nil, width: 1700, height: 2200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: 1700, height: 2200))
        context.scaleBy(x: 200.0 / 72, y: 200.0 / 72)
        page.draw(with: .mediaBox, to: context)
        let image = context.makeImage()!
        let statement = try await read(pdf { $0.draw(image, in: CGRect(x: 0, y: 0, width: 612, height: 792)) })
        check(statement)
        XCTAssertEqual(statement.warnings.count, 1)
    }

    func testRefusesOtherFiles() async {
        do {
            _ = try await read(Data("not a PDF".utf8))
            XCTFail("Should have failed")
        } catch {}
    }
}
