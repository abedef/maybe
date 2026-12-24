import LedgerCore
import SwiftUI

struct RulesView: View {
    @Environment(AppModel.self) private var model
    let snapshot: Snapshot
    @State private var result: String?
    @State private var deleting: Rule?

    private var book: Book { snapshot.book }

    var body: some View {
        List {
            ForEach(book.sortedRules) { rule in
                HStack(spacing: 12) {
                    Toggle("Active", isOn: Binding(get: { rule.isActive }, set: { on in
                        model.perform(on ? "Turn On Rule" : "Turn Off Rule") { $0.rules.update(rule.id) { $0.isActive = on } }
                    }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(rule.actions.isEmpty)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(rule.name.isEmpty ? "Untitled rule" : rule.name).fontWeight(.medium)
                        Text(RuleText.conditions(rule, book)).font(.callout).foregroundStyle(.secondary)
                        Text(RuleText.actions(rule, book)).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Run Now") { run(rule) }.disabled(rule.actions.isEmpty)
                    Menu {
                        Button("Edit…") { model.sheet = .rule(rule.id) }
                        Button("Run, Replacing My Edits") { run(rule, overwriteEdits: true) }.disabled(rule.actions.isEmpty)
                        Divider()
                        Button("Delete…", role: .destructive) { deleting = rule }
                    } label: { Image(systemName: "ellipsis.circle") }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                }
                .padding(.vertical, 6)
            }
        }
        .overlay {
            if book.rules.isEmpty {
                ContentUnavailableView {
                    Label("No rules yet", systemImage: "wand.and.stars")
                } description: {
                    Text("Rules categorize, tag and rename transactions as you add or import them.")
                } actions: {
                    Button("New Rule…") { model.sheet = .rule(nil) }.buttonStyle(.borderedProminent)
                }
            }
        }
        .navigationTitle("Rules")
        .toolbar {
            Button { model.sheet = .rule(nil) } label: { Label("New Rule", systemImage: "plus") }.help("New rule")
        }
        .alert(result ?? "", isPresented: Binding(get: { result != nil }, set: { if !$0 { result = nil } })) { Button("OK") {} }
        .confirmationDialog("Delete this rule?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { rule in
            Button("Delete Rule", role: .destructive) { model.perform("Delete Rule") { $0.rules.remove(rule.id) } }
        } message: { _ in
            Text("Transactions it already changed stay as they are.")
        }
    }

    private func run(_ rule: Rule, overwriteEdits: Bool = false) {
        var count = 0
        if model.perform("Run Rule", { count = $0.apply(rule, overwriteEdits: overwriteEdits) }) {
            result = count == 1 ? "1 transaction changed" : "\(count) transactions changed"
        }
    }
}

enum RuleText {
    static func conditions(_ rule: Rule, _ book: Book) -> String {
        let groups = rule.groups.filter { !$0.conditions.isEmpty }.map { group in
            let parts = group.conditions.map { condition in
                let value = condition.field == .merchant ? book.merchants[condition.value]?.name ?? "a deleted merchant" : condition.value
                return "\(condition.field.label.lowercased()) \(condition.op.label) \(condition.field == .amount ? value : "\"\(value)\"")"
            }
            return parts.joined(separator: group.matchAny ? " or " : " and ")
        }
        let text = groups.isEmpty ? "Every transaction" : "If " + (groups.count == 1 ? groups[0] : groups.map { "(\($0))" }.joined(separator: " and "))
        return text + (rule.effectiveDate.map { ", from \($0.medium)" } ?? "")
    }

    static func actions(_ rule: Rule, _ book: Book) -> String {
        guard !rule.actions.isEmpty else { return "Does nothing: what it set was deleted" }
        return rule.actions.map { action in
            let value: String?
            switch action.kind {
            case .setCategory: value = book.categories[action.value]?.name
            case .setTags: value = book.tags[action.value]?.name
            case .setMerchant: value = book.merchants[action.value]?.name
            case .setName: value = action.value
            }
            return "\(action.kind.label.lowercased()) to \"\(value ?? "?")\""
        }.joined(separator: ", ")
    }
}

struct RuleForm: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let snapshot: Snapshot
    let isNew: Bool
    @State private var rule: Rule
    @State private var loadedDraft = false
    @State private var runsNow = true

    init(snapshot: Snapshot, rule: Rule?) {
        self.snapshot = snapshot
        isNew = rule == nil
        _rule = State(initialValue: rule ?? Rule(groups: [.init(conditions: [.init(field: .name, op: .contains, value: "")])],
                                                 actions: [.init(kind: .setCategory, value: "")]))
    }

    private var book: Book { snapshot.book }
    private var unusedActions: [Rule.ActionKind] { Rule.ActionKind.allCases.filter { kind in !rule.actions.contains { $0.kind == kind } } }

    var body: some View {
        SheetFrame(title: isNew ? "New Rule" : "Edit Rule", action: "Save", canSubmit: !rule.actions.isEmpty, width: 620, submit: save) {
            ScrollView {
                Form {
                    TextField("Name", text: $rule.name, prompt: Text("Optional"))
                    ForEach($rule.groups) { $group in
                        Section {
                            if group.conditions.count > 1 {
                                Picker("Match", selection: $group.matchAny) {
                                    Text("All of these").tag(false)
                                    Text("Any of these").tag(true)
                                }
                            }
                            ForEach($group.conditions) { $condition in
                                ConditionRow(book: book, condition: $condition) { group.conditions.removeAll { $0.id == condition.id } }
                            }
                            Button("Add Condition") { group.conditions.append(.init(field: .name, op: .contains, value: "")) }
                        } header: {
                            Text(group.id == rule.groups.first?.id ? "If" : "And")
                        }
                    }
                    Section {
                        Button("Add Group") { rule.groups.append(.init(matchAny: true, conditions: [.init(field: .name, op: .contains, value: "")])) }
                        if rule.groups.allSatisfy({ $0.conditions.isEmpty }) {
                            Text("Without conditions this applies to every transaction.").foregroundStyle(.secondary)
                        }
                    }
                    Section("Then") {
                        ForEach($rule.actions) { $action in
                            HStack {
                                value(for: $action)
                                RemoveButton { rule.actions.removeAll { $0.id == action.id } }
                            }
                        }
                        Menu("Add Action") {
                            ForEach(unusedActions, id: \.self) { kind in
                                Button(kind.label) { rule.actions.append(.init(kind: kind, value: "")) }
                            }
                        }
                        .fixedSize()
                        .disabled(unusedActions.isEmpty)
                    }
                    Section {
                        Toggle("Only from a certain date", isOn: Binding(get: { rule.effectiveDate != nil }, set: { rule.effectiveDate = $0 ? .today : nil }))
                        if let date = rule.effectiveDate {
                            DayPicker("From", day: Binding(get: { date }, set: { rule.effectiveDate = $0 }))
                        }
                        Toggle("Run now on existing transactions (\(matches) match)", isOn: $runsNow)
                    } footer: {
                        FormNote("Names, categories, merchants and tags you changed yourself are left alone.")
                    }
                }
                .formStyle(.grouped)
                .scrollDisabled(true)
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(height: 460)
        }
        .onAppear {
            guard !loadedDraft else { return }
            loadedDraft = true
            if isNew, let draft = model.ruleDraft {
                rule = draft
                if rule.actions.isEmpty { rule.actions = [.init(kind: .setCategory, value: "")] }
            }
            model.ruleDraft = nil
        }
    }

    /// An empty name condition would count as no match, so the number settles as conditions are filled in.
    private var matches: Int { snapshot.book.matchCount(rule) }

    @ViewBuilder private func value(for action: Binding<Rule.Action>) -> some View {
        let kind = action.wrappedValue.kind
        switch kind {
        case .setName: TextField(kind.label, text: action.value)
        case .setCategory: picker(kind.label, action.value, book.categoryTree.map { ($0.id, ($0.parentID == nil ? "" : "    ") + $0.name) })
        case .setTags: picker(kind.label, action.value, book.sortedTags.map { ($0.id, $0.name) })
        case .setMerchant: picker(kind.label, action.value, book.sortedMerchants.map { ($0.id, $0.name) })
        }
    }

    private func picker(_ title: String, _ selection: Binding<String>, _ options: [(id: String, name: String)]) -> some View {
        Picker(title, selection: selection) {
            if selection.wrappedValue.isEmpty { Text(options.isEmpty ? "Add some in Settings" : "Choose…").tag("") }
            ForEach(options, id: \.id) { Text($0.name).tag($0.id) }
        }
    }

    private func save() {
        let saved = model.perform(isNew ? "Add Rule" : "Edit Rule") { book in
            try book.saveRule(rule)
            if runsNow, let stored = book.rules[rule.id] { book.apply(stored) }
        }
        if saved { dismiss() }
    }
}

private struct RemoveButton: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) { Label("Remove", systemImage: "minus.circle").labelStyle(.iconOnly) }
            .buttonStyle(.borderless)
            .help("Remove")
    }
}

private struct ConditionRow: View {
    let book: Book
    @Binding var condition: Rule.Condition
    let remove: () -> Void

    var body: some View {
        HStack {
            Picker("Field", selection: Binding(get: { condition.field }, set: { field in
                condition.field = field
                condition.op = field.operators[0]
                condition.value = ""
            })) {
                ForEach(Rule.Field.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .fixedSize()
            Picker("Comparison", selection: $condition.op) {
                ForEach(condition.field.operators, id: \.self) { Text($0.label).tag($0) }
            }
            .fixedSize()
            switch condition.field {
            case .name: TextField("Text", text: $condition.value)
            case .amount: AmountField("Amount", value: Binding(get: { Decimal(plain: condition.value) }, set: { condition.value = $0?.plain ?? "" }))
            case .merchant:
                Picker("Merchant", selection: $condition.value) {
                    if condition.value.isEmpty { Text("Choose…").tag("") }
                    ForEach(book.sortedMerchants) { Text($0.name).tag($0.id) }
                }
            }
            RemoveButton(action: remove)
        }
        .labelsHidden()
    }
}
