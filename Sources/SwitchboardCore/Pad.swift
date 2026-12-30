import Foundation

// The pairing token stays in the Keychain. The `security` tool owns the entry, so a rebuilt app can
// still read it, and it goes in over stdin so it never shows up in the process list.
enum Keychain {
    private static let item = ["-s", "switchboard", "-a", "input-kit"]

    static func load() async -> InputClient.Token? {
        guard let text = try? await run("/usr/bin/security", ["find-generic-password"] + item + ["-w"]),
              let data = Data(base64Encoded: text) else { return nil }
        return try? JSONDecoder().decode(InputClient.Token.self, from: data)
    }

    static func save(_ token: InputClient.Token) async throws {
        let value = try JSONEncoder().encode(token).base64EncodedString()
        _ = try? await run("/usr/bin/security", ["-i"], input: "add-generic-password -U \(item.joined(separator: " ")) -w \(value)\n")
        if await load() == nil { throw Problem("The pairing token could not be saved to the Keychain") }
    }
}

protocol PadAPI: AnyObject {
    var ready: Bool { get }
    func light(_ slot: Int, _ look: Look) async throws
    func selectLayer(_ layer: Int) async throws
}

// Keeps a connection to the pad. `onReady` runs when it connects and when its layer changes.
public final class Pad: PadAPI {
    var onKey: (_ id: String, _ action: String) -> Void = { _, _ in }
    var onConnected: () -> Void = {}
    var onReady: () -> Void = {}
    var onGone: () -> Void = {}
    var onProblem: (String) -> Void = { _ in }

    private var client: InputClient?
    private var device: Int?
    private var layer: Int?
    private var retry: Task<Void, Error>?
    private var watch = PadWatch()
    private var watcher: Task<Void, Error>?
    private var delay = 2.0
    private var stopped = false
    private var writes: [ContinuousClock.Instant] = []

    public init() {}

    var ready: Bool { device != nil }

    func start() {
        Task { await open() }
        watcher = Task {
            while true {
                try await Task.sleep(for: .seconds(5))
                await unstick()
            }
        }
    }

    func stop() {
        stopped = true
        retry?.cancel()
        watcher?.cancel()
        client?.close()
    }

    private func open() async {
        guard let token = await Keychain.load() else {
            onProblem("Not paired yet. Run: switchboard pair")
            return again()
        }
        var opened: InputClient?
        do {
            let client = try await InputClient.connect()
            opened = client
            self.client = client
            client.onClose = { [weak self, weak client] in
                guard let self, let client, self.client === client else { return }
                self.client = nil
                self.watch.reset()
                self.lose()
                self.again()
            }
            client.onKey = { [weak self] in self?.onKey($0, $1) }
            client.onDevices = { [weak self] in
                Task { do { try await self?.findDevice() } catch { self?.onProblem(error.localizedDescription) } }
            }
            client.onInfo = { [weak self] device, info in
                guard let self, device == self.device, let layer = info.deviceStatus?.selectedLayerIndex, layer != self.layer else { return }
                self.layer = layer
                self.onReady()
            }
            try await client.authenticate(token)
            try await findDevice()
            delay = 2
        } catch {
            onProblem(error.localizedDescription)
            // Closing it schedules the next try. Without a connection there is nothing to close.
            if let opened { opened.close() } else { again() }
        }
    }

    private func findDevice() async throws {
        guard let client else { return }
        guard let found = try await client.pads().first else { return lose() }
        let info = try await client.deviceInfo(found)
        guard client === self.client else { return }
        device = found
        layer = info.deviceStatus?.selectedLayerIndex
        onConnected()
        onReady()
    }

    // Restarts Input when it has lost track of a pad that is connected to the Mac.
    private func unstick() async {
        guard let client, !InputApp.screenLocked else { return watch.reset() }
        guard let pad = InputApp.connectedPad(), watch.needsCheck(pad) else { return }
        guard let pads = try? await client.pads(), client === self.client else { return }
        if let device, !pads.contains(device) { lose() }
        guard watch.stuck(pad, listed: !pads.isEmpty), !InputApp.inFront else { return }
        watch.restarted()
        onProblem("Input does not list the connected pad. Restarting Input")
        do { try await InputApp.restart() } catch { onProblem(error.localizedDescription) }
    }

    private func lose() {
        guard device != nil else { return }
        device = nil
        onGone()
    }

    private func again() {
        guard !stopped else { return }
        retry?.cancel()
        let wait = delay
        delay = min(delay * 2, 30)
        retry = Task {
            try await Task.sleep(for: .seconds(wait))
            await open()
        }
    }

    func selectLayer(_ layer: Int) async throws {
        guard let client, let device else { return }
        do { try await client.selectLayer(device, layer) } catch { throw await checked(error) }
    }

    // The pad accepts 60 writes in 10 seconds over USB, shared with every other app. Stay under it.
    func light(_ slot: Int, _ look: Look) async throws {
        writes.removeAll { $0 < .now - .seconds(10) }
        if writes.count >= 50 { try await Task.sleep(until: writes[0] + .seconds(10), clock: .continuous) }
        guard let client, let device else { throw Problem("The pad is not connected") }
        writes.append(.now)
        do { try await client.light(device, "rex.agent.\(slot + 1)", look) } catch { throw await checked(error) }
    }

    // Input says when a pad arrives but not always when it leaves, such as when the Mac sleeps. A
    // failed write is the sign to look. `findDevice` picks it up again when Input reports it.
    private func checked(_ error: Error) async -> Error {
        if let client, let device, let found = try? await client.pads(), !found.contains(device), client === self.client { lose() }
        return error
    }
}
