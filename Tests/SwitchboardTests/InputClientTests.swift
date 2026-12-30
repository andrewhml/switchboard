import Foundation
import Network
import Testing
@testable import SwitchboardCore

// Stands in for Input: takes connections and reads requests, but answers only when told to.
private final class FakeInput {
    var answers = true
    private(set) var port: UInt16 = 0
    private let listener: NWListener
    private var connections: [NWConnection] = []

    init() async throws {
        let options = NWProtocolWebSocket.Options()
        options.autoReplyPing = true
        let parameters = NWParameters.tcp
        parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { @Sendable connection in
            MainActor.assumeIsolated {
                self.connections.append(connection)
                connection.start(queue: .main)
                self.read(connection)
            }
        }
        await withCheckedContinuation { (ready: CheckedContinuation<Void, Never>) in
            listener.stateUpdateHandler = { @Sendable state in if case .ready = state { ready.resume() } }
            listener.start(queue: .main)
        }
        port = listener.port!.rawValue
    }

    func stop() {
        for connection in connections { connection.cancel() }
        listener.cancel()
    }

    private func read(_ connection: NWConnection) {
        connection.receiveMessage { @Sendable data, _, _, error in
            MainActor.assumeIsolated {
                guard error == nil, let data else { return }
                if self.answers, let request = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let id = request["id"] as? Int {
                    let reply = #"{"jsonrpc":"2.0","id":\#(id),"result":[{"id":7,"deviceType":"codex_micro"}]}"#
                    let context = NWConnection.ContentContext(identifier: "reply", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
                    connection.send(content: Data(reply.utf8), contentContext: context, completion: .idempotent)
                }
                self.read(connection)
            }
        }
    }
}

struct InputClientTests {
    @Test func `a connection that stops answering is closed, so the pad connects again`() async throws {
        let input = try await FakeInput()
        defer { input.stop() }
        let client = try await InputClient.connect(to: ["127.0.0.1:\(input.port)"])
        var closes = 0
        client.onClose = { closes += 1 }

        #expect(try await client.pads(timeout: .seconds(2)) == [7])
        #expect(closes == 0)

        input.answers = false
        await #expect(throws: Problem.self) { try await client.pads(timeout: .milliseconds(100)) }
        #expect(closes == 1)
    }

    @Test func `the connection has no 7-day limit`() {
        #expect(InputClient.session.configuration.timeoutIntervalForResource > 365 * 24 * 60 * 60)
    }
}
