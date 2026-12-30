import Foundation

// A client for Work Louder Input's local WebSocket API: JSON-RPC 2.0, one request at a time.
// Follows the protocol of Work Louder's InputKit (https://github.com/worklouder/input-kit).
final class InputClient {
    struct Device: Decodable { var id: Int; var deviceType: String }
    struct DeviceInfo: Decodable {
        struct Status: Decodable { var selectedLayerIndex: Int? }
        var isUsbConnection: Bool
        var deviceStatus: Status?
    }
    struct Token: Codable { var applicationId: String; var token: String }

    var onKey: (_ id: String, _ action: String) -> Void = { _, _ in }
    var onDevices: () -> Void = {}
    var onInfo: (Int, DeviceInfo) -> Void = { _, _ in }
    var onClose: () -> Void = {}

    // Input gives the pad 10 seconds, then answers with an error. Longer silence means the connection is dead.
    static let answerTime = Duration.seconds(15)

    // By default macOS ends a connection's task after 7 days without reporting an error.
    static let session = {
        let settings = URLSessionConfiguration.default
        settings.timeoutIntervalForResource = 10 * 365 * 24 * 60 * 60
        return URLSession(configuration: settings)
    }()

    private let socket: URLSessionWebSocketTask
    private var closed = false
    private var nextID = 1
    private var waiting: (id: Int, reply: CheckedContinuation<Data, Error>)?
    private var last: Task<Void, Never>?
    // Input allows 65 requests per connection in 10 seconds, and 60 writes to a pad over USB or 40
    // over Bluetooth. These gaps stay under that.
    private var nextSend = ContinuousClock.now
    private var nextWrite = ContinuousClock.now
    private var usb = false

    private init(_ url: URL) {
        socket = Self.session.webSocketTask(with: url)
        socket.maximumMessageSize = 16 << 20
    }

    // Input listens on one loopback address, and which one has varied between versions.
    static func connect(to addresses: [String] = ["[::1]:19147", "127.0.0.1:19147"]) async throws -> InputClient {
        for address in addresses {
            let client = InputClient(URL(string: "ws://\(address)/input")!)
            if await client.open() { return client }
        }
        throw Problem("Could not connect to Input. Check that it is open and its WebSocket API is enabled")
    }

    private func open() async -> Bool {
        socket.resume()
        let socket = socket
        let timeout = Task { try await Task.sleep(for: .seconds(5)); socket.cancel() }
        defer { timeout.cancel() }
        let opened = await withCheckedContinuation { (reply: CheckedContinuation<Bool, Never>) in
            socket.sendPing { @Sendable error in reply.resume(returning: error == nil) }
        }
        if opened { Task { await listen() } } else { socket.cancel() }
        return opened
    }

    func close() {
        guard !closed else { return }
        socket.cancel(with: .normalClosure, reason: nil)
        finish()
    }

    private func finish() {
        guard !closed else { return }
        closed = true
        waiting?.reply.resume(throwing: Problem("The connection to Input closed"))
        waiting = nil
        onClose()
    }

    private func listen() async {
        while let message = try? await socket.receive() {
            if case .string(let text) = message { handle(Data(text.utf8)) }
        }
        finish()
    }

    private func handle(_ data: Data) {
        guard let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if let id = message["id"] as? Int {
            guard let current = waiting, current.id == id else { return }
            waiting = nil
            if let error = message["error"] as? [String: Any] {
                current.reply.resume(throwing: Problem(error["message"] as? String ?? "Input returned an error"))
            } else {
                current.reply.resume(returning: encode(message["result"] ?? NSNull()))
            }
            return
        }
        let params = message["params"] as? [String: Any] ?? [:]
        switch message["method"] as? String {
        case "keyTriggered":
            if let id = params["identifier"] as? String, let action = params["action"] as? String { onKey(id, action) }
        case "devicesUpdated":
            onDevices()
        case "deviceInfoChanged":
            guard let device = params["deviceId"] as? Int,
                  let info = try? JSONDecoder().decode(DeviceInfo.self, from: encode(params["deviceInfo"] ?? NSNull())) else { return }
            usb = info.isUsbConnection
            onInfo(device, info)
        default: break
        }
    }

    private func encode(_ value: Any) -> Data { (try? JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed)) ?? Data() }

    @discardableResult
    private func request(_ method: String, _ params: [String: Any]? = nil, write: Bool = false, timeout: Duration = answerTime) async throws -> Data {
        let id = nextID
        nextID += 1
        var frame: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method]
        frame["params"] = params
        let text = String(decoding: encode(frame), as: UTF8.self)
        let before = last
        let mine = Task { () throws -> Data in
            await before?.value
            try await Task.sleep(until: write ? max(nextSend, nextWrite) : nextSend, clock: .continuous)
            guard !closed else { throw Problem("The connection to Input closed") }
            nextSend = .now + .milliseconds(160)
            if write { nextWrite = .now + .milliseconds(usb ? 170 : 250) }
            let expiry = Task {
                try await Task.sleep(for: timeout)
                guard let current = waiting, current.id == id else { return }
                waiting = nil
                current.reply.resume(throwing: Problem("Input did not answer \(method) in time"))
                close()
            }
            defer { expiry.cancel() }
            return try await withCheckedThrowingContinuation { reply in
                waiting = (id, reply)
                socket.send(.string(text)) { @Sendable error in
                    guard let error else { return }
                    Task { @MainActor in self.fail(id, error) }
                }
            }
        }
        last = Task { _ = try? await mine.value }
        return try await mine.value
    }

    private func fail(_ id: Int, _ error: Error) {
        guard let current = waiting, current.id == id else { return }
        waiting = nil
        current.reply.resume(throwing: error)
    }

    // Input closes a connection that has not signed in after 30 seconds.
    func requestAuthorization() async throws -> Token {
        try JSONDecoder().decode(Token.self, from: await request("requestAuthorization", ["applicationName": "Switchboard"], timeout: .seconds(29)))
    }

    func authenticate(_ token: Token) async throws {
        try await request("authenticate", ["applicationId": token.applicationId, "token": token.token])
    }

    func pads(timeout: Duration = answerTime) async throws -> [Int] {
        try JSONDecoder().decode([Device].self, from: await request("getDevices", timeout: timeout)).filter { $0.deviceType == "codex_micro" }.map(\.id)
    }

    func deviceInfo(_ device: Int) async throws -> DeviceInfo {
        let info = try JSONDecoder().decode(DeviceInfo.self, from: await request("getDeviceInfo", ["deviceId": device]))
        usb = info.isUsbConnection
        return info
    }

    func selectLayer(_ device: Int, _ layer: Int) async throws {
        try await request("setActiveProfileLayer", ["deviceId": device, "profileIndex": 0, "layerIndex": layer], write: true)
    }

    func light(_ device: Int, _ identifier: String, _ look: Look) async throws {
        try await request("setKeyLighting", [
            "deviceId": device, "identifier": identifier, "isRegex": false, "speed": 0.35,
            "color": look.color, "brightness": look.brightness, "effect": look.effect,
        ], write: true)
    }

    func addLayer(_ device: Int, _ definition: [String: Any]) async throws {
        try await request("addLayer", ["deviceId": device, "profileIndex": 0, "definition": definition], write: true, timeout: .seconds(120))
    }
}
