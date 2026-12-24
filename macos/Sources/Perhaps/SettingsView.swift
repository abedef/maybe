import LedgerCore
import SwiftUI

struct SettingsView: View {
    enum Tab: Hashable { case general, categories, tags, merchants, rates, claude, cloud, data }

    @Environment(AppModel.self) private var model
    @State var tab = Tab.general

    var body: some View {
        if let snapshot = model.snapshot {
            TabView(selection: $tab) {
                GeneralSettings(snapshot: snapshot).tabItem { Label("General", systemImage: "gearshape") }.tag(Tab.general)
                CategorySettings(book: snapshot.book).tabItem { Label("Categories", systemImage: "square.grid.2x2") }.tag(Tab.categories)
                TagSettings(book: snapshot.book).tabItem { Label("Tags", systemImage: "tag") }.tag(Tab.tags)
                MerchantSettings(book: snapshot.book).tabItem { Label("Merchants", systemImage: "storefront") }.tag(Tab.merchants)
                RateSettings(snapshot: snapshot).tabItem { Label("Prices & Rates", systemImage: "dollarsign.arrow.circlepath") }.tag(Tab.rates)
                ClaudeSettings(chat: model.chat, book: snapshot.book).tabItem { Label("Claude", systemImage: "bubble.left.and.text.bubble.right") }.tag(Tab.claude)
                CloudSettings().tabItem { Label("iCloud", systemImage: "icloud") }.tag(Tab.cloud)
                DataSettings(book: snapshot.book).tabItem { Label("Data", systemImage: "externaldrive") }.tag(Tab.data)
            }
            .frame(width: 680, height: 480)
        } else {
            Text("Set up your ledger first.").foregroundStyle(.secondary).frame(width: 420, height: 160)
        }
    }
}

/// Light or dark, whatever the rest of the Mac uses.
enum Appearance: String, CaseIterable, Identifiable {
    case system = "Same as macOS", light = "Light", dark = "Dark"
    static let key = "appearance"
    static var current: Appearance { UserDefaults.standard.string(forKey: key).flatMap(Appearance.init) ?? .system }
    var id: String { rawValue }

    @MainActor func apply() {
        switch self {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Appearance.key) private var appearance = Appearance.system
    let snapshot: Snapshot

    var body: some View {
        Form {
            Section {
                CurrencyPicker("Main currency", code: Binding(get: { snapshot.book.currency }, set: { code in
                    if model.perform("Change Currency", { $0.currency = code }) { model.updateRates() }
                }))
            } footer: {
                FormNote("Totals and reports are shown in this currency. Accounts keep their own. Budget amounts are not converted.")
            }
            Section {
                Picker("Appearance", selection: $appearance) { ForEach(Appearance.allCases) { Text($0.rawValue).tag($0) } }
                    .onChange(of: appearance) { appearance.apply() }
            }
            Section("About") {
                Text("Perhaps is a macOS port of the open source Maybe personal finance app, under the AGPLv3 license. It is not affiliated with or endorsed by Maybe Finance Inc.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: Categories, tags, merchants

private struct CategorySettings: View {
    @Environment(AppModel.self) private var model
    let book: Book
    @State private var editing: Category?
    @State private var deleting: Category?

    var body: some View {
        VStack(spacing: 0) {
            List(book.categoryTree) { category in
                HStack {
                    Badge(symbol: Icons.symbol(category.icon), color: Color(hex: category.colorHex), size: 24)
                    Text(category.name)
                    if category.flow == .income { Text("Income").font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    Button("Edit…") { editing = category }
                    Button("Delete…", role: .destructive) { deleting = category }
                }
                .padding(.leading, category.parentID == nil ? 0 : 26)
            }
            BottomBar {
                Button("New Category…") { editing = .new(in: book) }
                if book.categories.isEmpty {
                    Button("Add the Default Categories") { model.perform("Add Categories") { book in for category in Category.defaults() { book.categories.put(category) } } }
                }
            }
        }
        .sheet(item: $editing) { CategoryForm(book: book, category: $0) }
        .sheet(item: $deleting) { category in
            DeleteForm(title: "Delete \(category.name)?", label: "Move its transactions to",
                       none: "Uncategorized", options: book.categoryTree.filter { $0.id != category.id }.map { ($0.id, $0.name) }) { replacement in
                model.perform("Delete Category") { $0.deleteCategory(category.id, replacement: replacement) }
            }
        }
    }
}

extension Category {
    /// A blank one, in the next color of the palette.
    static func new(in book: Book, flow: Flow = .expense) -> Category {
        Category(name: "", colorHex: palette[book.categories.count % palette.count], flow: flow)
    }
}

struct CategoryForm: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let book: Book
    @State private var category: Category
    private let saved: () -> Void

    init(book: Book, category: Category, saved: @escaping () -> Void = {}) {
        self.book = book
        self.saved = saved
        _category = State(initialValue: category)
    }

    var body: some View {
        SheetFrame(title: book.categories[category.id] == nil ? "New Category" : "Edit Category", action: "Save", canSubmit: !category.name.isEmpty, submit: {
            guard model.perform("Save Category", { try $0.saveCategory(category) }) else { return }
            saved()
            dismiss()
        }) {
            Form {
                TextField("Name", text: $category.name)
                Picker("Type", selection: $category.flow) {
                    Text("Expense").tag(Category.Flow.expense)
                    Text("Income").tag(Category.Flow.income)
                }
                Picker("Inside", selection: $category.parentID) {
                    Text("Nothing").tag(String?.none)
                    ForEach(book.sortedCategories.filter { $0.parentID == nil && $0.id != category.id && $0.flow == category.flow }) { Text($0.name).tag(Optional($0.id)) }
                }
                if category.parentID == nil { HexColorPicker(hex: $category.colorHex) }
                LabeledContent("Icon") {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(26)), count: 9), spacing: 4) {
                        ForEach(Icons.symbols.keys.sorted(), id: \.self) { icon in
                            Button { category.icon = icon } label: {
                                Image(systemName: Icons.symbol(icon)).frame(width: 26, height: 24)
                                    .background(category.icon == icon ? Color.accentColor.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 5))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(icon)
                        }
                    }
                }
            }
            .formStyle(.grouped)
        }
        .onChange(of: category.flow) { category.parentID = nil }
    }
}

private struct TagSettings: View {
    @Environment(AppModel.self) private var model
    let book: Book
    @State private var deleting: Tag?

    var body: some View {
        NamedList(rows: book.sortedTags.map { NamedRow(id: $0.id, name: $0.name, colorHex: $0.colorHex) }, noun: "Tag", save: { row in
            model.perform("Save Tag") { book in
                guard !book.tags.all.contains(where: { $0.id != row.id && $0.name == row.name }) else { throw LedgerError("There is already a tag named \(row.name).") }
                book.tags.put(Tag(id: row.id, name: row.name, colorHex: row.colorHex))
            }
        }, delete: { deleting = book.tags[$0] })
        .sheet(item: $deleting) { tag in
            DeleteForm(title: "Delete \(tag.name)?", label: "Replace it with", none: "Nothing",
                       options: book.sortedTags.filter { $0.id != tag.id }.map { ($0.id, $0.name) }) { replacement in
                model.perform("Delete Tag") { $0.deleteTag(tag.id, replacement: replacement) }
            }
        }
    }
}

private struct MerchantSettings: View {
    @Environment(AppModel.self) private var model
    let book: Book

    var body: some View {
        NamedList(rows: book.sortedMerchants.map { NamedRow(id: $0.id, name: $0.name, colorHex: $0.colorHex) }, noun: "Merchant", save: { row in
            model.perform("Save Merchant") { book in
                guard !book.merchants.all.contains(where: { $0.id != row.id && $0.name == row.name }) else { throw LedgerError("There is already a merchant named \(row.name).") }
                book.merchants.put(Merchant(id: row.id, name: row.name, colorHex: row.colorHex))
            }
        }, delete: { id in model.perform("Delete Merchant") { $0.deleteMerchant(id) } })
    }
}

private struct NamedRow: Identifiable {
    var id: String
    var name: String
    var colorHex: String
}

/// Tags and merchants: a name and a color each.
private struct NamedList: View {
    let rows: [NamedRow]
    let noun: String
    let save: (NamedRow) -> Bool
    let delete: (String) -> Void
    @State private var editing: NamedRow?

    var body: some View {
        VStack(spacing: 0) {
            List(rows) { row in
                HStack {
                    Circle().fill(Color(hex: row.colorHex)).frame(width: 12, height: 12)
                    Text(row.name)
                    Spacer()
                    Button("Edit…") { editing = row }
                    Button("Delete", role: .destructive) { delete(row.id) }
                }
            }
            .overlay { if rows.isEmpty { Text("No \(noun.lowercased())s yet").foregroundStyle(.secondary) } }
            BottomBar {
                Button("New \(noun)…") { editing = NamedRow(id: newID(), name: "", colorHex: Category.palette[rows.count % Category.palette.count]) }
            }
        }
        .sheet(item: $editing) { NamedForm(noun: noun, row: $0, save: save) }
    }
}

private struct NamedForm: View {
    @Environment(\.dismiss) private var dismiss
    let noun: String
    @State var row: NamedRow
    let save: (NamedRow) -> Bool

    var body: some View {
        SheetFrame(title: noun, action: "Save", canSubmit: !row.name.trimmingCharacters(in: .whitespaces).isEmpty, submit: {
            row.name = row.name.trimmingCharacters(in: .whitespaces)
            if save(row) { dismiss() }
        }) {
            Form {
                TextField("Name", text: $row.name)
                HexColorPicker(hex: $row.colorHex)
            }
            .formStyle(.grouped)
        }
    }
}

private struct HexColorPicker: View {
    @Binding var hex: String
    var body: some View {
        ColorPicker("Color", selection: Binding(get: { Color(hex: hex) }, set: { hex = $0.hexText }), supportsOpacity: false)
    }
}

private struct DeleteForm: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let label: String
    let none: String
    let options: [(id: String, name: String)]
    let delete: (String?) -> Void
    @State private var replacement: String?

    var body: some View {
        SheetFrame(title: title, action: "Delete", submit: {
            delete(replacement)
            dismiss()
        }) {
            Form {
                Picker(label, selection: $replacement) {
                    Text(none).tag(String?.none)
                    ForEach(options, id: \.id) { Text($0.name).tag(Optional($0.id)) }
                }
            }
            .formStyle(.grouped)
        }
    }
}

private struct BottomBar<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack {
                content
                Spacer()
            }
            .padding(10)
        }
    }
}

// MARK: Prices and exchange rates

private struct RateSettings: View {
    @Environment(AppModel.self) private var model
    let snapshot: Snapshot
    @State private var from = "EUR"
    @State private var rate: Decimal?
    @State private var date = Day.today

    private struct Pair: Identifiable {
        let from: String
        let to: String
        let latest: ExchangeRate
        let count: Int
        var id: String { "\(from) \(to)" }
    }

    private var pairs: [Pair] {
        Dictionary(grouping: snapshot.book.rates.all) { "\($0.from) \($0.to)" }.values.compactMap { rates in
            rates.max { $0.date < $1.date }.map { Pair(from: $0.from, to: $0.to, latest: $0, count: rates.count) }
        }.sorted { $0.id < $1.id }
    }

    private var coins: [(id: String, ticker: String, latest: SecurityPrice)] {
        let latest = Dictionary(snapshot.book.prices.all.map { ($0.securityID, $0) }, uniquingKeysWith: { $0.date > $1.date ? $0 : $1 })
        return PriceService.coins(snapshot).compactMap { security in latest[security.id].map { (security.id, security.ticker, $0) } }
    }

    var body: some View {
        Form {
            Section {
                HStack {
                    Button("Update Now") { model.updateRates(retry: true) }.disabled(model.isUpdatingRates)
                    if model.isUpdatingRates { ProgressView().controlSize(.small) }
                }
            }
            Section {
                ForEach(coins, id: \.id) { coin in
                    LabeledContent(coin.ticker, value: "\(unitPrice(coin.latest.price, coin.latest.currency)) on \(coin.latest.date.medium)")
                }
                if coins.isEmpty { Text("None needed yet").foregroundStyle(.secondary) }
                if let problem = model.priceProblem { Text(problem).foregroundStyle(Color.loss) }
            } header: {
                Text("Crypto prices")
            } footer: {
                FormNote("Daily closing prices come from Coinbase, for coins held in crypto accounts. It is sent tickers and dates, nothing else. Stock prices are entered by hand.")
            }
            Section {
                ForEach(pairs) { pair in
                    LabeledContent("\(pair.from) to \(pair.to)", value: "\(AmountField.display(pair.latest.rate)) on \(pair.latest.date.medium), \(pair.count) days")
                }
                if pairs.isEmpty { Text("None needed yet").foregroundStyle(.secondary) }
                if let problem = model.rateProblem { Text(problem).foregroundStyle(Color.loss) }
            } header: {
                Text("Known rates")
            } footer: {
                FormNote("Rates come from frankfurter.dev. It is sent currency codes and dates, nothing else.")
            }
            Section("Enter a rate by hand") {
                CurrencyPicker("From", code: $from)
                AmountField("1 \(from) in \(snapshot.book.currency)", value: $rate)
                DayPicker("On", day: $date)
                Button("Save Rate") {
                    guard let rate else { return }
                    let to = snapshot.book.currency
                    if model.perform("Save Rate", { $0.rates.put(ExchangeRate(from: from, to: to, date: date, rate: rate)) }) { self.rate = nil }
                }
                .disabled((rate ?? 0) <= 0 || from == snapshot.book.currency)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: Data

private struct DataSettings: View {
    private enum Replacement: String, Identifiable {
        case maybe = "Replace with Maybe Data", demo = "Replace with Demo Data", empty = "Erase Everything"
        var id: String { rawValue }
    }

    @Environment(AppModel.self) private var model
    let book: Book
    @State private var replacing: Replacement?
    @State private var reverting: ImportRecord?

    var body: some View {
        Form {
            Section {
                Button("Back Up…") { model.backUp() }
                Button("Export as CSV and JSON…") { model.exportData() }
                Button("Show Ledger in Finder") { NSWorkspace.shared.activateFileViewerSelecting([AppModel.folder.appending(path: "Ledger.sqlite")]) }
            } footer: {
                FormNote("To restore a backup, quit Perhaps and put the file back as Ledger.sqlite.")
            }
            if !book.imports.isEmpty {
                Section("Imports") {
                    ForEach(book.imports.all.sorted { $0.createdAt > $1.createdAt }) { record in
                        LabeledContent {
                            Button("Undo Import…") { reverting = record }
                        } label: {
                            Text(record.fileName)
                            Text("\(record.kind), \(record.rowCount) rows, \(Date(timeIntervalSince1970: record.createdAt).formatted(date: .abbreviated, time: .shortened))")
                        }
                    }
                }
            }
            Section {
                Button("Bring Data from Maybe…") { replacing = .maybe }
                Button("Load Demo Data…") { replacing = .demo }
                Button("Erase Everything…", role: .destructive) { replacing = .empty }
            } header: {
                Text("Start over")
            } footer: {
                FormNote("Each of these replaces the whole ledger.")
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Replace everything in this ledger?", isPresented: Binding(get: { replacing != nil }, set: { if !$0 { replacing = nil } }), presenting: replacing) { choice in
            Button(choice.rawValue, role: .destructive) { replace(choice) }
        } message: { _ in
            Text("This can't be undone. Back up first if you want to keep what is here.")
        }
        .confirmationDialog("Remove everything this import added?", isPresented: Binding(get: { reverting != nil }, set: { if !$0 { reverting = nil } }), presenting: reverting) { record in
            Button("Undo Import", role: .destructive) { model.perform("Undo Import") { $0.revertImport(record.id) } }
        } message: { _ in
            Text("Accounts it created are deleted with all their entries.")
        }
    }

    private func replace(_ choice: Replacement) {
        switch choice {
        case .maybe:
            if let new = model.chooseMaybeExport(currency: book.currency) { model.open(new) }
        case .demo:
            if let new = try? DemoData.book() { model.open(new) }
        case .empty:
            var new = Book(currency: book.currency)
            for category in Category.defaults() { new.categories.put(category) }
            model.open(new)
        }
    }
}
