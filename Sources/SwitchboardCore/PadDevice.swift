import Foundation
import IOKit.hid

// The Codex Micro as macOS sees it, over USB or Bluetooth. macOS reports each connect and disconnect,
// so nothing here polls. The pad stays shared: ChatGPT and Input can have it open too.
final class PadDevice {
    var onArrive: () -> Void = {}
    var onLeave: () -> Void = {}
    var onReport: (UnsafeBufferPointer<UInt8>) -> Void = { _ in }

    private let manager = IOHIDManagerCreate(kCFAllocatorDefault, 0)
    private let writer = DispatchQueue(label: "pad", qos: .userInteractive)
    private let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
    private var device: IOHIDDevice?
    private var opened = false

    func start() {
        IOHIDManagerSetDeviceMatching(manager, ["VendorID": 0x303a, "ProductID": 0x8360] as CFDictionary)
        let me = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { me, _, _, device in
            nonisolated(unsafe) let (me, device) = (me!, device)
            MainActor.assumeIsolated { Unmanaged<PadDevice>.fromOpaque(me).takeUnretainedValue().arrived(device) }
        }, me)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { me, _, _, device in
            nonisolated(unsafe) let (me, device) = (me!, device)
            MainActor.assumeIsolated { Unmanaged<PadDevice>.fromOpaque(me).takeUnretainedValue().left(device) }
        }, me)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
    }

    func stop() {
        IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        shut()
        device = nil
    }

    // Over Bluetooth the pad is one device. Over USB it is four, and only one of them takes messages.
    static func takesMessages(outputSize: Int?) -> Bool { outputSize == 64 }

    private func arrived(_ found: IOHIDDevice) {
        guard Self.takesMessages(outputSize: IOHIDDeviceGetProperty(found, kIOHIDMaxOutputReportSizeKey as CFString) as? Int) else { return }
        // A pad that moves between USB and Bluetooth can show up twice for a moment. The newest one counts.
        shut()
        device = found
        onArrive()
    }

    private func left(_ gone: IOHIDDevice) {
        guard gone === device else { return }
        shut()
        device = nil
        onLeave()
    }

    // Also used to start afresh with a pad that has gone quiet.
    func open() throws {
        guard let device else { throw Problem("The pad is not connected") }
        shut()
        let result = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
        if result == kIOReturnNotPermitted {
            IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
            throw Problem("Not allowed to use the pad. Turn on Switchboard in System Settings > Privacy & Security > Input Monitoring")
        }
        guard result == kIOReturnSuccess else { throw Problem("The pad could not be opened (\(String(UInt32(bitPattern: result), radix: 16)))") }
        opened = true
        IOHIDDeviceRegisterInputReportCallback(device, buffer, 64, { me, _, _, _, id, bytes, count in
            // The pad's ordinary key reports come through here too. They are macOS's business.
            guard Int(id) == 6 else { return }
            nonisolated(unsafe) let (me, bytes) = (me!, bytes)
            MainActor.assumeIsolated {
                Unmanaged<PadDevice>.fromOpaque(me).takeUnretainedValue().onReport(UnsafeBufferPointer(start: bytes, count: count))
            }
        }, Unmanaged.passUnretained(self).toOpaque())
        IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
    }

    private func shut() {
        guard let device, opened else { return }
        opened = false
        IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    // Writing waits for the Bluetooth link, so it stays off the main thread.
    func send(_ reports: [[UInt8]]) async -> Bool {
        guard let device, opened else { return false }
        nonisolated(unsafe) let target = device
        return await withCheckedContinuation { reply in
            writer.async {
                reply.resume(returning: reports.allSatisfy {
                    IOHIDDeviceSetReport(target, kIOHIDReportTypeOutput, CFIndex($0[0]), $0, $0.count) == kIOReturnSuccess
                })
            }
        }
    }
}
