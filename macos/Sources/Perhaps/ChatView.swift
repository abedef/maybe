import LedgerCore
import SwiftUI

struct ChatView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let chat = model.chat
        Group {
            if !chat.isEnabled {
                ConsentView(chat: chat)
            } else if !chat.hasAccess {
                ContentUnavailableView {
                    Label("Claude isn't set up", systemImage: "key")
                } description: {
                    Text("This copy of Perhaps has no access of its own. Add your Claude API key to use the chat.")
                } actions: {
                    SettingsLink { Text("Open Settings…") }
                }
            } else {
                Conversation(chat: chat)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(chat.isEnabled ? (chat.selected?.title ?? "New Chat") : "Claude")
        .toolbar {
            if chat.isEnabled {
                Menu {
                    ForEach(chat.chats) { item in
                        Toggle(item.title, isOn: Binding(get: { item.id == chat.selectedID }, set: { _ in chat.select(item.id) }))
                    }
                } label: { Label("Earlier Chats", systemImage: "clock.arrow.circlepath") }
                    .help("Earlier chats")
                    .disabled(chat.chats.isEmpty)
                Button { if let id = chat.selectedID { chat.delete(id) } } label: { Label("Delete Chat", systemImage: "trash") }
                    .help("Delete this chat")
                    .disabled(chat.selected == nil)
                Button { chat.select(nil) } label: { Label("New Chat", systemImage: "square.and.pencil") }
                    .help("New chat")
                    .disabled(chat.selected == nil)
            }
        }
        .onAppear { if chat.isEnabled && !chat.hasAccess { chat.refreshAccess() } }
        .sheet(item: Binding(get: { chat.requests.first }, set: { _ in })) { request in
            SharingView(chat: chat, request: request, accounts: model.snapshot?.book.sortedAccounts ?? []).id(request.id)
        }
    }
}

private struct ConsentView: View {
    let chat: ChatModel

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "bubble.left.and.text.bubble.right").font(.system(size: 44)).foregroundStyle(Color.accentColor)
            Text("Ask Claude about your money").font(.title2.weight(.semibold))
            Text("""
                To answer, Claude looks things up in your ledger. Before anything from it is sent to Anthropic, Perhaps shows you exactly \
                what, and you allow it once, always or not at all. It always knows how many accounts you have and their types, such as savings or loan, \
                but gets a number in place of each name until you open the account. Claude can't change anything in your ledger.
                """)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Turn On Claude") { chat.setEnabled(true) }.buttonStyle(.borderedProminent).controlSize(.large)
            Text("What you type is sent as it is. You can turn this off in Settings.").font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: 440)
        .padding()
    }
}

private struct Conversation: View {
    @Bindable var chat: ChatModel
    @FocusState private var isTyping: Bool

    private static let suggestions = [("chart.line.uptrend.xyaxis", "Evaluate my investment portfolio"),
                                      ("creditcard", "Show my spending insights for this month"),
                                      ("exclamationmark.triangle", "Find unusual patterns in my spending")]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                if let selected = chat.selected {
                    if chat.hasForgottenPart(selected) {
                        Label("Claude no longer sees some of this chat, because you took back a permission it relied on.", systemImage: "eye.slash")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(selected.messages) { MessageView(text: $0.role == .user ? $0.text : chat.revealing($0.text), role: $0.role) }
                    if let partial = chat.partial {
                        if !partial.isEmpty { MarkdownView(text: chat.revealing(partial)) }
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            if !chat.requests.isEmpty { Text("Waiting for your permission…").foregroundStyle(.secondary) }
                            else if partial.isEmpty { Text("Thinking…").foregroundStyle(.secondary) }
                        }
                    }
                } else {
                    suggestions
                }
                if let problem = chat.problem {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(Color.loss).textSelection(.enabled)
                }
                if chat.canRetry { Button("Try Again") { chat.answer() } }
            }
            .frame(maxWidth: 720)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(chat.selected == nil ? .top : .bottom)
        // A short chat starts at the top; only a long one opens at its end.
        .defaultScrollAnchor(.top, for: .alignment)
        .safeAreaInset(edge: .bottom, spacing: 0) { composer }
        .onAppear { isTyping = true }
        .onChange(of: chat.selectedID) { isTyping = true }
    }

    private var suggestions: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("What would you like to know?").font(.title2.weight(.semibold))
            ForEach(Conversation.suggestions, id: \.1) { symbol, question in
                Button { chat.ask(question) } label: { Label(question, systemImage: symbol) }.buttonStyle(.bordered).buttonBorderShape(.capsule)
            }
        }
        .padding(.top, 40)
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("Ask about your accounts, spending or net worth", text: $chat.draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...8)
                .focused($isTyping)
                .onSubmit { chat.ask(chat.draft) }
            if chat.isAnswering {
                Button { chat.stop() } label: { Label("Stop", systemImage: "stop.circle.fill") }.help("Stop")
            } else {
                Button { chat.ask(chat.draft) } label: { Label("Send", systemImage: "arrow.up.circle.fill") }
                    .help("Send")
                    .disabled(chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .imageScale(.large)
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
        .frame(maxWidth: 720)
        .padding(16)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }
}

private struct MessageView: View {
    let text: String
    let role: ChatMessage.Role

    var body: some View {
        switch role {
        case .user:
            Text(text)
                .textSelection(.enabled)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 14))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.leading, 80)
        case .assistant:
            MarkdownView(text: text)
        }
    }
}

struct MarkdownView: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(MarkdownBlock.parse(text).enumerated()), id: \.offset) { _, block in view(block) }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func view(_ block: MarkdownBlock) -> some View {
        switch block {
        case .heading(let text): Text(inline(text)).font(.headline).padding(.top, 4)
        case .paragraph(let text): Text(inline(text))
        case .item(let marker, let level, let text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(marker).foregroundStyle(.secondary).monospacedDigit()
                Text(inline(text))
            }
            .padding(.leading, CGFloat(level) * 18)
        case .table(let header, let rows):
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 7) {
                GridRow { ForEach(header.indices, id: \.self) { Text(inline(header[$0])).fontWeight(.semibold) } }
                ForEach(rows.indices, id: \.self) { row in
                    Divider().gridCellUnsizedAxes(.horizontal)
                    GridRow { ForEach(header.indices, id: \.self) { Text(inline(rows[row][$0])).monospacedDigit() } }
                }
            }
        case .code(let text): Text(text).font(.callout.monospaced())
        }
    }

    private func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }
}

struct ClaudeSettings: View {
    let chat: ChatModel
    let book: Book
    @State private var key = ""
    @State private var hasKey = false
    @State private var problem: String?

    var body: some View {
        Form {
            Section {
                Toggle("Chat with Claude", isOn: Binding(get: { chat.isEnabled }, set: { chat.setEnabled($0) }))
            } footer: {
                FormNote("Your questions are sent to Anthropic. Data from your ledger is sent only as you allow below. Claude can't change your ledger.")
            }
            Section {
                SharingPicker(title: "All accounts", chat: chat, scopes: book.sortedAccounts.flatMap(scopes)).fontWeight(.medium)
                ForEach(book.sortedAccounts) { account in
                    DisclosureGroup {
                        ForEach(SharedKind.allCases.filter { $0.applies(to: account) }) { kind in
                            SharingPicker(title: kind.title, chat: chat, scopes: [SharingScope(account.id, kind)])
                        }
                    } label: {
                        SharingPicker(title: account.name, chat: chat, scopes: scopes(account))
                    }
                }
                if chat.sharing.rowCount > 0 {
                    LabeledContent("Single transactions always allowed: \(chat.sharing.rowCount)") { Button("Forget Them") { chat.forgetSharedRows() } }
                }
            } header: {
                Text("What Claude may see")
            } footer: {
                FormNote("Ask shows you the exact data each time. Never also leaves the account out of totals and net worth. Claude always sees the type of each account, such as Savings #2, but its name only with data you set to Always. If you take a permission back, earlier answers that used that data are not sent again. What was already sent can't be recalled.")
            }
            Section {
                if hasKey {
                    LabeledContent("Your API key") { Button("Remove") { save(nil) } }
                } else {
                    SecureField("Your API key", text: $key, prompt: Text(verbatim: "sk-ant-…")).onSubmit { save(key) }
                    Button("Save Key") { save(key) }.disabled(key.isEmpty)
                }
                if let problem { Text(problem).foregroundStyle(Color.loss) }
            } footer: {
                FormNote("Only needed if this copy of Perhaps has no access of its own. It is kept in your keychain, and its use is billed to your Anthropic account.")
            }
        }
        .formStyle(.grouped)
        .onAppear { hasKey = APIKey.load() != nil }
    }

    private func scopes(_ account: Account) -> [SharingScope] { SharedKind.allCases.filter { $0.applies(to: account) }.map { SharingScope(account.id, $0) } }

    private func save(_ value: String?) {
        do {
            try APIKey.save(value?.trimmingCharacters(in: .whitespacesAndNewlines))
            problem = nil
        } catch { problem = error.localizedDescription }
        key = ""
        hasKey = APIKey.load() != nil
        chat.refreshAccess()
    }
}
