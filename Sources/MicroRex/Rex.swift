import AppKit

struct Screen: Equatable {
    var front: Bool
    var session: String?
    var pane: String?
}

protocol RexAPI: AnyObject {
    func snapshot(_ host: String) async throws -> [Session]
    func screen() async throws -> Screen
    func showSession(_ session: String) async throws
    func openApp() async throws
    func stepTabs(_ count: Int) async throws
    func focusPane(_ host: String, _ session: String, _ pane: String) async throws
    func sendEnter(_ host: String, _ session: String, _ pane: String) async throws
}

public final class Rex: RexAPI {
    static let bundleID = "com.superlogical.rex"
    private static let resources = Bundle.main.resourceURL!
    // The app keeps its own choice of tab, which the server doesn't know. Only an action that runs in
    // the app can tell which pane is on screen, so `micro_where` from rex/bindings.lua writes it here.
    private static let wherePath = Config.state.appending(path: "screen")

    private var known: [String] = []
    private var scripts: [String: NSAppleScript] = [:]
    private var allowed = false

    public init() {}

    private func on(_ host: String) -> [String] { host.isEmpty ? ["--autostart=false"] : ["-S", host] }
    private static func lua(_ name: String) -> String { resources.appending(path: name).path }

    func snapshot(_ host: String) async throws -> [Session] {
        let out = try await run("rex", on(host) + ["do", Self.lua("snapshot.lua"), "--all"])
        guard let line = out.split(separator: "\n").first(where: { $0.hasPrefix("SNAP ") }),
              let json = try JSONSerialization.jsonObject(with: Data(line.dropFirst(5).utf8)) as? [String: Any]
        else { throw Problem("Rex returned no snapshot") }
        return readSnapshot(host: host, json)
    }

    func watchChanges(_ host: String, _ onChange: @escaping () -> Void) -> LongRunner {
        LongRunner(["rex"] + on(host) + ["do", Self.lua("events.lua"), "--all"], onOutput: onChange)
    }

    func focusPane(_ host: String, _ session: String, _ pane: String) async throws {
        _ = try await run("rex", on(host) + ["api", "call", "-s", session, "session.focus_block", #"{"block_id":"\#(pane)"}"#])
    }

    func sendEnter(_ host: String, _ session: String, _ pane: String) async throws {
        _ = try await run("rex", on(host) + ["send-key", "-s", session, "-b", pane, "enter"])
    }

    // Asks macOS for permission to control Rex, and waits for it. This runs in the background, because
    // a call to Rex would hold up everything else until the user answers.
    func waitForPermission(_ onProblem: (String) -> Void) async {
        while !allowed {
            switch await Self.permission() {
            case noErr: allowed = true
            case OSStatus(procNotFound): break
            default: onProblem("macOS blocks it. Allow Codex Micro Rex under Privacy & Security, Automation")
            }
            if !allowed { try? await Task.sleep(for: .seconds(5)) }
        }
    }

    private nonisolated static func permission() async -> OSStatus {
        await withCheckedContinuation { reply in
            DispatchQueue.global().async {
                let target = NSAppleEventDescriptor(bundleIdentifier: "com.superlogical.rex")
                reply.resume(returning: AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, true))
            }
        }
    }

    // Runs in this process, so it takes a few milliseconds instead of a new process each time.
    @discardableResult
    private func tell(_ lines: String, keep: Bool = false) throws -> NSAppleEventDescriptor {
        guard allowed else { throw Problem("macOS has not allowed control of Rex yet") }
        let source = "with timeout of 5 seconds\ntell application id \"\(Self.bundleID)\"\n\(lines)\nend tell\nend timeout"
        guard let script = scripts[source] ?? NSAppleScript(source: source) else { throw Problem("AppleScript is not available") }
        if keep { scripts[source] = script }
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        guard let error else { return result }
        let message = error[NSAppleScript.errorMessage] as? String ?? "AppleScript failed"
        throw Problem(message.contains("micro_where") ? "Rex has no micro_where action. Add rex/bindings.lua to your init.lua" : message)
    }

    // Rex's AppleScript IDs look like HOST/session:ID. The CLI uses the part after the first slash.
    static func bareID(_ full: String) -> String { full.firstIndex(of: "/").map { String(full[full.index(after: $0)...]) } ?? full }

    private var running: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).isEmpty }
    private var front: Bool { NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.bundleID }

    func currentSession() throws -> String? {
        guard running else { return nil }
        return try tell("return id of current session", keep: true).stringValue.map(Self.bareID)
    }

    func screen() async throws -> Screen {
        guard running else { return Screen(front: false) }
        try? FileManager.default.removeItem(at: Self.wherePath)
        let answer = try tell("""
            set shown to id of current session
            if not frontmost then return "false " & shown
            perform "micro_where"
            return (frontmost as text) & " " & shown
            """, keep: true).stringValue ?? "false "
        let parts = answer.split(separator: " ", maxSplits: 1).map(String.init)
        let session = parts.count > 1 ? Self.bareID(parts[1]) : nil
        guard parts.first == "true" else { return Screen(front: false, session: session) }
        let written = ((try? String(contentsOf: Self.wherePath, encoding: .utf8)) ?? "").split(separator: " ").map(String.init)
        return Screen(front: true, session: session, pane: written.count == 2 && written[0] == session ? written[1] : nil)
    }

    func showSession(_ session: String) async throws {
        func find() -> String? { known.first { Self.bareID($0) == session } }
        if find() == nil {
            let list = try tell("return id of every session", keep: true)
            known = list.numberOfItems > 0 ? (1...list.numberOfItems).compactMap { list.atIndex($0)?.stringValue } : []
        }
        guard let full = find(), full.wholeMatch(of: /[\w:\/.%@-]+/) != nil else { throw Problem("Rex does not list that session") }
        try tell("activate\nshow session id \"\(full)\"")
    }

    func openApp() async throws { try tell("activate", keep: true) }

    // Moves the app's own tab choice: positive for next tabs, negative for previous ones.
    func stepTabs(_ count: Int) async throws {
        let line = "perform \"client.tab.\(count > 0 ? "next" : "previous")\""
        try tell(Array(repeating: line, count: abs(count)).joined(separator: "\n"), keep: true)
    }

    // Asks once a second, and only while Rex is in front.
    func watchScreen(_ onSession: @escaping (String?) -> Void) -> Task<Void, Error> {
        Task {
            var last: String?
            while true {
                if allowed, front, let now = try? currentSession(), now != last {
                    last = now
                    onSession(now)
                }
                try await Task.sleep(for: .seconds(1))
            }
        }
    }

    func watchFrontApp(_ onApp: @escaping (String) -> Void) {
        let report: @MainActor () -> Void = { if let id = NSWorkspace.shared.frontmostApplication?.bundleIdentifier { onApp(id) } }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { @Sendable _ in
            MainActor.assumeIsolated { report() }
        }
        report()
    }
}
