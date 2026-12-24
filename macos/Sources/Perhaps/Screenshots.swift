import AppKit
import LedgerCore
import ScreenCaptureKit
import SwiftUI

/// Draws the app's own windows, filled with demo data, into PNG files and quits. Set
/// PERHAPS_SCREENSHOTS to a folder to use it. It needs no screen recording permission.
@MainActor
enum Screenshots {
    static let requestedFolder: URL? = ProcessInfo.processInfo.environment["PERHAPS_SCREENSHOTS"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    static var model: AppModel?

    static func run(into folder: URL) {
        Task {
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try await capture(folder)
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("Screenshots failed: \(error)\n".utf8))
                exit(1)
            }
        }
    }

    /// A made-up RBC file that overlaps with the demo ledger.
    private static func sampleImport(_ book: Book) throws -> ImportDraft {
        let account = book.sortedAccounts.first { $0.kind == .depository }
        let known = book.entries.all.filter { $0.accountID == account?.id && $0.transaction != nil }.sorted { ($0.date, $0.id) > ($1.date, $1.id) }.prefix(3)
        func line(_ day: Day, _ name: String, _ amount: Decimal) -> String {
            let c = day.components
            return "Chequing,00000-0001234,\(c.month)/\(c.day)/\(c.year),,\"\(name)\",,,\(amount.plain),"
        }
        let lines = ["Account Type,Account Number,Transaction Date,Cheque Number,Description 1,Description 2,CAD$,USD$"]
            + known.map { line($0.date, $0.name, -$0.amount) } + [line(.today - 1, "CORNER CAFE", -4), line(.today, "BOOK SHOP", -28)]
        var draft = try ImportDraft(kind: .transactions, fileName: "sample.csv", text: lines.joined(separator: "\n"), book: book)
        for key in draft.accountKeys { draft.accountTargets[key] = account.map { .existing($0.id) } }
        draft.findDuplicates(in: book)
        return draft
    }

    private static func capture(_ folder: URL) async throws {
        try await settle()
        guard let model, let book = model.snapshot?.book, let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }) else {
            throw LedgerError("The main window did not open.")
        }
        // Keeps a resting pointer from adding chart tooltips to the pictures.
        window.ignoresMouseEvents = true
        window.setContentSize(NSSize(width: 1240, height: 820))
        func accountID(_ kind: AccountKind) -> String? { book.sortedAccounts.first { $0.kind == kind }?.id }
        func snap(_ name: String, _ target: NSWindow? = nil) async throws {
            try await settle()
            try await save(target ?? window, folder.appending(path: name + ".png"))
        }

        for (suffix, appearance) in [("", NSAppearance.Name.aqua), ("-dark", .darkAqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            for (name, section) in [("dashboard", SidebarItem.dashboard), ("transactions", .transactions), ("budgets", .budgets), ("rules", .rules)] {
                model.section = section
                try await snap(name + suffix)
            }
            for kind in [AccountKind.depository, .investment, .property, .creditCard, .loan] {
                guard let id = accountID(kind) else { continue }
                model.section = .account(id)
                try await snap("account-\(kind.rawValue.lowercased())" + suffix)
            }
        }
        NSApp.appearance = NSAppearance(named: .aqua)
        model.section = .chat
        model.chat.showSample(nil)
        try await snap("chat-consent")
        model.chat.showSample(sampleChat)
        try await snap("chat")
        model.chat.showSampleRequest { $0.balanceSheet() }
        try await snap("chat-permission")
        model.chat.showSample(sampleChat)
        model.chat.showSampleRequest {
            var query = Lookup.TransactionQuery()
            query.minimumAmount = 700
            query.start = (Day.today - 45).description
            return $0.transactions(query)
        }
        try await snap("chat-permission-rows")
        model.chat.showSample(sampleChat)
        model.chat.select(nil)
        try await snap("chat-new")
        let sheets: [(String, Sheet)] = [("new-account", .newAccount), ("new-transaction", .newTransaction(accountID: nil)),
                                         ("edit-rule", .rule(book.sortedRules.first?.id)), ("import", .importFile(accountID: nil)),
                                         ("update-balance", .balance(accountID: accountID(.depository) ?? "", entryID: nil))]
        for (name, sheet) in sheets {
            model.sheet = sheet
            try await snap(name)
            model.sheet = nil
            try await settle()
        }
        let importing = NSWindow(contentViewController: NSHostingController(rootView: ImportView(snapshot: Snapshot(book: book), sample: try sampleImport(book)).environment(model)))
        importing.isReleasedWhenClosed = false
        importing.makeKeyAndOrderFront(nil)
        try await snap("import-rows", importing)
        importing.close()
        if let account = book.sortedAccounts.first(where: { $0.kind == .investment }), let snapshot = model.snapshot,
           let holding = snapshot.currentHoldings(account.id).first, let security = book.securities[holding.securityID],
           let trade = snapshot.trades(accountID: account.id, securityID: security.id).first,
           let balance = snapshot.balance(accountID: account.id, on: trade.date),
           let spending = snapshot.search(TransactionFilter()).entries.first(where: { $0.transaction?.kind == .standard }) {
            let several = Set(snapshot.search(TransactionFilter()).entries.prefix(3).map(\.id))
            let pieces: [(String, NSSize, AnyView)] = [
                ("holding-trades", NSSize(width: 600, height: 440), AnyView(HoldingTrades(snapshot: snapshot, account: account, security: security) { _ in })),
                ("day-balance", NSSize(width: 300, height: 200), AnyView(DayBalanceDetail(balance: balance, account: account))),
                ("inspector-trade", NSSize(width: 320, height: 640), AnyView(SelectionInspector(snapshot: snapshot, ids: [trade.id]))),
                ("inspector-transaction", NSSize(width: 320, height: 860), AnyView(SelectionInspector(snapshot: snapshot, ids: [spending.id]))),
                ("inspector-bulk", NSSize(width: 320, height: 640), AnyView(SelectionInspector(snapshot: snapshot, ids: several))),
            ]
            for (name, size, view) in pieces {
                let piece = NSWindow(contentViewController: NSHostingController(rootView: view.environment(model).frame(width: size.width, height: size.height)))
                piece.title = name
                piece.isReleasedWhenClosed = false
                piece.makeKeyAndOrderFront(nil)
                try await snap(name, piece)
                piece.close()
            }
        }
        // A month without a budget, and the filters above the list.
        model.section = .budgets
        model.perform("Remove Budget") { $0.budgets = Table() }
        try await snap("budget-not-set-up")
        model.filter.types = [.expense]
        model.filter.start = Day.today.startOfMonth
        model.section = .transactions
        try await snap("transactions-filtered")
        for (name, tab) in [("settings-general", SettingsView.Tab.general), ("settings-categories", .categories), ("settings-rates", .rates), ("settings-claude", .claude), ("settings-icloud", .cloud), ("settings-data", .data)] {
            // The real Settings scene shows these tabs in the toolbar; a plain window needs room above them.
            let settings = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(tab: tab).environment(model).padding(.top, 12)))
            settings.title = "Settings"
            settings.isReleasedWhenClosed = false
            settings.makeKeyAndOrderFront(nil)
            try await snap(name, settings)
            settings.close()
        }
        let welcome = NSWindow(contentViewController: NSHostingController(rootView: WelcomeView().environment(model).frame(width: 900, height: 600)))
        welcome.title = "Perhaps"
        welcome.isReleasedWhenClosed = false
        welcome.makeKeyAndOrderFront(nil)
        try await snap("welcome", welcome)
    }

    private static let sampleChat = Chat(title: "Where did my money go this month?", messages: [
        ChatMessage(role: .user, text: "Where did my money go this month?"),
        ChatMessage(role: .assistant, text: """
            You spent **$3,120.00**, about 8% more than in a usual month.

            | Category | Spent | Share |
            | --- | --- | --- |
            | Rent & Utilities | $1,850.00 | 59.3% |
            | Food & Drink | $640.00 | 20.5% |
            | Shopping | $630.00 | 20.2% |

            - **Food & Drink** is the one that grew.
            - Rent is unchanged.

            Do you want to see which restaurants made up the difference?
            """),
    ])

    private static func settle() async throws { try await Task.sleep(for: .milliseconds(1200)) }

    /// Only a real capture includes the glass sidebar and toolbar. Capturing the app's own windows needs no permission.
    private static func save(_ window: NSWindow, _ url: URL) async throws {
        let content = try await SCShareableContent.currentProcess
        guard let target = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) else {
            throw LedgerError("Could not find the window for \(url.lastPathComponent).")
        }
        let configuration = SCStreamConfiguration()
        configuration.width = Int(window.frame.width * 2)
        configuration.height = Int(window.frame.height * 2)
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        // A sheet is a window of its own on top of the main one.
        configuration.includeChildWindows = true
        let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: target), configuration: configuration)
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw LedgerError("Could not write \(url.lastPathComponent).")
        }
        try png.write(to: url)
    }
}
