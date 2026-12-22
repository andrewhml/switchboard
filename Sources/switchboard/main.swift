import AppKit
import SwitchboardCore

let arguments = Array(CommandLine.arguments.dropFirst())
let usage = "Usage: switchboard pair | add-layer rex|general [--dry-run] | run | install | uninstall"
var bridge: Bridge?
var signals: [DispatchSourceSignal] = []

func startBridge() throws {
    bridge = Bridge.start(try Config.load())
    for number in [SIGINT, SIGTERM] {
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
        source.setEventHandler {
            bridge?.stop()
            exit(0)
        }
        source.resume()
        signals.append(source)
    }
}

// Without this, macOS slows the timers of an app that shows no window.
let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Following key presses")
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
Task {
    do {
        switch arguments.first {
        case "run": return try startBridge()
        case "pair": try await Commands.pair()
        case "add-layer": try await Commands.addLayer(arguments.dropFirst().first, dryRun: arguments.contains("--dry-run"))
        case "install": try await Commands.install()
        case "uninstall": try await Commands.uninstall()
        default: throw Problem(usage)
        }
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
        exit(1)
    }
}
app.run()
