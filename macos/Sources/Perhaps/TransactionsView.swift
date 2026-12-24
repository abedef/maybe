import LedgerCore
import SwiftUI

/// Entries grouped by day, newest first.
struct DayGroup: Identifiable {
    let day: Day
    let entries: [Entry]
    var id: Int { day.number }

    /// `entries` must already be sorted newest first.
    static func make(_ entries: [Entry]) -> [DayGroup] {
        var groups: [DayGroup] = []
        var current: [Entry] = []
        for entry in entries {
            if let day = current.first?.date, day != entry.date {
                groups.append(DayGroup(day: day, entries: current))
                current = []
            }
            current.append(entry)
        }
        if let day = current.first?.date { groups.append(DayGroup(day: day, entries: current)) }
        return groups
    }
}

struct TransactionsView: View {
    @Environment(AppModel.self) private var model
    let snapshot: Snapshot
    @State private var selection: Set<String> = []
    @State private var showsInspector = true
    @State private var showsFilter = false

    var body: some View {
        @Bindable var model = model
        let result = snapshot.search(model.filter)
        List(selection: $selection) {
            ForEach(DayGroup.make(result.entries)) { group in
                Section(group.day.heading) {
                    ForEach(group.entries) { EntryRow(entry: $0, snapshot: snapshot).tag($0.id) }
                }
            }
        }
        .contextMenu(forSelectionType: String.self) { ids in EntryMenu(snapshot: snapshot, ids: ids) }
        .onDeleteCommand { delete(selection) }
        .overlay {
            if result.entries.isEmpty {
                if model.filter.isEmpty {
                    ContentUnavailableView("No transactions yet", systemImage: "list.bullet", description: Text("Add one with the plus button, or import a CSV file."))
                } else {
                    ContentUnavailableView.search
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(spacing: 24) {
                Text("\(result.entries.count) transactions")
                Spacer()
                Text("In ") + Text(money(result.income, snapshot.book.currency)).foregroundStyle(Color.gain)
                Text("Out ") + Text(money(result.expenses, snapshot.book.currency)).foregroundStyle(.primary)
            }
            .font(.callout)
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.bar)
        }
        .searchable(text: $model.filter.text, prompt: "Name, note or merchant")
        .inspector(isPresented: $showsInspector) {
            SelectionInspector(snapshot: snapshot, ids: selection).inspectorColumnWidth(min: 270, ideal: 310, max: 420)
        }
        .navigationTitle("Transactions")
        .toolbar {
            Button { showsFilter = true } label: {
                Label("Filter", systemImage: model.filter.activeCount == 0 ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
            }
            .help("Filter")
            .popover(isPresented: $showsFilter, arrowEdge: .bottom) { FilterView(book: snapshot.book) }
            NewTransactionButton(accountID: nil)
            Button { showsInspector.toggle() } label: { Label("Inspector", systemImage: "sidebar.trailing") }.help("Show or hide details")
        }
        // Otherwise the bulk editor could change entries that are no longer shown.
        .onChange(of: model.filter) { selection.formIntersection(snapshot.search(model.filter).entries.map(\.id)) }
        .onChange(of: snapshot.book.entries.count) { selection = selection.filter { snapshot.book.entries[$0] != nil } }
    }

    private func delete(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        model.perform(ids.count == 1 ? "Delete Entry" : "Delete \(ids.count) Entries") { $0.deleteEntries(Array(ids)) }
    }
}

/// Details for one entry, or the bulk editor for several.
struct SelectionInspector: View {
    @Environment(AppModel.self) private var model
    let snapshot: Snapshot
    let ids: Set<String>

    var body: some View {
        if ids.count == 1, let entry = snapshot.book.entries[ids.first] {
            EntryInspector(snapshot: snapshot, entry: entry)
        } else if ids.count > 1 {
            BulkEditor(snapshot: snapshot, ids: ids).id(ids)
        } else {
            ContentUnavailableView("Nothing selected", systemImage: "sidebar.trailing", description: Text("Select a transaction to see and edit it."))
        }
    }
}

private struct BulkEditor: View {
    @Environment(AppModel.self) private var model
    let snapshot: Snapshot
    let ids: Set<String>
    @State private var date = Day.today
    @State private var notes = ""

    private func edit(_ name: String, _ change: @escaping (inout TransactionInfo) -> Void) {
        model.perform(name) { book in
            for id in ids {
                guard var entry = book.entries[id], var info = entry.transaction else { continue }
                change(&info)
                entry.transaction = info
                try book.saveUserEdit(entry)
            }
        }
    }

    var body: some View {
        let book = snapshot.book
        Form {
            Section("\(ids.count) entries selected") {
                Menu("Set Category") {
                    Button("Uncategorized") { edit("Set Category") { $0.categoryID = nil } }
                    Divider()
                    ForEach(book.categoryTree) { category in Button(category.name) { edit("Set Category") { $0.categoryID = category.id } } }
                }
                Menu("Set Merchant") {
                    Button("None") { edit("Set Merchant") { $0.merchantID = nil } }
                    Divider()
                    ForEach(book.sortedMerchants) { merchant in Button(merchant.name) { edit("Set Merchant") { $0.merchantID = merchant.id } } }
                }
                Menu("Add Tag") {
                    ForEach(book.sortedTags) { tag in Button(tag.name) { edit("Add Tag") { if !$0.tagIDs.contains(tag.id) { $0.tagIDs.append(tag.id) } } } }
                }
                .disabled(book.tags.isEmpty)
            }
            Section {
                DayPicker("Date", day: $date)
                Button("Set Date") { model.perform("Set Date") { try $0.setDate(date, of: ids) } }
            }
            Section {
                TextField("Notes", text: $notes, axis: .vertical)
                Button("Replace Notes") {
                    model.perform("Replace Notes") { book in for id in ids { book.entries.update(id) { $0.notes = notes } } }
                }
                .disabled(notes.isEmpty)
            }
            Section {
                Button("Delete \(ids.count) Entries", role: .destructive) {
                    model.perform("Delete \(ids.count) Entries") { $0.deleteEntries(Array(ids)) }
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct EntryMenu: View {
    @Environment(AppModel.self) private var model
    let snapshot: Snapshot
    let ids: Set<String>

    var body: some View {
        let single = ids.count == 1 ? snapshot.book.entries[ids.first] : nil
        if let single, let info = single.transaction {
            Button("Make a Rule from This…") {
                let actions = info.categoryID.map { [Rule.Action(kind: .setCategory, value: $0)] } ?? []
                model.ruleDraft = Rule(name: single.name, groups: [.init(conditions: [.init(field: .name, op: .contains, value: single.name)])], actions: actions)
                model.sheet = .rule(nil)
            }
            Divider()
        }
        if !ids.isEmpty && single?.valuation != .openingAnchor {
            Button("Delete", role: .destructive) { model.perform("Delete") { $0.deleteEntries(Array(ids)) } }
        }
    }
}

private struct FilterView: View {
    @Environment(AppModel.self) private var model
    let book: Book

    var body: some View {
        @Bindable var model = model
        Form {
            menu("Type", TransactionFilter.FlowType.allCases.map { ($0, $0.rawValue.capitalized) }, $model.filter.types)
            menu("Accounts", book.sortedAccounts.filter(\.isActive).map { ($0.id, $0.name) }, $model.filter.accountIDs)
            menu("Categories", [(Category.uncategorizedID, "Uncategorized")] + book.categoryTree.map { ($0.id, ($0.parentID == nil ? "" : "    ") + $0.name) }, $model.filter.categoryIDs)
            menu("Merchants", book.sortedMerchants.map { ($0.id, $0.name) }, $model.filter.merchantIDs)
            menu("Tags", book.sortedTags.map { ($0.id, $0.name) }, $model.filter.tagIDs)
            optionalDay("From", $model.filter.start, fallback: Day.today.startOfMonth)
            optionalDay("To", $model.filter.end, fallback: .today)
            Picker("Amount is", selection: $model.filter.amountTest) {
                Text("Equal to").tag(TransactionFilter.AmountTest.equal)
                Text("Less than").tag(TransactionFilter.AmountTest.less)
                Text("Greater than").tag(TransactionFilter.AmountTest.greater)
            }
            AmountField("Amount", value: $model.filter.amount)
            Button("Clear Filters") {
                let text = model.filter.text
                model.filter = TransactionFilter()
                model.filter.text = text
            }
            .disabled(model.filter.activeCount == 0)
        }
        .padding(16)
        .frame(width: 330)
    }

    private func optionalDay(_ title: String, _ day: Binding<Day?>, fallback: Day) -> some View {
        LabeledContent {
            if day.wrappedValue != nil {
                DayPicker(title, day: Binding(get: { day.wrappedValue ?? fallback }, set: { day.wrappedValue = $0 })).labelsHidden()
            }
        } label: {
            Toggle(title, isOn: Binding(get: { day.wrappedValue != nil }, set: { day.wrappedValue = $0 ? fallback : nil }))
        }
    }

    private func menu<ID: Hashable>(_ title: String, _ options: [(id: ID, name: String)], _ selection: Binding<Set<ID>>) -> some View {
        let chosen = options.filter { selection.wrappedValue.contains($0.id) }
        return LabeledContent(title) {
            Menu(chosen.isEmpty ? "Any" : (chosen.count == 1 ? chosen[0].name.trimmingCharacters(in: .whitespaces) : "\(chosen.count) chosen")) {
                ForEach(options, id: \.id) { option in
                    Toggle(option.name, isOn: Binding(get: { selection.wrappedValue.contains(option.id) }, set: { on in
                        if on { selection.wrappedValue.insert(option.id) } else { selection.wrappedValue.remove(option.id) }
                    }))
                }
            }
            .disabled(options.isEmpty)
        }
    }
}
