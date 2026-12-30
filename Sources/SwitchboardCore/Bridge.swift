import AppKit

public final class Bridge {
    private struct Host {
        var online = false
        var sessions: [Session] = []
        var pending = false
        var reading = false
    }
    private final class Run {
        let key: String?
        var done: Task<Bool, Never>!
        init(key: String?) { self.key = key }
    }

    var config: Config
    let pad: PadAPI
    let rex: RexAPI
    let legend: LegendAPI
    let savePins: ([Pin?]) -> Void
    let write: (String) -> Void
    var confirmFor = Duration.seconds(4)
    var retryAfter = Duration.seconds(2)
    private let repeatWindow = Duration.seconds(5)
    private let peekAfter = Duration.milliseconds(250)
    private let holdBackAfterFailure = Duration.seconds(5)

    private var hosts: [(name: String, state: Host)]
    var pins: [Pin?]
    var slots = [String?](repeating: nil, count: slotCount)
    var drawn = [Shown](repeating: Shown(), count: slotCount)
    private(set) var drawing: Task<Void, Never>?
    private(set) var switching: Task<Void, Never>?
    var app: String?
    var onScreen: String?
    private(set) var failedAt: ContinuousClock.Instant?

    private var stale = Set<Int>()
    private var dirty = false
    private var retry: Task<Void, Never>?
    private var seen: [String: Double] = [:]
    private var held: [Int: (shown: Shown, timer: Task<Void, Error>)] = [:]
    private var running: Run?
    private var lastPress: (key: String, at: ContinuousClock.Instant)?
    private var epoch = 0
    private var jump = 0
    private var jumps = 0
    private var accepting = false
    private var starDown = false
    private var peeking = false
    private var peekTimer: Task<Void, Error>?
    private var wantedLayer: Int?
    private var lastNote: String?
    private var stops: [() -> Void] = []

    init(config: Config, pad: PadAPI, rex: RexAPI, legend: LegendAPI, pins: [Pin?], savePins: @escaping ([Pin?]) -> Void, log: @escaping (String) -> Void) {
        (self.config, self.pad, self.rex, self.legend, self.pins, self.savePins, self.write) = (config, pad, rex, legend, pins, savePins, log)
        hosts = ([""] + config.hosts).map { ($0, Host()) }
    }

    public static func start(_ config: Config) -> Bridge {
        let (pad, rex) = (Pad(), Rex())
        let bridge = Bridge(config: config, pad: pad, rex: rex, legend: Legend(), pins: Config.loadPins(), savePins: Config.savePins, log: log)
        bridge.watch(pad, rex)
        return bridge
    }

    private func watch(_ pad: Pad, _ rex: Rex) {
        pad.onReady = { [self] in redraw() }
        pad.onConnected = { [self] in
            note("Pad connected")
            followApp()
        }
        pad.onProblem = { [self] in note("Pad: \($0)") }
        pad.onGone = { [self] in note("Pad disconnected") }
        pad.onKey = { [self] in key($0, $1) }
        pad.start()
        stops.append(pad.stop)
        for (host, _) in hosts {
            stops.append(rex.watchChanges(host) { [self] in changed(host) }.stop)
            changed(host)
        }
        let screen = rex.watchScreen { [self] in onScreen = $0; draw() }
        stops.append { screen.cancel() }
        Task {
            await rex.waitForPermission { note("Rex app: \($0)") }
            do {
                onScreen = try rex.currentSession()
                write("Rex app: reachable")
            } catch { write("Rex app: \(error.localizedDescription)") }
            draw()
        }
        if !config.layers.isEmpty { rex.watchFrontApp { [self] in app = $0; followApp() } }
        let refresh = Task { [self] in
            while true {
                try await Task.sleep(for: .seconds(20))
                for (host, _) in hosts { changed(host) }
            }
        }
        stops.append { refresh.cancel() }
        // The pad forgets its colors while the Mac sleeps.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { @Sendable _ in
            MainActor.assumeIsolated { self.redraw() }
        }
    }

    public func stop() {
        unpeek()
        for stop in stops { stop() }
    }

    private func note(_ text: String) {
        if text != lastNote { write(text) }
        lastNote = text
    }

    var sessions: [Session] { hosts.flatMap(\.state.sessions) }

    func find(_ key: String?) -> Session? { sessions.first { $0.key == key } }

    func put(_ host: String, _ sessions: [Session]) {
        guard let i = hosts.firstIndex(where: { $0.name == host }) else { return }
        hosts[i].state.online = true
        hosts[i].state.sessions = sessions
    }

    // Selects the layer for the app in front. It runs only when the app changes, so a layer picked by
    // hand stays until then. If apps change faster than the pad does, only the last one counts.
    func followApp() {
        wantedLayer = app.flatMap { config.layers[$0] } ?? config.layers["default"]
        guard wantedLayer != nil, switching == nil else { return }
        switching = Task {
            while let next = wantedLayer {
                wantedLayer = nil
                do { try await pad.selectLayer(next) } catch { note("Layer \(next): \(error.localizedDescription)") }
            }
            switching = nil
        }
    }

    // Several changes close together cause one read, plus one more if something changed meanwhile.
    private func changed(_ host: String) {
        let i = hosts.firstIndex { $0.name == host }!
        hosts[i].state.pending = true
        guard !hosts[i].state.reading else { return }
        hosts[i].state.reading = true
        Task {
            while hosts[i].state.pending {
                try? await Task.sleep(for: .milliseconds(80))
                hosts[i].state.pending = false
                await read(i)
            }
            hosts[i].state.reading = false
        }
    }

    private func read(_ i: Int) async {
        let host = hosts[i].name
        let place = "Rex \(host.isEmpty ? "on this Mac" : "on another machine")"
        do {
            let sessions = try await rex.snapshot(host)
            if !hosts[i].state.online { write("\(place): connected") }
            put(host, sessions)
        } catch {
            if hosts[i].state.online { write("\(place): lost (\(error.localizedDescription))") }
            hosts[i].state.online = false
            hosts[i].state.sessions = []
        }
        assign()
    }

    func assign() {
        let online = Set(hosts.filter(\.state.online).map(\.name))
        let next = assignSlots(previous: slots, pins: pins, sessions: sessions, online: online)
        slots = next.slots
        if next.pins != pins {
            pins = next.pins
            savePins(pins)
        }
        draw()
    }

    private func wanted(_ i: Int) -> Shown {
        let session = find(slots[i])
        return Shown(look: lookFor(session, seen: seen, onScreen: session != nil && session?.id == onScreen),
                     key: session?.key, pane: session.flatMap { urgentPane($0, seen: seen)?.id })
    }

    func redraw() {
        stale = Set(0..<slotCount)
        draw()
    }

    // `drawn` is what the user can see. It changes only once the pad has the new color, so a press
    // always means what the key was showing.
    func draw() {
        if peeking { legend.update(legendKeys) }
        dirty = true
        guard drawing == nil else { return }
        drawing = Task {
            await drawAll()
            drawing = nil
            if dirty, pad.ready { draw() }
        }
    }

    private func drawAll() async {
        while dirty, pad.ready {
            dirty = false
            for i in 0..<slotCount {
                let want = wanted(i)
                if !stale.contains(i), want.look == drawn[i].look {
                    drawn[i] = want
                    continue
                }
                do {
                    try await pad.light(i, want.look!)
                    stale.remove(i)
                    drawn[i] = want
                } catch {
                    note("Light \(i + 1): \(error.localizedDescription)")
                    stale.insert(i)
                    dirty = false
                    // One retry at a time. More would use up the writes the pad accepts and hold up the next press.
                    if retry == nil {
                        retry = Task {
                            try? await Task.sleep(for: retryAfter)
                            retry = nil
                            draw()
                        }
                    }
                    return
                }
            }
        }
    }

    private var legendKeys: [LegendKey?] {
        slots.indices.map { i in
            find(slots[i]).map { session in
                let look = lookFor(session, seen: seen)
                return LegendKey(label: session.host.isEmpty ? session.label : "\(session.label) (\(session.host))",
                                 color: look.color, dim: look.brightness < 0.5, pinned: pins[i] != nil, onScreen: session.id == onScreen)
            }
        }
    }

    func key(_ id: String, _ action: String) {
        if let slot = Int(id.replacingOccurrences(of: "rex.agent.", with: "")), id.hasPrefix("rex.agent."), (1...slotCount).contains(slot) {
            return agentKey(slot - 1, action)
        }
        switch (id, action) {
        case ("rex.next", _): star(action)
        case ("rex.next.now", "press"): next()
        case ("rex.accept", "press"): accept()
        default: break
        }
    }

    // Tap for the next waiting pane, hold to see which session is on which key.
    private func star(_ action: String) {
        peekTimer?.cancel()
        if action == "press" {
            starDown = true
            peekTimer = Task {
                try await Task.sleep(for: peekAfter)
                peeking = true
                if let corner = config.legend { legend.show(legendKeys, corner: corner) }
            }
        } else if action == "release", starDown {
            starDown = false
            if peeking { unpeek() } else { next() }
        }
    }

    private func unpeek() {
        peeking = false
        legend.hide()
    }

    // Tap to jump, hold to pin.
    private func agentKey(_ slot: Int, _ action: String) {
        if action == "press" {
            held[slot]?.timer.cancel()
            held[slot] = (drawn[slot], Task {
                try await Task.sleep(for: .milliseconds(config.holdMs))
                held[slot] = nil
                await pin(slot)
            })
        } else if action == "release", let hold = held.removeValue(forKey: slot) {
            hold.timer.cancel()
            press(hold.shown)
        }
    }

    // A quick second tap on the same key waits for the first, so it steps on from where that landed.
    // A tap on another key takes over at once.
    @discardableResult
    func press(_ shown: Shown) -> Task<Bool, Never> {
        let same = running.flatMap { $0.key == shown.key ? $0.done : nil }
        if same == nil { epoch += 1 }
        let mine = epoch
        let run = Run(key: shown.key)
        jumps += 1
        run.done = Task {
            defer {
                jumps -= 1
                if running === run { running = nil }
            }
            if let same { _ = await same.value }
            guard mine == epoch else { return false }
            return await open(shown)
        }
        running = run
        return run.done
    }

    private func open(_ shown: Shown) async -> Bool {
        guard var session = find(shown.key) else { return false }
        let now = ContinuousClock.now
        let repeated = lastPress.map { $0.key == session.key && now - $0.at < repeatWindow } ?? false
        lastPress = (session.key, now)
        jump += 1
        let mine = jump
        do {
            let at = try await rex.screen()
            let showing = at.front && at.session == session.id
            if showing, let pane = at.pane { session.focused = pane }
            let target = pressTarget(session, shown: shown.pane, onScreen: showing, repeated: repeated)
            guard mine == jump else { return false }
            switch target {
            case .nothing: return false
            case .session: return try await go(session, nil, mine)
            case .pane(let pane): return try await go(session, pane, mine, from: showing ? at.pane : nil)
            }
        } catch { return failed(mine, error.localizedDescription) }
    }

    @discardableResult
    func next() -> Task<Bool, Never> {
        epoch += 1
        jump += 1
        jumps += 1
        let mine = jump
        return Task {
            defer { jumps -= 1 }
            do {
                let at = try await rex.screen()
                let current = at.front ? at.pane : nil
                // The user is looking at this pane, so its finished work counts as opened.
                see(sessions.flatMap(\.panes).first { $0.id == current })
                guard mine == jump else { return false }
                if let target = nextPane(sessions, current: current, seen: seen) {
                    return try await go(target.session, target.pane, mine)
                }
                // Nothing is waiting: from another app, open Rex on the session it last showed.
                if !at.front { try await rex.openApp() }
                return !at.front
            } catch { return failed(mine, error.localizedDescription) }
        }
    }

    private func go(_ session: Session, _ pane: String?, _ mine: Int, from: String? = nil) async throws -> Bool {
        func tabsAway(_ id: String?) -> Int {
            guard let from = session.tabIndex(ofPane: id), let to = session.tabIndex(ofPane: pane) else { return 0 }
            return to - from
        }
        // Tabs change only in the app. Focusing a pane in another tab on the server can move the app's
        // tab as well, and a step on top of that would run on into the next session.
        let distance = tabsAway(from)
        if distance != 0 { try await rex.stepTabs(distance) } else if from == nil || pane == nil { try await rex.showSession(session.id) }
        var missing = "no answer in time"
        var (tabMoves, shows, focuses) = (distance != 0 ? 1 : 0, 0, 0)
        let began = ContinuousClock.now
        var lastTry = began
        while .now < began + confirmFor, mine == jump {
            let at = try await rex.screen()
            guard mine == jump else { break }
            let waited = .now - lastTry > confirmFor / 10
            if !at.front || at.session != session.id {
                missing = at.front ? "another session is showing" : "Rex is not in front"
                if shows < 2, at.front && tabMoves > shows || waited {
                    shows += 1
                    lastTry = .now
                    try await rex.showSession(session.id)
                    continue
                }
            } else if pane == nil || at.pane == pane {
                failedAt = nil
                onScreen = session.id
                see(session.panes.first { $0.id == pane })
                draw()
                return true
            } else if let pane {
                missing = "another pane has focus"
                let distance = tabsAway(at.pane)
                if distance != 0, tabMoves < 3 {
                    tabMoves += 1
                    lastTry = .now
                    try await rex.stepTabs(distance)
                    continue
                }
                // Rex can put its own last focus back while it brings a session up. Ask once more.
                if distance == 0, at.pane != nil, focuses == 0 || focuses == 1 && waited {
                    focuses += 1
                    lastTry = .now
                    try await rex.focusPane(session.host, session.id, pane)
                    continue
                }
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        return failed(mine, missing)
    }

    private func see(_ pane: Pane?) {
        if let pane, pane.state == "done" { seen[pane.id] = pane.at }
    }

    private func failed(_ mine: Int, _ reason: String) -> Bool {
        guard mine == jump else { return false }
        failedAt = .now
        write("Jump failed: \(reason)")
        return false
    }

    // Sends Enter only to the pane that is on screen right now. Anything uncertain drops the press.
    @discardableResult
    func accept() -> Task<Bool, Never> {
        if jumps > 0 || accepting || failedAt.map({ .now - $0 < holdBackAfterFailure }) ?? false { return Task { false } }
        accepting = true
        let before = jump
        return Task {
            defer { accepting = false }
            do {
                let at = try await rex.screen()
                guard at.front, let pane = at.pane, let session = sessions.first(where: { $0.id == at.session }) else { return false }
                guard try await rex.screen() == at, before == jump else { return false }
                try await rex.sendEnter(session.host, session.id, pane)
                return true
            } catch {
                write("Accept dropped: \(error.localizedDescription)")
                return false
            }
        }
    }

    private func pin(_ slot: Int) async {
        do {
            let at = try await rex.screen()
            guard at.front, let session = sessions.first(where: { $0.id == at.session }) else { return }
            pins = togglePin(pins, slot: slot, session: session)
            savePins(pins)
            let added = pins[slot] != nil
            if added { slots = slots.indices.map { $0 == slot ? session.key : slots[$0] == session.key ? nil : slots[$0] } }
            await drawing?.value
            for brightness in [1.0, 0] {
                try await pad.light(slot, Look(color: added ? 0xffffff : 0xff0033, brightness: brightness, effect: steady))
                try await Task.sleep(for: .milliseconds(120))
            }
        } catch { write("Pin: \(error.localizedDescription)") }
        stale.insert(slot)
        assign()
    }
}
