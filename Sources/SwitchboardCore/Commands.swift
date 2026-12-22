import Foundation

public enum Commands {
    public static func pair() async throws {
        let client = try await InputClient.connect()
        defer { client.close() }
        if let token = await Keychain.load(), (try? await client.authenticate(token)) != nil { return print("Already paired.") }
        print("Approve the request in Input.")
        try await Keychain.save(client.requestAuthorization())
        print("Paired.")
    }

    public static func addLayer(_ name: String?, dryRun: Bool) async throws {
        let config = try Config.load()
        let layer: [String: Any]
        switch name {
        case "rex": layer = rexLayer(config)
        case "general": layer = generalLayer(config)
        default: throw Problem("Usage: switchboard add-layer rex|general [--dry-run]")
        }
        if dryRun {
            let json = try JSONSerialization.data(withJSONObject: layer, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            return print(String(decoding: json, as: UTF8.self))
        }
        guard let token = await Keychain.load() else { throw Problem("Not paired yet. Run: switchboard pair") }
        let client = try await InputClient.connect()
        defer { client.close() }
        try await client.authenticate(token)
        guard let pad = try await client.pads().first else { throw Problem("No Codex Micro found. Connect it over USB and open Input.") }
        _ = try await client.deviceInfo(pad)
        try await client.addLayer(pad, layer)
        print("Added the layer. Running this again adds a second copy.")
    }

    private static let label = "io.github.andrewhml.switchboard"
    private static let plist = Config.home.appending(path: "Library/LaunchAgents/\(label).plist")
    private static let logPath = Config.home.appending(path: "Library/Logs/switchboard.log").path
    private static let domain = "gui/\(getuid())"

    public static func install() async throws {
        let rex = URL(filePath: try await run("which", ["rex"])).deletingLastPathComponent().path
        let agent: [String: Any] = [
            "Label": label, "ProgramArguments": [Bundle.main.executablePath!, "run"],
            "EnvironmentVariables": ["PATH": "\(rex):/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"],
            "RunAtLoad": true, "KeepAlive": true, "ThrottleInterval": 10, "ProcessType": "Interactive",
            "StandardOutPath": logPath, "StandardErrorPath": logPath,
        ]
        try FileManager.default.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: agent, format: .xml, options: 0).write(to: plist, options: .atomic)
        _ = try? await run("/bin/launchctl", ["bootout", "\(domain)/\(label)"])
        for _ in 0..<10 {
            if (try? await run("/bin/launchctl", ["bootstrap", domain, plist.path])) != nil {
                return print("Started. It also starts at login. Log: \(logPath)")
            }
            try await Task.sleep(for: .milliseconds(500))
        }
        throw Problem("launchd did not accept the agent")
    }

    public static func uninstall() async throws {
        _ = try? await run("/bin/launchctl", ["bootout", "\(domain)/\(label)"])
        try? FileManager.default.removeItem(at: plist)
        print("Stopped and removed from login.")
    }
}
