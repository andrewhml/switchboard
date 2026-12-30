import Foundation

// Talks to the pad in its own format: JSON lines, cut into 64-byte reports. Every app that has the pad
// open sees every answer, so answers to ChatGPT or Input arrive here too and are skipped by ID.
final class PadLink {
    static let report = 6
    private static let channel: UInt8 = 2
    private static let room = 61

    var onNotify: (_ method: String, _ params: [String: Any]) -> Void = { _, _ in }
    // The pad normally answers within 0.1 seconds. After that a message is more likely lost than late.
    var answerTime = Duration.seconds(1)
    var tries = 3

    private let send: ([[UInt8]]) async -> Bool
    // Input and ChatGPT use IDs below 1000.
    private var nextID = 1000
    private var waiting: (id: Int, reply: CheckedContinuation<Data, Error>)?
    private var last: Task<Void, Never>?
    private var line: [UInt8] = []
    private var closed = false

    init(send: @escaping ([[UInt8]]) async -> Bool) { self.send = send }

    static func reports(_ text: String) -> [[UInt8]] {
        let bytes = Array(text.utf8)
        return stride(from: 0, to: bytes.count, by: room).map { start in
            let part = bytes[start..<min(start + room, bytes.count)]
            return [UInt8(report), channel, UInt8(part.count)] + part + [UInt8](repeating: 0, count: room - part.count)
        }
    }

    func receive(_ report: UnsafeBufferPointer<UInt8>) {
        guard report.count > 3, report[1] == Self.channel else { return }
        for byte in report[3..<min(3 + Int(report[2]), report.count)] {
            if byte != 10 { line.append(byte); continue }
            handle(Data(line))
            line.removeAll(keepingCapacity: true)
        }
    }

    private func handle(_ data: Data) {
        guard let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if let id = message["id"] as? Int {
            guard let current = waiting, current.id == id else { return }
            waiting = nil
            if let error = message["error"] {
                let text = (error as? [String: Any])?["message"] as? String
                return current.reply.resume(throwing: Problem(text ?? "The pad returned an error"))
            }
            return current.reply.resume(returning: data)
        }
        if let method = (message["m"] ?? message["method"]) as? String, message["result"] == nil {
            onNotify(method, (message["p"] ?? message["params"]) as? [String: Any] ?? [:])
        }
    }

    // One request at a time, answered with the pad's whole JSON line. `params` is JSON text. A lost message is sent again, which is safe because
    // every request used here sets or reads a value.
    @discardableResult
    func request(_ method: String, _ params: String = "null") async throws -> Data {
        nextID = nextID == 9999 ? 1000 : nextID + 1
        let id = nextID
        let reports = Self.reports(#"{"m":"\#(method)","p":\#(params),"id":\#(id)}"#)
        let before = last
        let mine = Task { () throws -> Data in
            await before?.value
            for _ in 0..<tries {
                guard !closed else { throw Problem("The pad disconnected") }
                do { return try await attempt(id, reports) } catch is Silence {}
            }
            throw Silence()
        }
        last = Task { _ = try? await mine.value }
        return try await mine.value
    }

    private func attempt(_ id: Int, _ reports: [[UInt8]]) async throws -> Data {
        let expiry = Task {
            try await Task.sleep(for: answerTime)
            fail(id, Silence())
        }
        defer { expiry.cancel() }
        return try await withCheckedThrowingContinuation { reply in
            waiting = (id, reply)
            Task { if await !send(reports) { fail(id, Silence()) } }
        }
    }

    private func fail(_ id: Int, _ error: Error) {
        guard let current = waiting, current.id == id else { return }
        waiting = nil
        current.reply.resume(throwing: error)
    }

    func close() {
        closed = true
        if let id = waiting?.id { fail(id, Problem("The pad disconnected")) }
    }
}

struct Silence: LocalizedError { var errorDescription: String? { "The pad is not answering" } }
