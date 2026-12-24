import ClaudeForFoundationModels
import Foundation
import FoundationModels
import LedgerCore
import Observation
import SwiftUI

/// Something Claude asked for, waiting for the user's decision.
struct SharingRequest: Identifiable {
    let id = newID()
    let answer: LookupAnswer
    fileprivate let reply: CheckedContinuation<String, Never>
}

enum SharingDecision {
    case deny
    /// Sends these rows, or the whole answer if it has none.
    case once(rows: Set<String>)
    /// The same, and these rows never need asking about again.
    case alwaysRows(Set<String>)
    /// Sends everything, now and from now on, for the accounts and the kind of data in the request.
    case always
}

/// The conversations with Claude, and the answer being written.
@MainActor @Observable
final class ChatModel {
    private(set) var chats: [Chat] = []
    var selectedID: String?
    var draft = ""
    /// The answer so far, while one is on its way.
    private(set) var partial: String?
    private(set) var problem: String?
    /// What was behind `problem`, for `PERHAPS_ASK`.
    @ObservationIgnored private(set) var lastError: Error?
    /// The user has to agree before anything leaves the Mac.
    private(set) var isEnabled = UserDefaults.standard.bool(forKey: "claudeEnabled")
    private(set) var hasAccess = false
    /// What Claude is waiting to be allowed to see, oldest first.
    private(set) var requests: [SharingRequest] = []
    private(set) var sharing = Sharing()
    /// Decides in place of the user, for `PERHAPS_ASK` and tests.
    @ObservationIgnored var decider: ((LookupAnswer) -> SharingDecision)?

    @ObservationIgnored private let store: Store?
    /// nil when this copy of the app has no way to reach Claude.
    @ObservationIgnored private let claude: () -> ClaudeLanguageModel?
    @ObservationIgnored private let ledger: @MainActor () -> Snapshot?
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Kept between questions so that Claude remembers what it has looked up.
    @ObservationIgnored private var session: Session?

    private struct Session {
        let id: String
        let chatID: String
        let session: LanguageModelSession
        /// Everything from the ledger that is part of the conversation.
        var sources: Set<SharingScope>
    }

    init(store: Store?, claude: @escaping () -> ClaudeLanguageModel? = { ClaudeAccess.current?.model }, ledger: @escaping @MainActor () -> Snapshot?) {
        self.store = store
        self.claude = claude
        self.ledger = ledger
        do { chats = try store?.chats() ?? [] } catch { problem = error.localizedDescription }
        do { sharing = try store?.sharing() ?? Sharing() } catch { problem = error.localizedDescription }
        selectedID = chats.first?.id
    }

    var selected: Chat? { chats.first { $0.id == selectedID } }
    var isAnswering: Bool { partial != nil }
    /// The last question has no answer, because it failed or was stopped.
    var canRetry: Bool { !isAnswering && selected?.messages.last?.role == .user }

    // MARK: Access

    func setEnabled(_ enabled: Bool) {
        if !enabled { stop() }
        isEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "claudeEnabled")
        refreshAccess()
    }

    func refreshAccess() {
        hasAccess = claude() != nil
        session = nil
    }

    // MARK: Conversations

    func select(_ id: String?) {
        guard id != selectedID else { return }
        stop()
        problem = nil
        selectedID = id
    }

    func delete(_ id: String) {
        if id == selectedID { select(nil) }
        do {
            try store?.deleteChat(id)
            chats.removeAll { $0.id == id }
        } catch { problem = error.localizedDescription }
    }

    func ask(_ question: String) {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !isAnswering else { return }
        var chat = selected ?? Chat(question: question)
        chat.messages.append(ChatMessage(role: .user, text: question))
        guard keep(chat) else { return }
        selectedID = chat.id
        draft = ""
        answer()
    }

    func answer() {
        guard canRetry, let chat = selected, let question = chat.messages.last?.text else { return }
        problem = nil
        lastError = nil
        guard let claude = claude() else {
            hasAccess = false
            return
        }
        partial = ""
        task = Task {
            var text = ""
            var sources: Set<SharingScope> = []
            do {
                let session = self.session(for: chat, claude: claude)
                for try await snapshot in session.streamResponse(to: question) {
                    try Task.checkCancellation()
                    text = snapshot.content
                    partial = text
                }
                try Task.checkCancellation()
                sources = self.session?.sources ?? []
                guard !text.isEmpty else { throw LedgerError("Claude sent an empty answer.") }
            } catch {
                // Its memory may end halfway through an answer, so the next question starts from the saved messages.
                self.session = nil
                // A cancelled task no longer owns `partial`: `stop` has already cleared it.
                if Task.isCancelled { return }
                problem = ChatModel.explain(error)
                lastError = error
                partial = nil
                return
            }
            partial = nil
            // The chat may have been deleted meanwhile.
            guard var chat = chats.first(where: { $0.id == chat.id }) else { return }
            chat.messages.append(ChatMessage(role: .assistant, text: text, sources: sources))
            keep(chat)
        }
    }

    /// Waits for the answer being written, if there is one.
    func finish() async { await task?.value }

    /// Everything said and looked up since the session began.
    var transcript: Transcript? { session?.session.transcript }

    func stop() {
        guard isAnswering else { return }
        task?.cancel()
        task = nil
        session = nil
        partial = nil
        for request in requests { request.reply.resume(returning: ChatModel.refusal) }
        requests = []
    }

    @discardableResult
    private func keep(_ chat: Chat) -> Bool {
        do {
            try store?.save(chat)
        } catch {
            problem = error.localizedDescription
            return false
        }
        if let index = chats.firstIndex(where: { $0.id == chat.id }) { chats[index] = chat } else { chats.insert(chat, at: 0) }
        return true
    }

    // MARK: Permission

    nonisolated private static let refusal = #"{"error":"The user chose not to share this."}"#

    /// Every lookup goes through here. `sessionID` keeps one that was left running from an abandoned answer from getting anything.
    private func share(_ look: (Lookup) -> LookupAnswer, sessionID: String) async -> String {
        guard isAnswering, session?.id == sessionID else { return ChatModel.refusal }
        guard let snapshot = ledger() else { return #"{"error":"No ledger is open."}"# }
        // The labels Claude gets have to stay the same from now on.
        if sharing.number(snapshot.book.accounts.all) { changeSharing { _ in } }
        let answer = look(Lookup(snapshot, sharing: sharing))
        guard answer.needsApproval(sharing) else {
            session?.sources.formUnion(answer.scopes)
            return answer.text
        }
        if let decider { return settle(answer, decider(answer)) }
        return await withCheckedContinuation { requests.append(SharingRequest(answer: answer, reply: $0)) }
    }

    func decide(_ request: SharingRequest, _ decision: SharingDecision) {
        // A second click, or one after the answer was stopped, finds nothing.
        guard let index = requests.firstIndex(where: { $0.id == request.id }) else { return }
        requests.remove(at: index)
        request.reply.resume(returning: settle(request.answer, decision))
        // The new permission may cover others that are waiting.
        let covered = requests.filter { !$0.answer.needsApproval(sharing) }
        requests.removeAll { waiting in covered.contains { $0.id == waiting.id } }
        for other in covered { other.reply.resume(returning: settle(other.answer, .once(rows: Set(other.answer.rows.map(\.id))))) }
    }

    /// Returns the text to send: the very text the user was shown, whatever has happened to the ledger since.
    private func settle(_ answer: LookupAnswer, _ decision: SharingDecision) -> String {
        let text: String
        switch decision {
        case .deny: return ChatModel.refusal
        case .once(let rows): text = answer.text(sending: rows)
        case .alwaysRows(let rows):
            text = answer.text(sending: rows)
            changeSharing { $0.allowRows(answer.rows.filter { rows.contains($0.id) }) }
        case .always:
            text = answer.text
            changeSharing { $0.set(.always, for: answer.scopes) }
        }
        session?.sources.formUnion(answer.scopes)
        return text
    }

    func setSharing(_ choice: SharingChoice, for scopes: [SharingScope]) {
        var isWithdrawal = false
        changeSharing { isWithdrawal = $0.set(choice, for: scopes) }
        if isWithdrawal { forget() }
    }

    func forgetSharedRows() {
        changeSharing { $0.forgetRows() }
        forget()
    }

    /// Ends the running conversation, so that the next question starts without anything the user has taken back.
    private func forget() {
        stop()
        session = nil
    }

    private func changeSharing(_ change: (inout Sharing) -> Void) {
        change(&sharing)
        // Until it can be saved, the change counts while the app is open.
        do { try store?.save(sharing) } catch { problem = "Your choice could not be saved: \(error.localizedDescription)" }
    }

    /// Text from Claude, or on its way there, with the real names next to the labels. Only for showing.
    func revealing(_ text: String) -> String { sharing.revealing(text, ledger()?.book.sortedAccounts ?? []) }

    /// Whether some of this chat is no longer sent, because the user took a permission back.
    func hasForgottenPart(_ chat: Chat) -> Bool { chat.messages.contains { !sharing.allowsAgain($0) } }

    // MARK: Claude

    /// `chat` ends with the question about to be asked.
    private func session(for chat: Chat, claude: ClaudeLanguageModel) -> LanguageModelSession {
        if let session, session.chatID == chat.id { return session.session }
        let id = newID()
        let share: Share = { [weak self] look in await self?.share(look, sessionID: id) ?? ChatModel.refusal }
        let tools: [any Tool] = [AccountTypesTool(share: share), AccountsTool(share: share), BalanceSheetTool(share: share), HoldingsTool(share: share),
                                 IncomeStatementTool(share: share), BudgetTool(share: share), TransactionsTool(share: share)]
        let instructions = ChatPrompt.instructions(currency: ledger()?.book.currency ?? "USD", today: .today)
        func segments(_ text: String) -> [Transcript.Segment] { [.text(Transcript.TextSegment(content: text))] }
        var entries: [Transcript.Entry] = [
            .instructions(Transcript.Instructions(segments: segments(instructions), toolDefinitions: tools.map { Transcript.ToolDefinition(tool: $0) })),
        ]
        var sources: Set<SharingScope> = []
        var earlier = chat.messages.dropLast()[...]
        while let message = earlier.popFirst() {
            // A question that never got an answer is left out, so that the two sides keep taking turns.
            guard message.role == .user, let reply = earlier.first, reply.role == .assistant else { continue }
            earlier.removeFirst()
            guard sharing.allowsAgain(reply) else { continue }
            sources.formUnion(reply.sources)
            entries.append(.prompt(Transcript.Prompt(segments: segments(message.text))))
            entries.append(.response(Transcript.Response(assetIDs: [], segments: segments(reply.text))))
        }
        let created = LanguageModelSession(model: claude, tools: tools, transcript: Transcript(entries: entries))
        session = Session(id: id, chatID: chat.id, session: created, sources: sources)
        return created
    }

    static func explain(_ error: Error) -> String {
        switch error {
        case let error as LanguageModelSession.ToolCallError:
            return explain(error.underlyingError)
        case ClaudeError.attestationUnsupported:
            return "This Mac can't prove to Anthropic that Perhaps is genuine. Add your own API key in Settings > Claude."
        case ClaudeError.attestationFailed:
            return "Anthropic could not confirm that this copy of Perhaps is genuine. Check your connection and try again in a few minutes."
        case ClaudeError.missingCredential:
            return "Claude did not accept your API key. Check it in Settings > Claude."
        case LanguageModelError.rateLimited:
            return "Claude is busy, or has had too many questions for now. Try again in a few minutes."
        case LanguageModelError.contextSizeExceeded:
            return "This chat has become too long for Claude. Start a new one."
        case let error as URLError where [.notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
                                          .dataNotAllowed, .internationalRoamingOff].contains(error.code):
            return "Claude can't be reached. Check your internet connection and try again."
        default:
            return error.localizedDescription
        }
    }

    // MARK: Screenshots

    /// Shows made-up conversations without a store or a connection.
    func showSample(_ chat: Chat?) {
        stop()
        isEnabled = chat != nil
        hasAccess = chat != nil
        chats = chat.map { [$0] } ?? []
        selectedID = chat?.id
    }

    /// Shows the question whether an answer may be sent, which then goes nowhere. `showSample` takes it away again.
    func showSampleRequest(_ look: (Lookup) -> LookupAnswer) {
        guard let snapshot = ledger() else { return }
        sharing.number(snapshot.book.accounts.all)
        partial = ""
        let answer = look(Lookup(snapshot, sharing: sharing))
        Task { _ = await withCheckedContinuation { requests.append(SharingRequest(answer: answer, reply: $0)) } }
    }
}
