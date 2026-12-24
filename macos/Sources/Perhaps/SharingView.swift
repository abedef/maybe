import LedgerCore
import SwiftUI

/// Shows what is about to be sent to Claude and asks whether it may be.
struct SharingView: View {
    let chat: ChatModel
    let request: SharingRequest
    let accounts: [Account]
    @State private var chosen: Set<String>
    @State private var showsText = false

    init(chat: ChatModel, request: SharingRequest, accounts: [Account]) {
        self.chat = chat
        self.request = request
        self.accounts = accounts
        _chosen = State(initialValue: Set(request.answer.rows.map(\.id)))
    }

    private var answer: LookupAnswer { request.answer }
    private var sendsAll: Bool { chosen.count == answer.rows.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Share this with Claude?").font(.title3.weight(.semibold))
                Text("\(answer.kind?.title ?? "Data") from \(names(answer.scopes)). Nothing else from your ledger goes with it.").foregroundStyle(.secondary)
            }
            Picker("Show", selection: $showsText) {
                Text("Overview").tag(false)
                Text("Exact Text").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            ScrollView {
                Group { if showsText { exactText } else { overview } }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 340)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
            Text(explanation).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            // No button answers to Return: this can appear while the user is typing.
            HStack {
                Button("Don't Allow", role: .cancel) { chat.decide(request, .deny) }.keyboardShortcut(.cancelAction)
                Spacer()
                if !answer.rows.isEmpty {
                    Button("Always Allow These Rows") { chat.decide(request, .alwaysRows(chosen)) }.disabled(chosen.isEmpty)
                }
                Button("Always Allow") { chat.decide(request, .always) }.disabled(!sendsAll)
                Button("Allow Once") { chat.decide(request, .once(rows: chosen)) }.buttonStyle(.borderedProminent).disabled(chosen.isEmpty && !answer.rows.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 640)
        .interactiveDismissDisabled()
    }

    private var explanation: String {
        let asked = answer.scopes.filter { chat.sharing.choice($0) != .always }
        var text = "Once covers this chat, where Claude keeps it for your next questions. "
        text += "Always covers \((answer.kind?.title ?? "data").lowercased()) of \(names(asked)), including account names and whatever is added later."
        if asked.contains(where: { scope in accounts.contains { $0.id == scope.accountID } }) {
            text += " Until then Claude gets a type and number, such as Savings #2, in place of an account's name."
        }
        if !sendsAll { text += " With rows held back, Claude gets no totals." }
        return text
    }

    private func names(_ scopes: some Sequence<SharingScope>) -> String {
        let ids = Set(scopes.map(\.accountID))
        let names = accounts.filter { ids.contains($0.id) }.map(\.name)
        return names.isEmpty ? "your ledger" : names.formatted(.list(type: .and))
    }

    private var exactText: some View {
        Text(answer.text(sending: chosen)).font(.callout.monospaced()).textSelection(.enabled)
    }

    @ViewBuilder private var overview: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !answer.rows.isEmpty {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
                    ForEach(answer.rows) { row in
                        GridRow {
                            Toggle(row.line.name, isOn: Binding(get: { chosen.contains(row.id) }, set: { isOn in
                                if isOn { chosen.insert(row.id) } else { chosen.remove(row.id) }
                            }))
                            .labelsHidden()
                            Text(row.line.date).monospacedDigit().foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(chat.revealing(row.line.name))
                                Text(details(row.line)).font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            Text(row.line.amount).monospacedDigit().gridColumnAlignment(.trailing)
                        }
                    }
                }
                if sendsAll { Divider() }
            }
            if sendsAll {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(answer.outline(withoutRows: !answer.rows.isEmpty).enumerated()), id: \.offset) { _, line in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(chat.revealing(line.label)).fontWeight(line.value.isEmpty ? .semibold : .regular)
                            // An empty text would still take up a line below the heading.
                            if !line.value.isEmpty { Text(chat.revealing(line.value)).foregroundStyle(.secondary).monospacedDigit() }
                        }
                        .padding(.leading, CGFloat(line.level) * 14)
                    }
                }
            }
        }
        .textSelection(.enabled)
    }

    /// Everything else that is sent with a row.
    private func details(_ line: TransactionLine) -> String {
        ([line.type, chat.revealing(line.account)] + [line.category, line.merchant].compactMap { $0 } + (line.tags ?? [])).joined(separator: "  ·  ")
    }
}

/// Sets one choice for several kinds of data at once, or shows that they differ.
struct SharingPicker: View {
    let title: String
    let chat: ChatModel
    let scopes: [SharingScope]

    var body: some View {
        let choices = Set(scopes.map { chat.sharing.choice($0) })
        Picker(title, selection: Binding(get: { choices.count == 1 ? choices.first : nil }, set: { choice in
            if let choice { chat.setSharing(choice, for: scopes) }
        })) {
            if choices.count != 1 { Text("Mixed").tag(SharingChoice?.none) }
            Text("Ask").tag(SharingChoice?.some(.ask))
            Text("Always").tag(SharingChoice?.some(.always))
            Text("Never").tag(SharingChoice?.some(.never))
        }
    }
}
