import LedgerCore
import SwiftUI
import UniformTypeIdentifiers

/// Walks a CSV file or a PDF statement through columns, bad rows and names before anything is added.
struct ImportView: View {
    private enum Step: Int, CaseIterable {
        case file, columns, names, rows
        var title: String { ["Choose a file", "Match columns", "Match names", "Check rows"][rawValue] }
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let snapshot: Snapshot
    @State private var step = Step.file
    @State private var kind = ImportDraft.Kind.transactions
    @State private var draft: ImportDraft?
    @State private var problem: String?
    @State private var shownRows = ShownRows.all
    /// Kept to read the file again with other choices.
    @State private var text = ""
    @State private var isReading = false
    /// The statement's own balances agree with its rows.
    @State private var addsUp = false
    @State private var isStatement = false
    @State private var confirmsMismatch = false
    @State private var lockedFile: URL?
    @State private var password = ""

    /// The account whose page the import was started from.
    private let accountID: String?

    init(snapshot: Snapshot, accountID: String?) {
        self.snapshot = snapshot
        self.accountID = accountID
        if snapshot.book.accounts[accountID]?.kind == .investment { _kind = State(initialValue: .trades) }
    }

    /// Opens at the last step, for the screenshots.
    init(snapshot: Snapshot, sample: ImportDraft) {
        self.snapshot = snapshot
        accountID = nil
        _draft = State(initialValue: sample)
        _step = State(initialValue: .rows)
    }

    private enum ShownRows: String, CaseIterable, Identifiable {
        case all = "All", problems = "Problems", duplicates = "Duplicates"
        var id: String { rawValue }
    }

    private var book: Book { snapshot.book }

    /// A bank's own format has no columns to match.
    private var steps: [Step] { draft?.bank == nil ? Step.allCases : [.file, .names, .rows] }
    private var position: Int { steps.firstIndex(of: step) ?? 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Import File").font(.title3.weight(.semibold))
                Spacer()
                // A recognized bank file has fewer steps, so the total waits for the file.
                Text(draft == nil ? step.title : "Step \(position + 1) of \(steps.count): \(step.title)").foregroundStyle(.secondary)
            }
            .padding(20)
            Divider()
            Group {
                switch step {
                case .file: filePage
                case .columns: if draft != nil { columnsPage(Binding($draft)!) }
                case .rows: if draft != nil { rowsPage(Binding($draft)!) }
                case .names: if draft != nil { namesPage(Binding($draft)!) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer
        }
        .frame(width: 880, height: 600)
    }

    // MARK: Moving along

    private var stepProblem: String? {
        guard let draft else { return "Choose a file." }
        switch step {
        case .file: return nil
        case .columns: return draft.missingColumns.first.map { "Choose the column for \($0.label(draft.kind).lowercased())." }
        case .names:
            if let name = draft.unresolvedAccounts.first { return name.isEmpty ? "Choose an account for the rows without one." : "Choose an account for \(name)." }
            return draft.unresolvedKinds.isEmpty ? nil : "Choose a type for every account."
        case .rows: return draft.blocker()
        }
    }

    private var footer: some View {
        let problem = stepProblem
        return HStack {
            if let problem, step != .file { Label(problem, systemImage: "exclamationmark.circle").foregroundStyle(.secondary) }
            Spacer()
            Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            if step != .file { Button("Back") { step = steps[position - 1] } }
            if step == .rows {
                Button("Import \(draft?.includedRows.count ?? 0) Rows") {
                    if isStatement && !addsUp { confirmsMismatch = true } else { finish() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(problem != nil)
            } else {
                Button("Continue", action: advance)
                .keyboardShortcut(.defaultAction)
                .disabled(problem != nil)
            }
        }
        .padding(16)
        .alert("The rows don't match the statement's balances", isPresented: $confirmsMismatch) {
            // Return also presses Import, so it must do nothing here. A shortcut on Cancel would take Escape away from it.
            Button("Cancel", role: .cancel) {}
            Button("Import Anyway", role: .destructive, action: finish)
        } message: {
            Text("Transactions may be missing or wrong. Compare the rows with the PDF first.")
        }
    }

    private func advance() {
        step = steps[position + 1]
        draft?.suggestTargets(book)
        if step == .names, let draft, (draft.accountKeys + draft.categoryKeys + draft.tagKeys + draft.accountKindKeys).isEmpty { step = .rows }
        guard step == .rows else { return }
        draft?.findDuplicates(in: book)
        shownRows = (draft?.problemCount() ?? 0) > 0 ? .problems : .all
    }

    private func finish() {
        guard let draft else { return }
        if model.runImport(draft) { dismiss() }
    }

    // MARK: File

    private var filePage: some View {
        VStack(spacing: 18) {
            Picker("What is in the file?", selection: $kind) {
                ForEach(ImportDraft.Kind.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 480)
            .disabled(isReading)
            Text(explanation).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if let draft {
                Label("\(draft.fileName), \(draft.rows.count) rows", systemImage: "doc.text").font(.headline)
                if let bank = draft.bank {
                    VStack(spacing: 6) {
                        Label("Recognized as \(bank)", systemImage: "checkmark.circle").foregroundStyle(Color.gain)
                        if addsUp { Label("The rows add up to the closing balance", systemImage: "checkmark.circle").foregroundStyle(Color.gain) }
                        ForEach(draft.warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                        if !text.isEmpty { Button("Match the Columns Myself") { read(draft.fileName, recognizesBanks: false) }.buttonStyle(.link) }
                    }
                } else if draft.isRemembered {
                    Label("Columns set up as last time", systemImage: "checkmark.circle").foregroundStyle(Color.gain)
                }
            }
            if isReading {
                ProgressView("Reading the statement…")
                Text("A scanned statement can take a minute the first time.").font(.callout).foregroundStyle(.secondary)
            } else if let lockedFile {
                Text("\(lockedFile.lastPathComponent) has a password.")
                HStack {
                    SecureField("Password", text: $password).textFieldStyle(.roundedBorder).frame(width: 220).onSubmit { readStatement(lockedFile) }
                    Button("Open") { readStatement(lockedFile) }.disabled(password.isEmpty)
                }
            }
            HStack {
                Button(draft == nil ? "Choose File…" : "Choose Another File…", action: chooseFile)
                Button("Paste CSV Text", action: paste).help("Reads the rows you copied from a spreadsheet or a web page")
            }
            .controlSize(.large)
            .disabled(isReading)
            if let problem { Text(problem).foregroundStyle(Color.loss) }
        }
        .padding(30)
        .onChange(of: kind) {
            draft = nil
            problem = nil
            lockedFile = nil
        }
    }

    private var explanation: String {
        switch kind {
        case .transactions: return "Bank or card transactions. Files from the major Canadian banks need no setup; others need a date and an amount. PDF statements from RBC, CIBC and Scotiabank are read on this Mac."
        case .trades: return "Purchases and sales of securities. Needs a date, ticker, quantity and price."
        case .accounts: return "A list of accounts with their balances. Needs a name and a balance."
        case .mint: return "A transactions export from Mint."
        }
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        // Some CSV files arrive named .xls.
        panel.allowedContentTypes = [.commaSeparatedText, .tabSeparatedText, .plainText] + [UTType("com.microsoft.excel.xls")].compactMap { $0 }
        if kind == .transactions { panel.allowedContentTypes.append(.pdf) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        (addsUp, isStatement, lockedFile, password) = (false, false, nil, "")
        if UTType(filenameExtension: url.pathExtension)?.conforms(to: .pdf) == true { return readStatement(url) }
        do {
            let data = try Data(contentsOf: url)
            guard !data.starts(with: [0xD0, 0xCF, 0x11, 0xE0]) else { throw LedgerError("This is an Excel workbook. Save it as CSV first.") }
            // Older bank exports are often in the Windows encoding.
            guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) else {
                throw LedgerError("The file is not readable text.")
            }
            self.text = text
            read(url.lastPathComponent)
        } catch {
            draft = nil
            problem = error.localizedDescription
        }
    }

    private func paste() {
        guard let copied = NSPasteboard.general.string(forType: .string), !copied.isEmpty else {
            problem = "Copy the rows first, with their header line."
            return
        }
        (addsUp, isStatement, lockedFile, password, text) = (false, false, nil, "", copied)
        read("Pasted rows")
    }

    private func readStatement(_ url: URL) {
        (draft, problem, text, isReading) = (nil, nil, "", true)
        let password = self.password.isEmpty ? nil : self.password
        Task {
            defer { isReading = false }
            do {
                let statement = try await StatementReader.read(url, password: password)
                draft = try ImportDraft(fileName: url.lastPathComponent, statement: statement, book: book)
                draft?.preferAccount(accountID, book)
                (addsUp, isStatement) = (statement.addsUp, true)
                lockedFile = nil
            } catch is StatementReader.LockedPDF {
                lockedFile = url
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    private func read(_ fileName: String, recognizesBanks: Bool = true) {
        do {
            draft = try ImportDraft(kind: kind, fileName: fileName, text: text, book: book, setups: model.importSetups(), recognizesBanks: recognizesBanks)
            draft?.preferAccount(accountID, book)
            problem = nil
        } catch {
            draft = nil
            problem = error.localizedDescription
        }
    }

    // MARK: Columns

    private func columnsPage(_ draft: Binding<ImportDraft>) -> some View {
        let value = draft.wrappedValue
        let samples = value.rows.prefix(3)
        return Form {
            Section("Columns") {
                ForEach(ImportDraft.columns(for: value.kind)) { column in
                    Picker(selection: draft.columns[column]) {
                        Text("None").tag(Int?.none)
                        ForEach(Array(value.headers.enumerated()), id: \.offset) { index, header in
                            Text(header.isEmpty ? "Column \(index + 1)" : header).tag(Optional(index))
                        }
                    } label: {
                        Text(column.label(value.kind) + (ImportDraft.requiredColumns(for: value.kind).contains(column) ? " (required)" : ""))
                        let examples = samples.map { $0[column] }.filter { !$0.isEmpty }
                        if !examples.isEmpty { Text(examples.joined(separator: ", ")).lineLimit(1) }
                    }
                }
            }
            Section("Formats") {
                if value.kind != .accounts {
                    Picker("Dates", selection: draft.dateFormat) { ForEach(DateFormat.allCases) { Text($0.rawValue).tag($0) } }
                }
                Picker("Numbers", selection: draft.numberFormat) { ForEach(NumberFormat.allCases) { Text($0.rawValue).tag($0) } }
                CurrencyPicker("Currency when the file has none", code: draft.defaultCurrency)
                if value.kind == .transactions || value.kind == .trades { direction(draft) }
            }
            if value.kind != .accounts {
                Section {
                    Picker("Put every row in", selection: draft.accountID) {
                        Text("Use the account column").tag(String?.none)
                        ForEach(book.sortedAccounts.filter { value.kind != .trades || $0.kind.balanceType == .investment }) { Text($0.name).tag(Optional($0.id)) }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private func direction(_ draft: Binding<ImportDraft>) -> some View {
        let value = draft.wrappedValue
        if value.kind == .transactions && value.columns[.type] != nil && !value.hasTwoAmounts {
            Picker("Money in is marked", selection: draft.inflowTypeValue) {
                Text("By the amount's sign").tag(String?.none)
                ForEach(value.typeValues.prefix(30), id: \.self) { Text($0).tag(Optional($0)) }
            }
        }
        if !value.hasTwoAmounts && (value.inflowTypeValue == nil || value.kind == .trades) {
            Picker(value.kind == .trades ? "Purchases are" : "Money in is", selection: draft.inflowsArePositive) {
                Text("Positive").tag(true)
                Text("Negative").tag(false)
            }
        }
    }

    // MARK: Rows

    private func rowsPage(_ draft: Binding<ImportDraft>) -> some View {
        let value = draft.wrappedValue
        let columns = ImportDraft.columns(for: value.kind).filter { value.columns[$0] != nil }
        let checked = value.rows.map { (row: $0, problems: value.problems($0)) }
        let shown = switch shownRows {
        case .all: checked
        case .problems: checked.filter { !$0.problems.isEmpty }
        case .duplicates: checked.filter { value.duplicates[$0.row.id] != nil }
        }
        return VStack(spacing: 0) {
            HStack {
                Picker("Show", selection: $shownRows) { ForEach(ShownRows.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented)
                    .fixedSize()
                Spacer()
                Text("\(value.includedRows.count) of \(checked.count) rows will be imported").foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            let remarks = notices(value)
            if !(value.warnings + remarks).isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(value.warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                    ForEach(remarks, id: \.self) { Label($0, systemImage: "info.circle") }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
            }
            if shown.isEmpty {
                ContentUnavailableView(shownRows == .duplicates ? "Nothing here is in the ledger yet" : "Every row reads fine", systemImage: "checkmark.circle")
            } else {
                ScrollView([.horizontal, .vertical]) {
                    LazyVStack(alignment: .leading, spacing: 4, pinnedViews: .sectionHeaders) {
                        Section {
                            ForEach(shown, id: \.row.id) { item in
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack {
                                        Toggle("Import", isOn: Binding(get: { !value.skipped.contains(item.row.id) }, set: { on in
                                            if on { draft.wrappedValue.skipped.remove(item.row.id) } else { draft.wrappedValue.skipped.insert(item.row.id) }
                                        }))
                                        .labelsHidden()
                                        .frame(width: 50)
                                        ForEach(columns) { column in cell(draft, item.row, column, item.problems[column]) }
                                    }
                                    remark(value, item.row.id).padding(.leading, 58)
                                }
                                .opacity(value.skipped.contains(item.row.id) ? 0.45 : 1)
                            }
                        } header: {
                            HStack {
                                Text("Import").frame(width: 50)
                                ForEach(columns) { Text($0.label(value.kind)).frame(width: width($0), alignment: .leading) }
                            }
                            .font(.caption.weight(.semibold))
                            .padding(.vertical, 4)
                            .background(.background)
                        }
                    }
                    .padding(.horizontal, 20)
                }
            }
        }
    }

    private func notices(_ draft: ImportDraft) -> [String] {
        func rows(_ count: Int, _ one: String, _ many: String) -> [String] { count == 0 ? [] : ["\(count) \(count == 1 ? one : many)"] }
        return rows(draft.duplicates.values.filter(\.isCertain).count, "row is in the ledger already and is left out.", "rows are in the ledger already and are left out.")
            + rows(draft.duplicates.values.filter { !$0.isCertain }.count, "row might be in the ledger already. Check it under Duplicates.", "rows might be in the ledger already. Check them under Duplicates.")
            + rows(draft.empty.count, "row of 0.00 is left out.", "rows of 0.00 are left out.")
            + rows(draft.pending.count, "row is still pending at the bank and is left out.", "rows are still pending at the bank and are left out.")
    }

    /// Why a row is left out or worth a look.
    @ViewBuilder private func remark(_ draft: ImportDraft, _ row: Int) -> some View {
        if let duplicate = draft.duplicates[row] {
            let entry = book.entries[duplicate.entryID]
            Text((duplicate.isCertain ? "Already there: " : "Maybe: ") + (entry.map { "\($0.date) \($0.name)" } ?? ""))
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        } else if draft.pending.contains(row) {
            Text("Pending").font(.caption).foregroundStyle(.secondary)
        } else if draft.empty.contains(row) {
            Text("No amount").font(.caption).foregroundStyle(.secondary)
        }
    }

    /// Leaves room for the last digits of an account number, and lets a bank's columns fit without scrolling.
    private func width(_ column: ImportDraft.Column) -> CGFloat {
        switch column {
        case .name: return 200
        case .account: return 185
        case .currency: return 60
        case .date, .amount, .moneyOut, .moneyIn, .quantity, .price, .ticker, .type: return 90
        case .notes, .category, .tags: return 110
        }
    }

    private func cell(_ draft: Binding<ImportDraft>, _ row: ImportDraft.Row, _ column: ImportDraft.Column, _ problem: String?) -> some View {
        CommitField(column.rawValue, value: row[column]) { draft.wrappedValue.edits[row.id, default: [:]][column] = $0 }
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .frame(width: width(column))
            .overlay { if problem != nil { RoundedRectangle(cornerRadius: 5).strokeBorder(Color.loss) } }
            .help(problem.map { "\(column.label(draft.wrappedValue.kind)) \($0)" } ?? "")
    }

    // MARK: Names

    private func namesPage(_ draft: Binding<ImportDraft>) -> some View {
        let value = draft.wrappedValue
        let accounts = book.sortedAccounts.filter { value.kind != .trades || $0.kind.balanceType == .investment }
        let hasNames = !(value.accountKeys + value.categoryKeys + value.tagKeys + value.accountKindKeys).isEmpty
        return Form {
            if !hasNames { Text("Nothing to match. Everything is ready to import.") }
            if !value.accountKeys.isEmpty {
                Section("Accounts") {
                    ForEach(value.accountKeys, id: \.self) { key in
                        target(key.isEmpty ? "Rows without an account" : key, draft.accountTargets[key], accounts.map { ($0.id, $0.name) },
                               create: key.isEmpty ? nil : "New account", none: "Choose…")
                        if value.bank != nil && value.accountTargets[key] == .create {
                            Picker("Type of the new account", selection: draft.accountKinds[key]) {
                                ForEach([AccountKind.depository, .creditCard, .loan, .otherLiability, .investment]) { Text($0.singularName).tag(Optional($0)) }
                            }
                        }
                    }
                }
            }
            if !value.accountKindKeys.isEmpty {
                Section("Account types") {
                    ForEach(value.accountKindKeys, id: \.self) { key in
                        Picker(key.isEmpty ? "Rows without a type" : key, selection: draft.accountKinds[key]) {
                            Text("Choose…").tag(AccountKind?.none)
                            ForEach(AccountKind.allCases) { Text($0.singularName).tag(Optional($0)) }
                        }
                    }
                }
            }
            if !value.categoryKeys.isEmpty {
                Section("Categories") {
                    ForEach(value.categoryKeys, id: \.self) { key in
                        target(key, draft.categoryTargets[key], book.categoryTree.map { ($0.id, $0.name) }, create: "New category", none: "Leave uncategorized")
                    }
                }
            }
            if !value.tagKeys.isEmpty {
                Section("Tags") {
                    ForEach(value.tagKeys, id: \.self) { key in
                        target(key, draft.tagTargets[key], book.sortedTags.map { ($0.id, $0.name) }, create: "New tag", none: "Leave out")
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func target(_ title: String, _ selection: Binding<ImportDraft.Target?>, _ options: [(id: String, name: String)],
                        create: String?, none: String) -> some View {
        Picker(title, selection: Binding(get: { selection.wrappedValue ?? ImportDraft.Target.none }, set: { selection.wrappedValue = $0 })) {
            Text(none).tag(ImportDraft.Target.none)
            if let create { Text(create).tag(ImportDraft.Target.create) }
            Divider()
            ForEach(options, id: \.id) { Text($0.name).tag(ImportDraft.Target.existing($0.id)) }
        }
    }
}
