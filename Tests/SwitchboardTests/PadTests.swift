import Foundation
import Testing
@testable import SwitchboardCore

// Stands in for the pad: takes 64-byte reports, answers as the real one does, and can go quiet.
private final class FakePort: PadPort {
    var onArrive: () -> Void = {}
    var onLeave: () -> Void = {}
    var onReport: (UnsafeBufferPointer<UInt8>) -> Void = { _ in }
    var opens = 0
    var denied = false
    var ignore = 0
    var got: [[String: Any]] = []
    var actions = #"{"SA_1":{"type":"API","payload":{"id":"rex.agent.1"}},"SA_7":{"type":"API","payload":{"id":"rex.next"}},"SA_9":{"type":"APP_STEP","payload":{"path":"/Applications/Rex.app"}}}"#
    private var text: [UInt8] = []

    func start() {}
    func stop() {}
    func open() throws {
        if denied { throw Problem("Not allowed") }
        opens += 1
        text = []
    }

    func send(_ reports: [[UInt8]]) async -> Bool {
        for report in reports {
            #expect(report.count == 64 && report[0] == 6 && report[1] == 2)
            text += report[3..<3 + Int(report[2])]
        }
        let request = try! JSONSerialization.jsonObject(with: Data(text)) as! [String: Any]
        text = []
        got.append(request)
        if ignore > 0 { ignore -= 1; return true }
        let method = request["m"] as! String
        var result = "{}"
        if method == "device.status" { result = #"{"layer_index":2}"# }
        if method == "fs.readbin" {
            let file = Data(#"{"smartActions":\#(actions)}"#.utf8)
            let from = (request["p"] as! [String: Any])["offset"] as! Int
            result = #"{"total_size":\#(file.count),"data":"\#(file[from..<min(from + 100, file.count)].base64EncodedString())"}"#
        }
        say(#"{"result":\#(result),"id":\#(request["id"] as! Int),"method":"\#(method)"}"#)
        return true
    }

    func say(_ line: String) {
        for report in PadLink.reports(line + "\r\n") { report.withUnsafeBufferPointer(onReport) }
    }

    func count(_ method: String) -> Int { got.filter { $0["m"] as? String == method }.count }
}

struct PadTests {
    private let port = FakePort()
    private let pad: Pad
    private final class Seen { var keys: [String] = []; var apps: [String] = []; var ready = 0; var gone = 0; var problems: [String] = [] }
    private let seen = Seen()

    init() {
        pad = Pad(port: port)
        (pad.answerTime, pad.retryAfter) = (.milliseconds(20), .milliseconds(20))
        let seen = seen
        pad.onKey = { seen.keys.append("\($0) \($1)") }
        pad.openApp = { seen.apps.append($0) }
        pad.onReady = { seen.ready += 1 }
        pad.onGone = { seen.gone += 1 }
        pad.onProblem = { seen.problems.append($0) }
        pad.start()
    }

    private func until(_ done: () -> Bool) async {
        for _ in 0..<400 where !done() { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(done())
    }

    @Test func `messages are cut into 64-byte reports and a layer change fits in one`() {
        let reports = PadLink.reports(String(repeating: "x", count: 130))
        #expect(reports.map(\.count) == [64, 64, 64])
        #expect(reports.map { $0[2] } == [61, 61, 8])
        #expect(PadLink.reports(#"{"m":"kb.pl.set","p":{"p":0,"l":2},"id":1001}"#).count == 1)
    }

    // Recorded on 2026-12-30: over USB the pad is four devices, and the keyboard one arrives last.
    @Test func `only the part of the pad that takes messages is used`() {
        let usb = [("mouse", 0), ("media keys", 0), ("messages", 64), ("keyboard", 1)]
        #expect(usb.filter { PadDevice.takesMessages(outputSize: $0.1) }.map(\.0) == ["messages"])
        #expect(PadDevice.takesMessages(outputSize: 64), "Bluetooth is one device for everything")
        #expect(!PadDevice.takesMessages(outputSize: nil))
    }

    @Test func `presses arrive under the names stored on the pad`() async {
        port.onArrive()
        await until { pad.ready }
        port.say(#"{"m":"kb.sa","p":{"sa":7,"act":1}}"#)
        port.say(#"{"m":"kb.sa","p":{"sa":1,"act":0}}"#)
        port.say(#"{"m":"kb.sa","p":{"sa":9,"act":1}}"#)
        #expect(seen.keys == ["rex.next press", "rex.agent.1 release"])
    }

    @Test func `app keys open only apps`() async {
        port.onArrive()
        await until { pad.ready }
        port.say(#"{"m":"kb.sa.openapp","p":{"path":"/Applications/Rex.app"}}"#)
        port.say(#"{"m":"kb.sa.openapp","p":{"path":"/tmp/script.sh"}}"#)
        #expect(seen.apps == ["/Applications/Rex.app"])
    }

    // This is what happened after a sleep on 2026-12-29: connected, but silent for over 30 seconds.
    @Test func `a pad that is silent after connecting is asked again until it answers`() async {
        port.ignore = 10
        port.onArrive()
        await until { pad.ready }
        #expect(port.opens >= 3)
        #expect(seen.ready == 1)
        #expect(seen.problems.contains("The pad is not answering"))
    }

    @Test func `one lost message is sent again without anyone noticing`() async throws {
        port.onArrive()
        await until { pad.ready }
        port.ignore = 1
        try await pad.light(0, Look(color: 0xff0000, brightness: 0.15, effect: 1))
        #expect(port.count("kb.sa.rgb") == 2)
        #expect(seen.gone == 0)
    }

    @Test func `a pad that goes silent later is connected afresh`() async {
        port.onArrive()
        await until { pad.ready }
        port.ignore = 3
        await #expect(throws: Silence.self) { try await pad.selectLayer(3) }
        await until { pad.ready && seen.ready == 2 }
        #expect(seen.gone == 1)
    }

    @Test func `answers to other apps are not taken for ours`() async throws {
        port.onArrive()
        await until { pad.ready }
        port.say(#"{"result":{},"id":12,"method":"v.oai.thstatus"}"#)
        port.say(#"{"result":{},"id":null,"method":"device.status"}"#)
        port.say("not json")
        try await pad.selectLayer(3)
        #expect(port.count("kb.pl.set") == 1)
        #expect(seen.keys.isEmpty)
    }

    @Test func `the layer is written only when it changes, and a change by hand redraws`() async throws {
        port.onArrive()
        await until { pad.ready }
        try await pad.selectLayer(2)
        #expect(port.count("kb.pl.set") == 0)
        port.say(#"{"m":"kb.pl","p":{"p":0,"l":3}}"#)
        #expect(seen.ready == 2)
        try await pad.selectLayer(2)
        #expect(port.count("kb.pl.set") == 1)
        // The fake pad did not announce that one, and it still counts.
        #expect(seen.ready == 3)
        try await pad.selectLayer(3)
        #expect(port.count("kb.pl.set") == 2)
    }

    @Test func `leaving and coming back works, even while the pad was still being greeted`() async {
        port.ignore = 1000
        port.onArrive()
        await until { port.got.count > 1 }
        port.onLeave()
        port.ignore = 0
        #expect(!pad.ready)
        port.onArrive()
        await until { pad.ready }
        port.onLeave()
        #expect(!pad.ready)
        #expect(seen.gone == 1)
    }

    @Test func `missing permission is reported and tried again`() async {
        port.denied = true
        port.onArrive()
        await until { seen.problems.count > 1 }
        port.denied = false
        await until { pad.ready }
    }

    @Test func `layers edited in Input are picked up on the next unknown key`() async {
        port.onArrive()
        await until { pad.ready }
        port.actions = #"{"SA_20":{"type":"API","payload":{"id":"rex.accept"}}}"#
        port.say(#"{"m":"kb.sa","p":{"sa":20,"act":1}}"#)
        try? await Task.sleep(for: .milliseconds(50))
        port.say(#"{"m":"kb.sa","p":{"sa":20,"act":1}}"#)
        #expect(seen.keys == ["rex.accept press"])
    }
}
