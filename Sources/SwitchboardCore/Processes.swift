import Foundation

// The bridge may be started from inside a Rex pane. Without this, Rex would treat that pane as the default target.
nonisolated private func environment() -> [String: String] {
    ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("REX_") }
}

// Runs a program to the end and returns what it printed.
nonisolated func run(_ file: String, _ arguments: [String], input: String? = nil, timeout: Double = 10) async throws -> String {
    try await withCheckedThrowingContinuation { reply in
        DispatchQueue.global().async {
            let process = Process()
            let (out, err, stdin) = (Pipe(), Pipe(), Pipe())
            process.executableURL = URL(filePath: "/usr/bin/env")
            process.arguments = [file] + arguments
            process.environment = environment()
            process.standardOutput = out
            process.standardError = err
            process.standardInput = stdin
            do { try process.run() } catch { return reply.resume(throwing: error) }
            if let input { try? stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8)) }
            try? stdin.fileHandleForWriting.close()
            let pid = process.processIdentifier
            let expiry = DispatchWorkItem { kill(pid, SIGTERM) }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: expiry)
            // Both pipes are read at once, or a program that fills one would wait forever.
            nonisolated(unsafe) var errors = Data()
            let group = DispatchGroup()
            DispatchQueue.global().async(group: group) { errors = err.fileHandleForReading.readDataToEndOfFile() }
            let output = out.fileHandleForReading.readDataToEndOfFile()
            group.wait()
            process.waitUntilExit()
            expiry.cancel()
            let text = String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if process.terminationStatus == 0 { return reply.resume(returning: text) }
            let message = String(decoding: errors, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            reply.resume(throwing: Problem(message.isEmpty ? "\(file) stopped without an answer" : String(message.prefix(300))))
        }
    }
}

// Keeps a program running, starting it again with growing pauses if it stops.
final class LongRunner {
    private let arguments: [String]
    private let onOutput: () -> Void
    private var process: Process?
    private var delay = 2.0
    private var stopped = false

    init(_ arguments: [String], onOutput: @escaping () -> Void) {
        self.arguments = arguments
        self.onOutput = onOutput
        launch()
    }

    func stop() {
        stopped = true
        process?.terminate()
    }

    private func launch() {
        let process = Process()
        let out = Pipe()
        process.executableURL = URL(filePath: "/usr/bin/env")
        process.arguments = arguments
        process.environment = environment()
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardOutput = out
        out.fileHandleForReading.readabilityHandler = { @Sendable handle in
            if handle.availableData.isEmpty { handle.readabilityHandler = nil; return }
            Task { @MainActor in self.onOutput() }
        }
        let began = Date()
        process.terminationHandler = { @Sendable _ in Task { @MainActor in self.ended(began) } }
        do { try process.run() } catch { return ended(began) }
        self.process = process
    }

    private func ended(_ began: Date) {
        guard !stopped else { return }
        onOutput()
        delay = -began.timeIntervalSinceNow > 60 ? 2 : min(delay * 2, 30)
        Task {
            try? await Task.sleep(for: .seconds(delay))
            if !stopped { launch() }
        }
    }
}
