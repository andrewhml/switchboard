import AppKit

protocol PadAPI: AnyObject {
    var ready: Bool { get }
    func light(_ slot: Int, _ look: Look) async throws
    func selectLayer(_ layer: Int) async throws
}

// What macOS provides, so tests can stand in for the pad.
protocol PadPort: AnyObject {
    var onArrive: () -> Void { get set }
    var onLeave: () -> Void { get set }
    var onReport: (UnsafeBufferPointer<UInt8>) -> Void { get set }
    func start()
    func stop()
    func open() throws
    func send(_ reports: [[UInt8]]) async -> Bool
}
extension PadDevice: PadPort {}

// Keeps a connection to the pad. `onReady` runs when it connects and when its layer changes.
public final class Pad: PadAPI {
    var onKey: (_ id: String, _ action: String) -> Void = { _, _ in }
    var onConnected: () -> Void = {}
    var onReady: () -> Void = {}
    var onGone: () -> Void = {}
    var onProblem: (String) -> Void = { _ in }
    var openApp: (String) -> Void = { path in
        NSWorkspace.shared.openApplication(at: URL(filePath: path), configuration: NSWorkspace.OpenConfiguration())
    }
    var retryAfter = Duration.seconds(2)
    var answerTime = Duration.seconds(1)

    private let port: PadPort
    private var link: PadLink?
    private var greeting: Task<Void, Never>?
    private var learning: Task<Void, Never>?
    private var layer: Int?
    // The pad names a pressed key by a number, and stores which name belongs to it.
    private var names: [Int: String] = [:]
    private var writes: [ContinuousClock.Instant] = []
    private(set) var ready = false

    init(port: PadPort) { self.port = port }
    public convenience init() { self.init(port: PadDevice()) }

    func start() {
        port.onArrive = { [weak self] in self?.greet() }
        port.onLeave = { [weak self] in self?.lose() }
        port.onReport = { [weak self] in self?.link?.receive($0) }
        port.start()
    }

    func stop() {
        lose()
        port.stop()
    }

    // After a sleep the pad can be connected and still not answer, so this asks until it does.
    private func greet() {
        lose()
        greeting = Task {
            while !Task.isCancelled {
                do {
                    try await hello()
                    greeting = nil
                    onConnected()
                    onReady()
                    return
                } catch {
                    if Task.isCancelled { return }
                    onProblem(error.localizedDescription)
                }
                try? await Task.sleep(for: retryAfter)
            }
        }
    }

    private func hello() async throws {
        link?.close()
        try port.open()
        let link = PadLink { [port] in await port.send($0) }
        link.answerTime = answerTime
        link.onNotify = { [weak self] in self?.notified($0, $1) }
        self.link = link
        let status = try await JSONDecoder().decode(Answer<Status>.self, from: link.request("device.status")).result
        names = try await readNames(link)
        try Task.checkCancellation()
        layer = status.layer_index
        ready = true
    }

    private func lose() {
        greeting?.cancel()
        greeting = nil
        link?.close()
        link = nil
        guard ready else { return }
        ready = false
        onGone()
    }

    private struct Answer<Result: Decodable>: Decodable { var result: Result }
    private struct Status: Decodable { var layer_index: Int }
    private struct Part: Decodable { var total_size: Int; var data: Data }

    private func readNames(_ link: PadLink) async throws -> [Int: String] {
        struct File: Decodable {
            struct Action: Decodable {
                struct Payload: Decodable { var id: String? }
                var type: String
                var payload: Payload?
            }
            var smartActions: [String: Action]
        }
        var (data, size) = (Data(), 1)
        while data.count < size {
            let answer = try await link.request("fs.readbin", #"{"file":"smart_actions.json","offset":\#(data.count),"len":384}"#)
            let part = try JSONDecoder().decode(Answer<Part>.self, from: answer).result
            guard !part.data.isEmpty else { throw Problem("The pad's key names could not be read") }
            size = part.total_size
            data += part.data
        }
        var names: [Int: String] = [:]
        for (key, action) in try JSONDecoder().decode(File.self, from: data).smartActions {
            if let number = Int(key.dropFirst(3)) { names[number] = action.type == "API" ? action.payload?.id ?? "" : "" }
        }
        return names
    }

    private func notified(_ method: String, _ params: [String: Any]) {
        switch method {
        case "kb.sa":
            guard let number = params["sa"] as? Int, let act = params["act"] as? Int, (0...2).contains(act) else { return }
            guard let name = names[number] else { return relearn() }
            if !name.isEmpty { onKey(name, ["release", "press", "click"][act]) }
        case "kb.pl":
            guard ready, let now = params["l"] as? Int, now != layer else { return }
            layer = now
            onReady()
        case "kb.sa.openapp":
            if let path = params["path"] as? String, path.hasSuffix(".app") { openApp(path) }
        default: break
        }
    }

    // An unknown key number means the layers were edited in Input since the pad connected.
    private func relearn() {
        guard let link, ready, learning == nil else { return }
        learning = Task {
            if let found = try? await readNames(link), link === self.link { names = found }
            learning = nil
        }
    }

    func selectLayer(_ wanted: Int) async throws {
        guard let link, ready, wanted != layer else { return }
        try await checked(link) { try await link.request("kb.pl.set", #"{"p":0,"l":\#(wanted)}"#) }
        // The pad also announces the change, but that message can get lost.
        guard link === self.link, layer != wanted else { return }
        layer = wanted
        onReady()
    }

    // Input allows 40 writes in 10 seconds over Bluetooth. Stay under that.
    func light(_ slot: Int, _ look: Look) async throws {
        writes.removeAll { $0 < .now - .seconds(10) }
        if writes.count >= 40 { try await Task.sleep(until: writes[0] + .seconds(10), clock: .continuous) }
        guard let link, ready, let number = names.first(where: { $0.value == "rex.agent.\(slot + 1)" })?.key else {
            throw Problem("The pad is not connected")
        }
        writes.append(.now)
        let params = #"{"sa":[\#(number)],"c":\#(look.color),"b":\#(look.brightness),"e":\#(look.effect),"s":0.35}"#
        try await checked(link) { try await link.request("kb.sa.rgb", params) }
    }

    // A pad that stops answering is connected afresh at once, rather than left until its next reconnect.
    private func checked(_ link: PadLink, _ work: () async throws -> Void) async throws {
        do { try await work() } catch let error as Silence {
            if link === self.link, ready { greet() }
            throw error
        }
    }
}
