import Foundation

// Pure rules: which session each key shows, what color it is, and where a press goes.
public let slotCount = 6

struct Pane: Equatable {
    var id: String
    var window: String?
    var state: String?
    var at: Double = 0
}

struct Tab: Equatable {
    var id: String
    var focused: String?
}

struct Session: Equatable {
    var host: String
    var id: String
    var label: String
    var panes: [Pane]
    var tabs: [Tab]
    var focused: String?
    var key: String { "\(host)|\(id)" }

    func tabIndex(ofPane pane: String?) -> Int? {
        guard let window = panes.first(where: { $0.id == pane })?.window else { return nil }
        return tabs.firstIndex { $0.id == window }
    }
}

public struct Pin: Codable, Equatable {
    var key: String
    var host: String
}

struct Look: Equatable {
    var color: Int
    var brightness: Double
    var effect: Int
}

// What a key shows, or showed when it was pressed.
struct Shown: Equatable {
    var look: Look?
    var key: String?
    var pane: String?
}

private let urgency = ["blocked", "error", "working", "done", "idle"]
private func rank(_ state: String?) -> Int { state.flatMap(urgency.firstIndex) ?? urgency.count }

// Rex's times can carry nanoseconds, which the system parser does not accept everywhere.
func parseTime(_ text: String?) -> Double {
    guard var text else { return 0 }
    var fraction = 0.0
    if let dot = text.firstIndex(of: ".") {
        let end = text[text.index(after: dot)...].firstIndex { !$0.isNumber } ?? text.endIndex
        fraction = Double("0" + text[dot..<end]) ?? 0
        text.removeSubrange(dot..<end)
    }
    return (try? Date(text, strategy: .iso8601)).map { $0.timeIntervalSince1970 + fraction } ?? 0
}

// A program may report for itself (no id) and for tasks it runs (with an id). Its own report
// counts, unless any of them is waiting for the user.
func paneStatus(_ records: Any?) -> (state: String?, at: Double) {
    let list = records as? [[String: Any]] ?? []
    func state(_ r: [String: Any]) -> String? { r["state"] as? String }
    let report = list.first { state($0) == "blocked" }
        ?? list.first { ($0["id"] as? String ?? "").isEmpty }
        ?? list.min { rank(state($0)) < rank(state($1)) }
    return report.map { (state($0), parseTime($0["updated_at"] as? String)) } ?? (nil, 0)
}

// An empty Lua table arrives as {} and not [], so anything that is not a list counts as empty.
func readSnapshot(host: String, _ snapshot: [String: Any]) -> [Session] {
    (snapshot["sessions"] as? [[String: Any]] ?? []).compactMap { s in
        guard let id = s["id"] as? String else { return nil }
        let windows = s["windows"] as? [[String: Any]] ?? []
        let tabs = windows.compactMap { w in (w["id"] as? String).map { Tab(id: $0, focused: w["focused"] as? String) } }
        let order = { (window: String?) in tabs.firstIndex { $0.id == window } ?? 99 }
        let panes = (s["blocks"] as? [[String: Any]] ?? []).compactMap { b -> Pane? in
            guard let id = b["id"] as? String else { return nil }
            let status = paneStatus(b["records"])
            return Pane(id: id, window: b["window"] as? String, state: status.state, at: status.at)
        }.sorted { order($0.window) < order($1.window) }
        let active = s["active"] as? String
        return Session(host: host, id: id, label: s["label"] as? String ?? "", panes: panes, tabs: tabs,
                       focused: tabs.first { $0.id == active }?.focused)
    }
}

// `seen` maps a pane to the time of the finished report the user has already opened.
func urgentPane(_ session: Session, seen: [String: Double] = [:]) -> Pane? {
    session.panes.filter { $0.state != nil }.map { pane in
        var pane = pane
        if pane.state == "done", seen[pane.id] == pane.at { pane.state = "idle" }
        return pane
    }.min { a, b in
        let (x, y) = (rank(a.state), rank(b.state))
        return x != y ? x < y : a.state == "blocked" && a.at < b.at
    }
}

private func blockedSince(_ s: Session) -> Double? { s.panes.filter { $0.state == "blocked" }.map(\.at).min() }
private func lastActive(_ s: Session) -> Double { s.panes.map(\.at).max() ?? 0 }

// Pins hold their key until the session closes. The other keys keep what they have, fill up with
// waiting then recent sessions, and give way only to a waiting session that has no key.
func assignSlots(previous: [String?], pins: [Pin?], sessions: [Session], online: Set<String>) -> (slots: [String?], pins: [Pin?]) {
    let byKey = Dictionary(sessions.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
    let kept = pins.map { pin in pin.flatMap { byKey[$0.key] != nil || !online.contains($0.host) ? $0 : nil } }
    let pinned = Set(kept.compactMap { $0?.key })
    var slots: [String?] = kept.indices.map { i in
        if let pin = kept[i] { return pin.key }
        guard let old = previous[i], byKey[old] != nil, !pinned.contains(old) else { return nil }
        return old
    }
    let without = sessions.filter { !slots.contains($0.key) }
    let blocked = without.filter { blockedSince($0) != nil }.sorted { blockedSince($0)! < blockedSince($1)! }
    let rest = without.filter { blockedSince($0) == nil }.sorted { lastActive($0) > lastActive($1) }
    var queue = (blocked + rest)[...]
    for i in slots.indices where slots[i] == nil { slots[i] = queue.popFirst()?.key }
    for s in queue where blockedSince(s) != nil {
        let free = slots.indices.compactMap { i -> (Int, Session)? in
            guard kept[i] == nil, let session = slots[i].flatMap({ byKey[$0] }), blockedSince(session) == nil else { return nil }
            return (i, session)
        }.min { lastActive($0.1) < lastActive($1.1) }
        guard let free else { break }
        slots[free.0] = s.key
    }
    return (slots, kept)
}

private let looks: [String: (Int, Double)] = [
    "blocked": (0xff6d00, 0.8), "error": (0xff0033, 0.8), "working": (0x304ffe, 0.8),
    "done": (0x00ff4c, 0.8), "idle": (0xffffff, 0.6),
]
let steady = 1
let pulse = 6

func lookFor(_ session: Session?, seen: [String: Double] = [:], onScreen: Bool = false) -> Look {
    guard let session else { return Look(color: 0, brightness: 0, effect: steady) }
    let (color, brightness) = urgentPane(session, seen: seen)?.state.flatMap { looks[$0] } ?? (0xffffff, 0.15)
    return Look(color: color, brightness: brightness, effect: onScreen ? pulse : steady)
}

enum Target: Equatable {
    case nothing
    case session
    case pane(String)
}

// Where a press goes. `shown` is the pane the key showed when it was pressed. The first press opens
// it; pressing again on the same session steps through its tabs, opening each at a waiting pane or
// the pane last used there.
func pressTarget(_ session: Session, shown: String?, onScreen: Bool, repeated: Bool = false) -> Target {
    if !onScreen {
        guard let shown else { return .session }
        return session.panes.contains { $0.id == shown } ? .pane(shown) : .nothing
    }
    if !repeated, let waiting = session.panes.first(where: { $0.state == "blocked" && $0.id != session.focused }) {
        return .pane(waiting.id)
    }
    let stops = session.tabs.compactMap { tab -> (tab: String, pane: String)? in
        let pane = session.panes.first { $0.window == tab.id && $0.state == "blocked" }?.id ?? tab.focused
        return pane.map { (tab.id, $0) }
    }
    guard !stops.isEmpty else { return .session }
    let current = session.panes.first { $0.id == session.focused }?.window
    let next = stops.firstIndex { $0.tab == current }.map { ($0 + 1) % stops.count } ?? 0
    return .pane(stops[next].pane)
}

// Where star goes: the pane that has waited longest for an answer, or else the oldest finished one
// the user has not opened. The pane on screen counts only if it is the last one waiting.
func nextPane(_ sessions: [Session], current: String?, seen: [String: Double] = [:]) -> (session: Session, pane: String)? {
    func all(_ state: String) -> [(session: Session, pane: Pane)] {
        sessions.flatMap { s in s.panes.filter { $0.state == state }.map { (s, $0) } }.sorted { $0.1.at < $1.1.at }
    }
    let blocked = all("blocked")
    let found = blocked.first { $0.pane.id != current }
        ?? all("done").first { $0.pane.id != current && seen[$0.pane.id] != $0.pane.at }
        ?? blocked.first
    return found.map { ($0.session, $0.pane.id) }
}

// Pin to `slot`, moving the pin if it was on another key. Pinning the same session again unpins it.
func togglePin(_ pins: [Pin?], slot: Int, session: Session) -> [Pin?] {
    let unpin = pins[slot]?.key == session.key
    return pins.indices.map { i in
        if i == slot { return unpin ? nil : Pin(key: session.key, host: session.host) }
        return pins[i]?.key == session.key ? nil : pins[i]
    }
}
