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
        #expect(!watch.stuck(1, listed: false, now: start + .seconds(30)))
        #expect(watch.stuck(1, listed: false, now: start + .seconds(36)))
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
        #expect(!watch.stuck(2, listed: false, now: start + .seconds(36)))
        #expect(watch.stuck(2, listed: false, now: start + .seconds(72)))
    }

    @Test func `a reset, such as a locked screen, starts the wait again`() {
        let watch = Watch()
        #expect(!watch.stuck(1, listed: false, now: start))
        watch.reset()
        #expect(!watch.stuck(1, listed: false, now: start + .seconds(36)))
        #expect(!watch.stuck(1, listed: true, now: start + .seconds(40)))
        watch.reset()
        #expect(watch.needsCheck(1))
    }

    @Test func `Input is not restarted again and again`() {
        let watch = Watch()
        #expect(!watch.stuck(1, listed: false, now: start))
        #expect(watch.stuck(1, listed: false, now: start + .seconds(36)))
        watch.restarted(now: start + .seconds(36))
        #expect(!watch.stuck(1, listed: false, now: start + .seconds(40)))
        #expect(!watch.stuck(1, listed: false, now: start + .seconds(300)))
        #expect(watch.stuck(1, listed: false, now: start + .seconds(640)))
    }
}
