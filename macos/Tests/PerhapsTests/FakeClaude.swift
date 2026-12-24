import Foundation
import Network

/// A local server that stands in for the Claude API. It gives its replies in order and keeps what it was asked.
final class FakeClaude: @unchecked Sendable {
    enum Reply {
        case text(String)
        /// Asks the app to run a tool. The input is JSON.
        case tool(String, input: String)
        case failure(Int, type: String, message: String)
        /// Sends the first words and then nothing more.
        case stall(String)
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "FakeClaude")
    private var replies: [Reply]
    private var received: [[String: Any]] = []

    init(_ replies: [Reply]) async throws {
        self.replies = replies
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.start(queue: self.queue)
            self.read(connection, Data())
        }
        await withCheckedContinuation { (ready: CheckedContinuation<Void, Never>) in
            listener.stateUpdateHandler = { [listener] state in
                guard case .ready = state else { return }
                listener.stateUpdateHandler = nil
                ready.resume()
            }
            listener.start(queue: queue)
        }
    }

    deinit { listener.cancel() }

    var url: URL { URL(string: "http://127.0.0.1:\(listener.port!.rawValue)")! }
    var requests: [[String: Any]] { queue.sync { received } }

    private func read(_ connection: NWConnection, _ data: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] more, _, isComplete, error in
            guard let self else { return }
            let data = data + (more ?? Data())
            if let body = self.body(data) {
                self.received.append((try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:])
                self.answer(connection)
            } else if !isComplete, error == nil {
                self.read(connection, data)
            }
        }
    }

    /// nil until the whole request has arrived.
    private func body(_ data: Data) -> Data? {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: data[..<end.lowerBound], as: UTF8.self).lowercased()
        let length = head.components(separatedBy: "\r\n").first { $0.hasPrefix("content-length:") }.flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
        let body = data[end.upperBound...]
        return body.count >= length ? Data(body) : nil
    }

    private func answer(_ connection: NWConnection) {
        let reply = replies.isEmpty ? .failure(500, type: "api_error", message: "No reply is left.") : replies.removeFirst()
        func json(_ value: Any) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: value), as: UTF8.self) }
        func event(_ type: String, _ fields: [String: Any]) -> String { "event: \(type)\ndata: \(json(fields.merging(["type": type]) { $1 }))\n\n" }
        func send(_ status: String, _ type: String, _ body: String, close: Bool = true) {
            let text = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nConnection: close\r\n\r\n" + body
            connection.send(content: Data(text.utf8), completion: .contentProcessed { _ in if close { connection.cancel() } })
        }
        let start = event("message_start", ["message": ["id": "msg_1", "type": "message", "role": "assistant", "model": "claude-opus-5-5", "content": [Any](),
                                                        "stop_reason": NSNull(), "stop_sequence": NSNull(), "usage": ["input_tokens": 1, "output_tokens": 1]]])
        func block(_ content: [String: Any], _ delta: [String: Any]) -> String {
            event("content_block_start", ["index": 0, "content_block": content]) + event("content_block_delta", ["index": 0, "delta": delta])
        }
        func end(_ reason: String) -> String {
            event("content_block_stop", ["index": 0]) + event("message_delta", ["delta": ["stop_reason": reason, "stop_sequence": NSNull()], "usage": ["output_tokens": 5]])
                + event("message_stop", [:])
        }
        switch reply {
        case .text(let text):
            send("200 OK", "text/event-stream", start + block(["type": "text", "text": ""], ["type": "text_delta", "text": text]) + end("end_turn"))
        case .tool(let name, let input):
            send("200 OK", "text/event-stream", start + block(["type": "tool_use", "id": "toolu_\(received.count)", "name": name, "input": [String: Any]()],
                                                             ["type": "input_json_delta", "partial_json": input]) + end("tool_use"))
        case .stall(let text):
            send("200 OK", "text/event-stream", start + block(["type": "text", "text": ""], ["type": "text_delta", "text": text])
                + String(repeating: event("content_block_delta", ["index": 0, "delta": ["type": "text_delta", "text": "."]]), count: 20), close: false)
        case .failure(let status, let type, let message):
            send("\(status) Error", "application/json", json(["type": "error", "error": ["type": type, "message": message]]))
        }
    }
}
