import Foundation
import Testing
@testable import SwitchboardCore

func pane(_ id: String, _ state: String? = nil, _ at: Double = 0, tab: String = "w") -> Pane { Pane(id: id, window: tab, state: state, at: at) }
func session(_ id: String, _ panes: [Pane], tabs: [Tab]? = nil, focused: String? = nil) -> Session {
    Session(host: "", id: id, label: id, panes: panes, tabs: tabs ?? [Tab(id: "w", focused: panes.first?.id)], focused: focused ?? panes.first?.id)
}
let none = [Pin?](repeating: nil, count: slotCount)
let empty = [String?](repeating: nil, count: slotCount)

struct RulesTests {
    @Test func `a task waiting for the user outranks the program's own report`() {
        #expect(paneStatus([["state": "done"], ["id": "x", "state": "working"]]).state == "done")
        #expect(paneStatus([["state": "working"], ["id": "x", "state": "blocked"]]).state == "blocked")
        #expect(paneStatus(nil).state == nil)
    }

    @Test func `times keep their order down to the fraction, in any time zone`() {
        #expect(parseTime("2026-01-02T03:04:05Z") == 1767323045)
        #expect(abs(parseTime("2026-01-02T03:04:05.123456789Z") - 1767323045.123456) < 0.001)
        #expect(abs(parseTime("2026-01-01T22:04:05.5-05:00") - 1767323045.5) < 0.001)
        #expect(parseTime(nil) == 0)
        #expect(parseTime("soon") == 0)
    }

    @Test func `snapshot panes follow tab order, and empty Lua tables are accepted`() throws {
        let json = #"{"sessions":[{"id":"s","active":"w2","windows":[{"id":"w1","focused":"a"},{"id":"w2","focused":"b"}],"blocks":[{"id":"b","window":"w2","records":{}},{"id":"a","window":"w1"}]}]}"#
        let s = readSnapshot(host: "h", try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]))[0]
        #expect(s.key == "h|s")
        #expect(s.focused == "b")
        #expect(s.panes.map(\.id) == ["a", "b"])
        #expect(readSnapshot(host: "", ["sessions": [String: Any]()]).isEmpty)
    }

    @Test func `a key shows its most urgent pane, and an opened finished pane turns white`() {
        #expect(urgentPane(session("s", [pane("a", "working"), pane("b", "blocked", 9), pane("c", "blocked", 3)]))?.id == "c")
        let done = session("d", [pane("a", "done", 5)])
        #expect(urgentPane(done, seen: ["a": 5])?.state == "idle")
        #expect(urgentPane(done, seen: ["a": 4])?.state == "done")
        #expect(lookFor(nil).brightness == 0)
    }

    @Test func `keys stay put when activity changes`() {
        let (a, b) = (session("a", [pane("1", "idle", 1)]), session("b", [pane("2", "idle", 9)]))
        let next = assignSlots(previous: ["|a", "|b", nil, nil, nil, nil], pins: none, sessions: [b, a], online: [""])
        #expect(next.slots == ["|a", "|b", nil, nil, nil, nil])
    }

    @Test func `a waiting session takes the least recently active free key, never a pinned or waiting one`() {
        let sessions = ["a", "b", "c", "d", "e", "f"].enumerated().map { i, id in session(id, [pane(id, i == 1 ? "blocked" : "idle", Double(i + 1))]) }
        var pins = none
        pins[0] = Pin(key: "|a", host: "")
        let next = assignSlots(previous: sessions.map(\.key), pins: pins, sessions: sessions + [session("z", [pane("z", "blocked", 50)])], online: [""])
        #expect(next.slots == ["|a", "|b", "|z", "|d", "|e", "|f"])
    }

    @Test func `a pin survives its machine going offline and ends when the session closes`() {
        var pins = none
        pins[0] = Pin(key: "h|s", host: "h")
        #expect(assignSlots(previous: empty, pins: pins, sessions: [], online: [""]).pins[0]?.key == "h|s")
        #expect(assignSlots(previous: empty, pins: pins, sessions: [], online: ["", "h"]).pins[0] == nil)
    }

    @Test func `pinning moves a session, and pinning it again removes the pin`() {
        let s = session("s", [])
        var pins = none
        pins[0] = Pin(key: "|s", host: "")
        let moved = togglePin(pins, slot: 2, session: s)
        #expect(moved[0] == nil)
        #expect(moved[2]?.key == "|s")
        #expect(togglePin(moved, slot: 2, session: s)[2] == nil)
    }

    @Test func `the first press opens the pane the key showed, or nothing if it is gone`() {
        let s = session("s", [pane("a", "blocked", 1), pane("b", "blocked", 2)])
        #expect(pressTarget(s, shown: "b", onScreen: false) == .pane("b"))
        #expect(pressTarget(s, shown: "old", onScreen: false) == .nothing)
        #expect(pressTarget(s, shown: nil, onScreen: false) == .session)
    }

    @Test func `pressing again steps through tabs, at the waiting or last used pane, and wraps`() {
        let panes = [pane("a", "working", tab: "t1"), pane("split", tab: "t1"), pane("sh", tab: "t2"), pane("b", "done", tab: "t3"), pane("c", "blocked", tab: "t3")]
        let tabs = [Tab(id: "t1", focused: "split"), Tab(id: "t2", focused: "sh"), Tab(id: "t3", focused: "b")]
        let next = { pressTarget(session("s", panes, tabs: tabs, focused: $0), shown: nil, onScreen: true, repeated: $1) }
        #expect([next("a", true), next("sh", true), next("c", true)] == [.pane("sh"), .pane("c"), .pane("split")])
        #expect(next("a", false) == .pane("c"))
    }

    @Test func `star opens the longest wait, moves past the pane on screen, and falls back to finished ones`() {
        let (a, b, c) = (session("a", [pane("1", "blocked", 5)]), session("b", [pane("2", "blocked", 2)]), session("c", [pane("3", "done", 7)]))
        #expect(nextPane([a, b], current: nil)?.pane == "2")
        #expect(nextPane([a, b], current: "2")?.pane == "1")
        #expect(nextPane([a], current: "1")?.pane == "1")
        #expect(nextPane([c, b], current: nil)?.pane == "2")
        #expect(nextPane([c], current: nil)?.pane == "3")
        #expect(nextPane([c], current: "3") == nil)
        #expect(nextPane([c], current: nil, seen: ["3": 7]) == nil)
    }

    @Test func `every key in both layers points at something that exists`() throws {
        var config = Config()
        config.apps = ["/Applications/A.app", "/Applications/B.app"]
        for layer in [rexLayer(config), generalLayer(config)] {
            let used = try JSONSerialization.data(withJSONObject: [layer["layer"]!, layer["multiactions"]!])
            for (prefix, field) in [("KA", "actions"), ("KM", "multiactions"), ("SA", "smartActions")] {
                let ids = (layer[field] as? [[String: Any]] ?? []).compactMap { $0["id"] as? Int }
                #expect(Set(ids).count == ids.count)
                for match in String(decoding: used, as: UTF8.self).matches(of: try Regex("\(prefix)_([0-9]+)", as: (Substring, Substring).self)) {
                    #expect(ids.contains(Int(match.output.1)!), "\(match.output.0)")
                }
            }
        }
    }

    @Test func `settings keep their defaults, and false turns the key map off`() throws {
        func read(_ json: String) throws -> Config { try JSONDecoder().decode(Config.self, from: Data(json.utf8)) }
        #expect(try read("{}").legend == "bottom-right")
        #expect(try read(#"{"legend": false, "layers": {"default": 3}}"#).legend == nil)
        #expect(try read(#"{"holdMs": 500}"#).holdMs == 500)
    }
}
