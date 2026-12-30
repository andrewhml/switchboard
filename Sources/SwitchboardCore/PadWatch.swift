import AppKit
import IOKit

// Input reads the key map each time the pad connects. Over Bluetooth that sometimes fails after a
// sleep, and Input 1.2.0 then hides the pad until it next reconnects. This notices when the Mac sees a
// pad that Input does not list. Pads are known by an ID that changes with every connection.
struct PadWatch {
    // Input can take 41 seconds to read a slow pad. Time spent asleep does not count.
    static let patience = Duration.seconds(45)
    static let pause = Duration.seconds(600)

    private var listed: UInt64?
    private var waiting: (pad: UInt64, since: SuspendingClock.Instant)?
    private var lastRestart: SuspendingClock.Instant?

    func needsCheck(_ pad: UInt64?) -> Bool { pad != nil && pad != listed }

    mutating func reset() { (listed, waiting) = (nil, nil) }

    mutating func restarted(now: SuspendingClock.Instant = .now) {
        reset()
        lastRestart = now
    }

    mutating func stuck(_ pad: UInt64, listed isListed: Bool, now: SuspendingClock.Instant = .now) -> Bool {
        if isListed {
            (listed, waiting) = (pad, nil)
            return false
        }
        listed = nil
        guard let waiting, waiting.pad == pad else {
            waiting = (pad, now)
            return false
        }
        if let lastRestart, now - lastRestart < Self.pause { return false }
        return now - waiting.since > Self.patience
    }
}

enum InputApp {
    static let bundleID = "it.focusense.input-app"
    // Input can take over 30 seconds to quit while the pad is not answering it.
    static let quitTime = Duration.seconds(120)

    // The connected Codex Micro as macOS sees it, over USB or Bluetooth.
    static func connectedPad() -> UInt64? {
        let match = IOServiceMatching("IOHIDDevice") as NSMutableDictionary
        match["VendorID"] = 0x303a
        match["ProductID"] = 0x8360
        var found: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, match, &found) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(found) }
        var pads: [UInt64] = []
        while case let service = IOIteratorNext(found), service != 0 {
            var id: UInt64 = 0
            if IORegistryEntryGetRegistryEntryID(service, &id) == KERN_SUCCESS { pads.append(id) }
            IOObjectRelease(service)
        }
        return pads.min()
    }

    // Input lets go of the pad while the screen is locked.
    static var screenLocked: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    static var inFront: Bool { NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleID }

    // Asks Input to quit, as Cmd+Q does, and opens it again in the background. It is never forced.
    static func restart() async throws {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first, let url = app.bundleURL else {
            throw Problem("Input is not running")
        }
        app.terminate()
        try await reopen(once: { app.isTerminated }) {
            let settings = NSWorkspace.OpenConfiguration()
            settings.activates = false
            settings.arguments = ["--autostart"]
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: settings)
        }
    }

    static func reopen(
        once isGone: () -> Bool, sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }, open: () async throws -> Void
    ) async throws {
        let step = Duration.milliseconds(250)
        var waited = Duration.zero
        while !isGone() {
            guard waited < quitTime else { throw Problem("Input did not quit") }
            try await sleep(step)
            waited += step
        }
        try await open()
    }
}
