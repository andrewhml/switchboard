import Testing
@testable import SwitchboardCore

private func wait(_ ms: Int = 5) async { try? await Task.sleep(for: .milliseconds(ms)) }

// A fake Rex with real state. Like the real app, it keeps its own tab for each session: the server's
// focus picks the pane inside a tab, and stepTabs walks through the tabs of all sessions. Sometimes the
// app also follows the server's focus to another tab.
private final class FakeRex: RexAPI {
    weak var bridge: Bridge!
    var front = true
    var session = "home"
    var focused: [String: String] = [:]
    var tab: [String: Int] = [:]
    var moves = 0
    var focuses = 0
    var stuck = false
    var tabsStuck = false
    var forgetsFirstFocus = false
    var followsFocus = false
    var overshoots = 0
    var afterScreen: () -> Void = {}
    var sent: [[String]] = []
    var shown: [String] = []

    func pane(_ id: String) -> String? {
        guard let s = bridge.sessions.first(where: { $0.id == id }) else { return nil }
        let tab = s.tabs[tab[id] ?? 0]
        return s.panes.first { $0.id == focused[id] && $0.window == tab.id }?.id ?? tab.focused
    }

    func snapshot(_ host: String) async throws -> [Session] { [] }
    func screen() async throws -> Screen {
        let now = Screen(front: front, session: session, pane: front ? pane(session) : nil)
        afterScreen()
        await Task.yield()
        return now
    }
    func showSession(_ id: String) async throws {
        shown.append(id)
        if !stuck { (front, session) = (true, id) }
    }
    func openApp() async throws { front = true }
    func stepTabs(_ count: Int) async throws {
        moves += 1
        guard !tabsStuck else { return }
        let all = bridge.sessions.flatMap { s in s.tabs.indices.map { (s.id, $0) } }
        let now = all.firstIndex { $0 == (session, tab[session] ?? 0) }!
        let extra = overshoots > 0 ? count.signum() : 0
        overshoots -= 1
        let next = all[(now + count + extra + all.count) % all.count]
        (session, tab[next.0]) = next
    }
    func focusPane(_ host: String, _ id: String, _ pane: String) async throws {
        focuses += 1
        focused[id] = forgetsFirstFocus && focuses == 1 ? nil : pane
        if followsFocus, let index = bridge.sessions.first(where: { $0.id == id })?.tabIndex(ofPane: pane) { tab[id] = index }
    }
    func sendEnter(_ host: String, _ id: String, _ pane: String) async throws { sent.append([host, id, pane]) }
}

private final class FakePad: PadAPI {
    var ready = true
    var written: [Int] = []
    var selected: [Int] = []
    var blocked = false
    var failing = false
    var attempts = 0
    func light(_ slot: Int, _ look: Look) async throws {
        attempts += 1
        if failing { throw Problem("Device not found") }
        while blocked { await wait(1) }
        written.append(slot)
    }
    func selectLayer(_ layer: Int) async throws { await wait(2); selected.append(layer) }
}

private final class FakeLegend: LegendAPI {
    var events: [String] = []
    func show(_ keys: [LegendKey?], corner: String) { events.append("show \(keys.count) \(corner)") }
    func update(_ keys: [LegendKey?]) {}
    func hide() { events.append("hide") }
}

private struct Setup {
    let rex = FakeRex()
    let pad = FakePad()
    let legend = FakeLegend()
    let bridge: Bridge

    // Each pane sits in a tab of its own unless told otherwise.
    init(_ sessions: [Session]? = nil) async {
        var config = Config()
        (config.hosts, config.holdMs) = (["other"], 30)
        bridge = Bridge(config: config, pad: pad, rex: rex, legend: legend, pins: none, savePins: { _ in }, log: { _ in })
        bridge.confirmFor = .milliseconds(80)
        rex.bridge = bridge
        bridge.put("", sessions ?? [tabbed("home", ("h1", "working", 1)), tabbed("a", ("a1", "blocked", 1))])
        bridge.assign()
        await bridge.drawing?.value
    }

    func shown(_ id: String) -> Shown { bridge.drawn[bridge.slots.firstIndex(of: "|\(id)")!] }
}

private func tabbed(_ id: String, _ panes: (String, String?, Double)...) -> Session {
    session(id, panes.map { pane($0.0, $0.1, $0.2, tab: "tab-\($0.0)") }, tabs: panes.map { Tab(id: "tab-\($0.0)", focused: $0.0) })
}

struct BridgeTests {
    @Test func `a tap jumps to the waiting pane, then accept sends Enter there only`() async {
        let t = await Setup()
        #expect(await t.bridge.press(t.shown("a")).value)
        #expect(t.rex.session == "a")
        #expect(await t.bridge.accept().value)
        #expect(t.rex.sent == [["", "a", "a1"]])
    }

    @Test func `accept is dropped while jumping, after a failed jump, and when Rex is not in front`() async {
        let t = await Setup()
        t.rex.stuck = true
        let jump = t.bridge.press(t.shown("a"))
        #expect(await !t.bridge.accept().value)
        #expect(await !jump.value)
        #expect(await !t.bridge.accept().value)
        let away = await Setup()
        away.rex.front = false
        #expect(await !away.bridge.accept().value)
        #expect(t.rex.sent.isEmpty && away.rex.sent.isEmpty)
    }

    @Test func `accept is dropped if the screen changes while it checks`() async {
        let t = await Setup()
        t.rex.afterScreen = { t.rex.session = "a" }
        #expect(await !t.bridge.accept().value)
        #expect(t.rex.sent.isEmpty)
    }

    @Test func `accept is dropped if a jump starts while it checks`() async {
        let t = await Setup()
        t.rex.afterScreen = { t.rex.afterScreen = {}; t.bridge.next() }
        #expect(await !t.bridge.accept().value)
        #expect(t.rex.sent.isEmpty)
    }

    @Test func `accept on another machine names that machine`() async {
        let t = await Setup()
        var remote = tabbed("r", ("r1", "blocked", 1))
        remote.host = "other"
        t.bridge.put("other", [remote])
        t.rex.session = "r"
        #expect(await t.bridge.accept().value)
        #expect(t.rex.sent == [["other", "r", "r1"]])
    }

    @Test func `accept goes to the pane on screen, not to the pane the server has focused`() async {
        let t = await Setup([tabbed("home", ("h1", "blocked", 1), ("h2", "blocked", 1))])
        t.rex.focused["home"] = "h2"
        #expect(await t.bridge.accept().value)
        #expect(t.rex.sent == [["", "home", "h1"]])
    }

    @Test func `a press means what the key showed until the new color is on the pad`() async {
        let t = await Setup()
        t.pad.blocked = true
        t.bridge.put("", [tabbed("home", ("h1", "working", 1)), tabbed("a", ("a1", "done", 1), ("a2", "error", 1))])
        t.bridge.assign()
        await wait()
        #expect(t.shown("a").pane == "a1")
        #expect(await t.bridge.press(t.shown("a")).value)
        #expect(t.rex.pane("a") == "a1")
        t.pad.blocked = false
        await t.bridge.drawing?.value
        #expect(t.shown("a").pane == "a2")
    }

    @Test func `one waiting pane replacing another changes the target without a write`() async {
        let t = await Setup()
        t.pad.written = []
        t.bridge.put("", [tabbed("home", ("h1", "working", 1)), tabbed("a", ("a1", "working", 1), ("a2", "blocked", 1))])
        t.bridge.assign()
        await t.bridge.drawing?.value
        #expect(t.pad.written.isEmpty)
        #expect(t.shown("a").pane == "a2")
    }

    @Test func `a quick double tap opens the session, then steps to its next tab`() async {
        let t = await Setup([tabbed("home", ("h1", "working", 1)), tabbed("a", ("a1", "done", 2), ("a2", "done", 1))])
        let shown = t.shown("a")
        let taps = [t.bridge.press(shown), t.bridge.press(shown)]
        for tap in taps { #expect(await tap.value) }
        #expect(t.rex.pane("a") != shown.pane)
    }

    @Test func `inside the session on screen, every tap is one step, however quick`() async {
        let t = await Setup([tabbed("home", ("h1", "working", 1), ("h2", "done", 1), ("h3", "idle", 1))])
        let shown = Shown(key: "|home", pane: "h1")
        for tap in [t.bridge.press(shown), t.bridge.press(shown)] { #expect(await tap.value) }
        #expect(t.rex.pane("home") == "h3")
        #expect(await t.bridge.press(shown).value)
        #expect(t.rex.pane("home") == "h1")
    }

    @Test func `a tap on another key cancels waiting taps`() async {
        let t = await Setup()
        let taps = [t.bridge.press(t.shown("a")), t.bridge.press(t.shown("a")), t.bridge.press(t.shown("home"))]
        _ = await taps[0].value
        #expect(await !taps[1].value)
        #expect(await taps[2].value)
        #expect(t.rex.session == "home")
    }

    @Test func `a jump asks again when Rex puts its old focus back`() async {
        let a = session("a", [pane("a0", tab: "t"), pane("a1", "blocked", 1, tab: "t")], tabs: [Tab(id: "t", focused: "a0")])
        let t = await Setup([tabbed("home", ("h1", "working", 1)), a])
        t.rex.forgetsFirstFocus = true
        #expect(await t.bridge.next().value)
        #expect(t.rex.focuses == 2)
        #expect(t.rex.moves == 0)
    }

    @Test func `a jump gives up instead of circling when the tab never changes`() async {
        let t = await Setup([tabbed("home", ("h1", "working", 1)), tabbed("a", ("a1", nil, 0), ("a2", "blocked", 1))])
        t.rex.tabsStuck = true
        #expect(await !t.bridge.next().value)
        #expect(t.rex.moves == 3)
    }

    @Test func `tapping again stays in the session when the app also follows the server's focus`() async {
        let t = await Setup([tabbed("home", ("h1", "working", 1)), tabbed("a", ("a1", "done", 2), ("a2", nil, 0)), tabbed("b", ("b1", "idle", 1))])
        t.rex.followsFocus = true
        let shown = t.shown("a")
        #expect(await t.bridge.press(shown).value)
        #expect(t.rex.pane("a") == "a1")
        #expect(await t.bridge.press(shown).value)
        #expect(t.rex.session == "a" && t.rex.pane("a") == "a2")
    }

    @Test func `a tab change that lands in another session comes back`() async {
        let t = await Setup([tabbed("home", ("h1", "working", 1)), tabbed("a", ("a1", "done", 2), ("a2", nil, 0)), tabbed("b", ("b1", "idle", 1))])
        let shown = t.shown("a")
        #expect(await t.bridge.press(shown).value)
        t.rex.overshoots = 1
        #expect(await t.bridge.press(shown).value)
        #expect(t.rex.session == "a" && t.rex.pane("a") == "a2")
    }

    @Test func `holding star shows the key map without jumping, and a tap jumps`() async {
        let t = await Setup()
        t.bridge.key("rex.next", "press")
        await wait(330)
        t.bridge.key("rex.next", "release")
        await wait(20)
        #expect(t.legend.events == ["show 6 bottom-right", "hide"])
        #expect(t.rex.shown.isEmpty)
        t.bridge.key("rex.next", "press")
        t.bridge.key("rex.next", "release")
        await wait(50)
        #expect(t.rex.shown == ["a"])
    }

    @Test func `fast app switching ends on the last app, and unlisted apps change nothing`() async {
        let t = await Setup()
        t.bridge.config.layers = ["chat": 1, "rex": 3]
        for app in ["chat", "rex", "chat", "rex"] {
            t.bridge.app = app
            t.bridge.followApp()
        }
        await t.bridge.switching?.value
        #expect(t.pad.selected.last == 3)
        let count = t.pad.selected.count
        t.bridge.app = "other"
        t.bridge.followApp()
        await wait(10)
        #expect(t.pad.selected.count == count)
        t.bridge.config.layers["default"] = 2
        t.bridge.followApp()
        await t.bridge.switching?.value
        #expect(t.pad.selected.last == 2)
    }

    @Test func `holding pins the session on screen and does not jump`() async {
        let t = await Setup()
        t.bridge.key("rex.agent.5", "press")
        await wait(60)
        t.bridge.key("rex.agent.5", "release")
        await wait(400)
        #expect(t.bridge.pins[4]?.key == "|home")
        #expect(t.bridge.slots.filter { $0 == "|home" }.count == 1)
        #expect(t.bridge.slots[4] == "|home")
        #expect(t.rex.shown.isEmpty)
    }

    @Test func `star reaches a waiting session that has no key`() async {
        let t = await Setup()
        t.bridge.slots = empty
        #expect(await t.bridge.next().value)
        #expect(t.rex.session == "a")
    }

    @Test func `after a reconnect every key is written again`() async {
        let t = await Setup()
        t.pad.written = []
        t.bridge.redraw()
        await t.bridge.drawing?.value
        #expect(t.pad.written == [0, 1, 2, 3, 4, 5])
    }

    @Test func `a pad that fails gets one retry at a time, and every light once it answers`() async {
        let t = await Setup()
        t.bridge.retryAfter = .milliseconds(40)
        t.pad.failing = true
        for _ in 0..<15 {
            t.bridge.redraw()
            await wait(3)
        }
        t.pad.attempts = 0
        await wait(210)
        #expect((1...6).contains(t.pad.attempts))
        t.pad.failing = false
        t.pad.written = []
        await wait(80)
        #expect(t.pad.written == [0, 1, 2, 3, 4, 5])
    }

    @Test func `star puts waiting panes first, opens each finished pane once, then does nothing`() async {
        var c = tabbed("c", ("c1", "blocked", 9))
        let rest = [tabbed("home", ("h1", "done", 1)), tabbed("a", ("a1", "done", 5)), tabbed("b", ("b1", "done", 3))]
        let t = await Setup(rest + [c])
        var visited: [String] = []
        for _ in 0..<4 {
            _ = await t.bridge.next().value
            visited.append(t.rex.session)
        }
        #expect(visited == ["c", "b", "c", "a"])
        c.panes[0].state = "working"
        t.bridge.put("", rest + [c])
        #expect(await !t.bridge.next().value)
        #expect(t.rex.session == "a")
    }

    @Test func `with nothing waiting, star opens Rex where it was, and does nothing inside Rex`() async {
        let t = await Setup([tabbed("home", ("h1", "working", 1)), tabbed("a", ("a1", "idle", 1))])
        (t.rex.front, t.rex.session) = (false, "a")
        #expect(await t.bridge.next().value)
        #expect(t.rex.front && t.rex.session == "a")
        #expect(await !t.bridge.next().value)
        #expect(t.rex.shown.isEmpty)
    }
}
