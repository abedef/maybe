import Foundation
import FoundationModels
import LedgerCore

/// Asks Claude one question, prints the answer or the whole error and quits. Set PERHAPS_ASK to the question to use it.
/// It works only when PERHAPS_FOLDER is set too, so that a script never reads the user's own ledger. An empty folder gets demo data.
@MainActor
enum Ask {
    static let question: String? = {
        let environment = ProcessInfo.processInfo.environment
        guard environment["PERHAPS_FOLDER"] != nil, let question = environment["PERHAPS_ASK"], !question.isEmpty else { return nil }
        return question
    }()

    static func run(_ question: String) {
        Task {
            let model = AppModel.shared
            if model.snapshot == nil {
                guard let book = try? DemoData.book(), model.open(book) else { fail("The demo data could not be saved.") }
            }
            while model.isUpdatingRates { try? await Task.sleep(for: .milliseconds(100)) }

            switch ClaudeAccess.current {
            case .appAttest: note("Access: App Attest")
            case .ownKey: note("Access: API key")
            case nil: fail("No access: there is no API key, and App Attest is not available in this build.")
            }
            let chat = model.chat
            // The ledger is not the user's own, so there is nobody to ask. What would be shown to them is printed instead.
            chat.decider = { answer in
                note("Shared: \(answer.text)")
                return .once(rows: Set(answer.rows.map(\.id)))
            }
            chat.select(nil)
            chat.ask(question)
            await chat.finish()
            if let error = chat.lastError { fail("\(chat.problem ?? "")\n\(String(reflecting: error))") }
            guard let answer = chat.selected?.messages.last, answer.role == .assistant else { fail(chat.problem ?? "There is no answer.") }
            for case .toolCalls(let calls) in chat.transcript ?? Transcript(entries: []) {
                for call in calls { note("Looked up: \(call.toolName) \(call.arguments.jsonString)") }
            }
            print(answer.text)
            exit(0)
        }
    }

    private static func note(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }

    private static func fail(_ text: String) -> Never {
        print(text)
        exit(1)
    }
}
