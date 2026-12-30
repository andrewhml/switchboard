import Testing
@testable import SwitchboardCore

// #expect can't call a method that changes a struct, so this holds one.
private final class Watch {
    private var watch = PadWatch()
    func needsCheck(_ pad: UInt64?) -> Bool { watch.needsCheck(pad) }
    func stuck(_ pad: UInt64, listed: Bool, now: SuspendingClock.Instant) -> Bool { watch.stuck(pad, listed: listed, now: now) }
    func reset() { watch.reset() }
    func restarted(now: SuspendingClock.Instant) { watch.restarted(now: now) }
}

struct PadWatchTests {
    private let start = SuspendingClock.now

    @Test func `a pad that Input never lists is stuck after a while`() {
        let watch = Watch()
        #expect(!watch.stuck(1, listed: false, now: start))
        #expect(!watch.stuck(1, listed: false, now: start + .seconds(44)))
        #expect(watch.stuck(1, listed: false, now: start + .seconds(46)))
    }

    @Test func `a listed pad needs no more checks until it reconnects`() {
        let watch = Watch()
        #expect(watch.needsCheck(1))
        #expect(!watch.stuck(1, listed: true, now: start))
        #expect(!watch.needsCheck(1))
        #expect(watch.needsCheck(2))
        #expect(!watch.needsCheck(nil))
    }

    @Test func `each reconnect starts the wait again`() {
        let watch = Watch()
        #expect(!watch.stuck(1, listed: false, now: start))
        #expect(!watch.stuck(2, listed: false, now: start + .seconds(46)))
        #expect(watch.stuck(2, listed: false, now: start + .seconds(92)))
    }

    @Test func `a reset, such as a locked screen, starts the wait again`() {
        let watch = Watch()
        #expect(!watch.stuck(1, listed: false, now: start))
        watch.reset()
        #expect(!watch.stuck(1, listed: false, now: start + .seconds(46)))
        #expect(!watch.stuck(1, listed: true, now: start + .seconds(50)))
        watch.reset()
        #expect(watch.needsCheck(1))
    }

    @Test func `Input is not restarted again and again`() {
        let watch = Watch()
        #expect(!watch.stuck(1, listed: false, now: start))
        #expect(watch.stuck(1, listed: false, now: start + .seconds(46)))
        watch.restarted(now: start + .seconds(46))
        #expect(!watch.stuck(1, listed: false, now: start + .seconds(50)))
        #expect(!watch.stuck(1, listed: false, now: start + .seconds(300)))
        #expect(watch.stuck(1, listed: false, now: start + .seconds(650)))
    }
}

struct InputRestartTests {
    // Runs a restart against an Input that takes this long to quit. Returns whether it was opened again.
    private func restart(quitsAfter time: Duration) async throws -> Bool {
        var passed = Duration.zero
        var opened = false
        try await InputApp.reopen(once: { passed >= time }, sleep: { passed += $0 }) { opened = true }
        return opened
    }

    // It took 32 seconds on 2026-12-29. Giving up early left Input closed and the pad dead.
    @Test func `Input is opened again even when it is slow to quit`() async throws {
        #expect(try await restart(quitsAfter: .seconds(1)))
        #expect(try await restart(quitsAfter: .seconds(32)))
    }

    @Test func `an Input that never quits is reported, not waited for forever`() async {
        await #expect(throws: Problem.self) { try await restart(quitsAfter: .seconds(3600)) }
    }
}
