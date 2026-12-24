import LedgerCore
import SwiftUI
import UniformTypeIdentifiers

/// Walks a CSV file through columns, bad rows and names before anything is added.
struct ImportView: View {
    private enum Step: Int, CaseIterable {
        case file, columns, rows, names
        var title: String { ["Choose a file", "Match columns", "Check rows", "Match names"][rawValue] }
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let snapshot: Snapshot
    @State private var step = Step.file
    @State private var kind = ImportDraft.Kind.transactions
    @State private var draft: ImportDraft?
    @State private var problem: String?
    @State private var onlyProblems = true

    private var book: Book { snapshot.book }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Import CSV").font(.title3.weight(.semibold))
                Spacer()
                Text("Step \(step.rawValue + 1) of \(Step.allCases.count): \(step.title)").foregroundStyle(.secondary)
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
        .frame(width: 780, height: 600)
    }

    // MARK: Moving along

    private var stepProblem: String? {
        guard let draft else { return "Choose a file." }
        switch step {
        case .file: return nil
        case .columns: return draft.missingColumns.first.map { "Choose the column for \($0.label(draft.kind).lowercased())." }
        case .rows:
            if draft.includedRows.isEmpty { return "Every row is skipped." }
            let count = draft.problemCount()
            return count == 0 ? nil : "Fix or skip \(count) \(count == 1 ? "row" : "rows")."
        case .names: return draft.blocker()
        }
    }

    private var footer: some View {
        let problem = stepProblem
        return HStack {
            if let problem, step != .file { Label(problem, systemImage: "exclamationmark.circle").foregroundStyle(.secondary) }
            Spacer()
            Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            if step != .file { Button("Back") { step = Step(rawValue: step.rawValue - 1)! } }
            if step == .names {
                Button("Import \(draft?.includedRows.count ?? 0) Rows", action: finish).keyboardShortcut(.defaultAction).disabled(problem != nil)
            } else {
                Button("Continue") {
                    draft?.suggestTargets(book)
                    step = Step(rawValue: step.rawValue + 1)!
                }
                .keyboardShortcut(.defaultAction)
                .disabled(problem != nil)
            }
        }
        .padding(16)
    }

    private func finish() {
        guard let draft else { return }
        if model.perform("Import \(draft.fileName)", { try draft.apply(to: &$0) }) {
            dismiss()
            model.updateRates()
        }
    }

    // MARK: File

    private var filePage: some View {
        VStack(spacing: 18) {
            Picker("What is in the file?", selection: $kind) {
                ForEach(ImportDraft.Kind.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 480)
            Text(explanation).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if let draft {
                Label("\(draft.fileName), \(draft.rows.count) rows", systemImage: "doc.text").font(.headline)
            }
            Button(draft == nil ? "Choose File…" : "Choose Another File…", action: chooseFile).controlSize(.large)
            if let problem { Text(problem).foregroundStyle(Color.loss) }
        }
        .padding(30)
        .onChange(of: kind) {
            draft = nil
            problem = nil
        }
    }

    private var explanation: String {
        switch kind {
        case .transactions: return "Bank or card transactions. Needs a date and an amount."
        case .trades: return "Purchases and sales of securities. Needs a date, ticker, quantity and price."
        case .accounts: return "A list of accounts with their balances. Needs a name and a balance."
        case .mint: return "A transactions export from Mint."
        }
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText, .tabSeparatedText, .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            // Older bank exports are often in the Windows encoding.
            guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) else {
                throw LedgerError("The file is not readable text.")
            }
            draft = try ImportDraft(kind: kind, fileName: url.lastPathComponent, text: text, book: book)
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
        if value.kind == .transactions && value.columns[.type] != nil {
            Picker("Money in is marked", selection: draft.inflowTypeValue) {
                Text("By the amount's sign").tag(String?.none)
                ForEach(value.typeValues.prefix(30), id: \.self) { Text($0).tag(Optional($0)) }
            }
        }
        if value.inflowTypeValue == nil || value.kind == .trades {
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
        let shown = onlyProblems ? checked.filter { !$0.problems.isEmpty } : checked
        return VStack(spacing: 0) {
            HStack {
                Toggle("Only rows with problems", isOn: $onlyProblems)
                Spacer()
                Text("\(value.includedRows.count) of \(checked.count) rows will be imported").foregroundStyle(.secondary)
            }
            .padding(12)
            if shown.isEmpty {
                ContentUnavailableView("Every row reads fine", systemImage: "checkmark.circle")
            } else {
                ScrollView([.horizontal, .vertical]) {
                    LazyVStack(alignment: .leading, spacing: 4, pinnedViews: .sectionHeaders) {
                        Section {
                            ForEach(shown, id: \.row.id) { item in
                                HStack {
                                    Toggle("Import", isOn: Binding(get: { !value.skipped.contains(item.row.id) }, set: { on in
                                        if on { draft.wrappedValue.skipped.remove(item.row.id) } else { draft.wrappedValue.skipped.insert(item.row.id) }
                                    }))
                                    .labelsHidden()
                                    .frame(width: 50)
                                    ForEach(columns) { column in cell(draft, item.row, column, item.problems[column]) }
                                }
                                .opacity(value.skipped.contains(item.row.id) ? 0.45 : 1)
                            }
                        } header: {
                            HStack {
                                Text("Import").frame(width: 50)
                                ForEach(columns) { Text($0.label(value.kind)).frame(width: 130, alignment: .leading) }
                            }
                            .font(.caption.weight(.semibold))
                            .padding(.vertical, 4)
                            .background(.background)
                        }
                    }
                    .padding(.horizontal, 12)
                }
            }
        }
        .onAppear { onlyProblems = checked.contains { !$0.problems.isEmpty } }
    }

    private func cell(_ draft: Binding<ImportDraft>, _ row: ImportDraft.Row, _ column: ImportDraft.Column, _ problem: String?) -> some View {
        CommitField(column.rawValue, value: row[column]) { draft.wrappedValue.edits[row.id, default: [:]][column] = $0 }
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .frame(width: 130)
            .overlay { if problem != nil { RoundedRectangle(cornerRadius: 5).strokeBorder(Color.loss) } }
            .help(problem.map { "\(column.rawValue.capitalized) \($0)" } ?? "")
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
