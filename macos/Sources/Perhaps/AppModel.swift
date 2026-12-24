import AppKit
import LedgerCore
import Observation
import SwiftUI

enum SidebarItem: Hashable {
    case dashboard, transactions, budgets, rules, chat
    case account(String)
}

enum Sheet: Identifiable, Hashable {
    case newAccount
    case editAccount(String)
    case newTransaction(accountID: String?)
    case newTrade(accountID: String)
    case balance(accountID: String, entryID: String?)
    case rule(String?)
    /// The account fills in what the file doesn't say.
    case importFile(accountID: String?)

    var id: Self { self }
}

/// Holds the open book. Every change goes through `perform`, which saves before it shows anything.
@MainActor @Observable
final class AppModel {
    private(set) var snapshot: Snapshot?
    var section: SidebarItem? = .dashboard
    var sheet: Sheet?
    var filter = TransactionFilter()
    /// Prefills the next new rule.
    var ruleDraft: Rule?
    var errorMessage: String?
    private(set) var isUpdatingRates = false
    private(set) var rateProblem: String?
    private(set) var priceProblem: String?

    @ObservationIgnored var undoManager: UndoManager?
    @ObservationIgnored private let store: Store?
    @ObservationIgnored private(set) lazy var chat = ChatModel(store: store) { [weak self] in self?.snapshot }
    /// Requests already answered, so that a coin with gaps is not asked about after every edit.
    @ObservationIgnored private var answeredPriceRequests: Set<PriceService.Request> = []
    @ObservationIgnored private var dayObserver: NSObjectProtocol?
    /// nil when the app runs without a file, as for screenshots.
    private(set) var cloud: CloudSync?

    init(store: Store?, book: Book?) {
        self.store = store
        snapshot = book.map { Snapshot(book: $0) }
        dayObserver = NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let book = self.snapshot?.book else { return }
                self.snapshot = Snapshot(book: book)
                self.updateRates()
            }
        }
    }

    static let folder: URL = {
        if let path = ProcessInfo.processInfo.environment["PERHAPS_FOLDER"] { return URL(fileURLWithPath: path, isDirectory: true) }
        return URL.applicationSupportDirectory.appending(path: "Perhaps", directoryHint: .isDirectory)
    }()

    /// The model of the running app, for its windows and for the actions in Shortcuts.swift.
    static let shared = launch()

    private static func launch() -> AppModel {
        if Screenshots.requestedFolder != nil {
            let model = AppModel(store: nil, book: try? DemoData.book())
            Screenshots.model = model
            return model
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let store = try Store(path: folder.appending(path: "Ledger.sqlite").path(percentEncoded: false))
            let model = AppModel(store: store, book: try store.load())
            model.cloud = CloudSync(file: try SyncFile(path: folder.appending(path: "Sync.sqlite").path(percentEncoded: false)), model: model)
            model.cloud?.resume()
            model.updateRates()
            return model
        } catch {
            // Running on without a file would lose whatever the user enters.
            let alert = NSAlert()
            alert.alertStyle = .critical
            alert.messageText = "Your ledger could not be opened."
            alert.informativeText = "\(error.localizedDescription)\n\nThe file is in \(folder.path(percentEncoded: false)). It has not been changed."
            alert.addButton(withTitle: "Quit")
            alert.runModal()
            exit(1)
        }
    }

    var hasAccounts: Bool { !(snapshot?.book.accounts.isEmpty ?? true) }

    var selectedAccountID: String? {
        if case .account(let id)? = section { return id } else { return nil }
    }

    /// Opens a new rule that would do to similar transactions what was done to this one.
    func draftRule(from entry: Entry) {
        let actions = (entry.transaction?.categoryID).map { [Rule.Action(kind: .setCategory, value: $0)] } ?? []
        ruleDraft = Rule(name: entry.name, groups: [.init(conditions: [.init(field: .name, op: .contains, value: entry.name)])], actions: actions)
        sheet = .rule(nil)
    }

    // MARK: Changing the book

    /// Applies a change, saves it and makes it undoable. Returns false, with an alert, if it could not.
    @discardableResult
    func perform(_ name: String, _ change: (inout Book) throws -> Void) -> Bool {
        guard snapshot != nil else { return false }
        do {
            try self.change(name, change)
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    /// The same, for callers that report the error themselves.
    func change(_ name: String, _ change: (inout Book) throws -> Void) throws {
        guard let old = snapshot?.book else { throw LedgerError("Set up your ledger first.") }
        if let reason = cloud?.reasonNotToEdit { throw LedgerError(reason) }
        var book = old
        try change(&book)
        guard book != old else { return }
        try replace(old, with: book)
        registerUndo(name, old: old)
    }

    private func replace(_ old: Book?, with book: Book, fromCloud: Bool = false) throws {
        try store?.save(book, replacing: old)
        snapshot = Snapshot(book: book, previous: snapshot)
        if !fromCloud, let old { cloud?.bookChanged(from: old, to: book) }
        if let id = selectedAccountID, book.accounts[id] == nil { section = .dashboard }
    }

    private func registerUndo(_ name: String, old: Book) {
        undoManager?.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated {
                guard let current = model.snapshot?.book else { return }
                // Fetched prices and rates are not the user's doing, so undo leaves them in place.
                var restored = old
                restored.rates = current.rates
                for price in current.prices.all where price.isDownloaded && restored.prices[price.id] == nil && restored.securities[price.securityID] != nil {
                    restored.prices.put(price)
                }
                do {
                    try model.replace(current, with: restored)
                    model.registerUndo(name, old: current)
                } catch {
                    model.errorMessage = error.localizedDescription
                }
            }
        }
        undoManager?.setActionName(name)
    }

    /// Shows what came in from iCloud. Undo would take other people's changes back too, so it starts over.
    func replaceFromCloud(with book: Book) throws {
        try replace(snapshot?.book, with: book, fromCloud: true)
        undoManager?.removeAllActions()
    }

    /// Keeps a copy of the ledger next to it, before another one takes its place.
    func keepCopy() throws {
        guard let store, snapshot != nil else { return }
        let time = Date().formatted(.iso8601.year().month().day().dateSeparator(.dash).time(includingFractionalSeconds: false).timeSeparator(.omitted))
        try store.backUp(to: AppModel.folder.appending(path: "Before iCloud \(time).sqlite").path(percentEncoded: false))
    }

    /// Replaces everything: first launch, demo data, or data brought over from Maybe.
    @discardableResult
    func open(_ book: Book) -> Bool {
        do {
            guard cloud?.isOn != true else { throw LedgerError("This ledger is in iCloud. Turn off iCloud in Settings before replacing it.") }
            try replace(snapshot?.book, with: book)
            undoManager?.removeAllActions()
            answeredPriceRequests = []
            section = .dashboard
            filter = TransactionFilter()
            updateRates()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    // MARK: Prices and exchange rates

    /// Downloads the coin prices and then the exchange rates that are missing.
    /// `retry` also asks again for prices the service did not have.
    func updateRates(retry: Bool = false) {
        guard let snapshot, store != nil, !isUpdatingRates else { return }
        if retry { answeredPriceRequests = [] }
        let priceRequests = PriceService.needed(snapshot).filter { !answeredPriceRequests.contains($0) }
        guard !priceRequests.isEmpty || !RateService.needed(snapshot).isEmpty else { return }
        isUpdatingRates = true
        Task {
            defer { isUpdatingRates = false }
            if !priceRequests.isEmpty { await fetchPrices(priceRequests) }
            // Worked out after the prices are in, because a price in dollars can need a rate of its own.
            if let snapshot = self.snapshot { await fetchRates(RateService.needed(snapshot)) }
        }
    }

    private func fetchPrices(_ requests: [PriceService.Request]) async {
        var fetched: [SecurityPrice] = []
        var problems: [String] = []
        for request in requests {
            do {
                fetched += try await PriceService().fetch(request)
                answeredPriceRequests.insert(request)
            } catch { problems.append(error.localizedDescription) }
        }
        priceProblem = problems.isEmpty ? nil : problems.joined(separator: "\n")
        guard let current = snapshot?.book else { return }
        var book = current
        // A price the user entered wins over a downloaded one.
        for price in fetched where book.prices[price.id] == nil && book.securities[price.securityID] != nil {
            book.prices.put(price)
        }
        guard book != current else { return }
        do { try replace(current, with: book) } catch { errorMessage = error.localizedDescription }
    }

    private func fetchRates(_ requests: [RateService.Request]) async {
        rateProblem = nil
        var fetched: [ExchangeRate] = []
        for request in requests {
            do { fetched += try await RateService().fetch(request) } catch { rateProblem = error.localizedDescription }
        }
        guard !fetched.isEmpty, let current = snapshot?.book else { return }
        var book = current
        for rate in fetched { book.rates.put(rate) }
        do { try replace(current, with: book) } catch { errorMessage = error.localizedDescription }
    }

    // MARK: Files

    func importSetups() -> [ImportSetup] { (try? store?.importSetups()) ?? [] }

    /// Adds the rows of a file, and remembers how its columns were set up.
    func runImport(_ draft: ImportDraft) -> Bool {
        guard perform("Import \(draft.fileName)", { try draft.apply(to: &$0) }) else { return false }
        if let setup = draft.setup {
            do { try store?.save(setup) } catch { errorMessage = "The rows were imported, but the column setup could not be saved: \(error.localizedDescription)" }
        }
        updateRates()
        return true
    }

    func exportData() {
        guard let snapshot else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        panel.message = "A new folder with your data as CSV and JSON files will be made here."
        guard panel.runModal() == .OK, let parent = panel.url else { return }
        do {
            var folder = parent.appending(path: "Perhaps Export \(Day.today)", directoryHint: .isDirectory)
            var number = 2
            while FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) {
                folder = parent.appending(path: "Perhaps Export \(Day.today) \(number)", directoryHint: .isDirectory)
                number += 1
            }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            for (name, text) in Archive.export(snapshot) {
                try text.write(to: folder.appending(path: name), atomically: true, encoding: .utf8)
            }
            NSWorkspace.shared.activateFileViewerSelecting([folder])
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func backUp() {
        guard let store else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Perhaps Backup \(Day.today).sqlite"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            // SQLite refuses to write over a file; the panel has already asked about replacing it.
            if FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) { try FileManager.default.removeItem(at: url) }
            try store.backUp(to: url.path(percentEncoded: false))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Asks for the `all.ndjson` file of a Maybe export and reads it. nil when cancelled or unreadable.
    func chooseMaybeExport(currency: String) -> Book? {
        let panel = NSOpenPanel()
        panel.message = "Choose all.ndjson from an unzipped Maybe data export."
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do {
            return try Archive.read(String(contentsOf: url, encoding: .utf8), currency: currency)
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }
}
