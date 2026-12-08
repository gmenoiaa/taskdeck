import Foundation

/// A command that ran and refused, with what it said.
enum ToolFailure: LocalizedError {
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .failed(let message): return message
        }
    }
}

/// Runs command-line tools (orca, gh, claude) off the main thread.
enum Shell {
    /// What a failed command said, for an error message: its error output, else its output,
    /// else its exit status.
    static func message(_ result: Result, tool: String) -> String {
        let raw = [result.err, result.out]
            .compactMap { String(data: $0, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        return raw.map { String($0.prefix(400)) } ?? "\(tool) exited with status \(result.status)."
    }

    struct Result {
        var status: Int32
        var out: Data
        var err: Data
        /// True when the command was ended because it ran past its time limit.
        var timedOut = false
    }

    /// What a command has written so far, filled in from several queues at once.
    private final class Collected: @unchecked Sendable {
        private let lock = NSLock()
        private var out = Data()
        private var err = Data()
        private var timedOut = false
        private var answered = false

        func append(_ data: Data, error: Bool) {
            lock.lock(); defer { lock.unlock() }
            if error { err.append(data) } else { out.append(data) }
        }

        func markTimedOut() {
            lock.lock(); defer { lock.unlock() }
            timedOut = true
        }

        /// The result, the first time it is asked for; nil after that, so a command is answered once.
        func result(status: Int32) -> Result? {
            lock.lock(); defer { lock.unlock() }
            if answered { return nil }
            answered = true
            return Result(status: status, out: out, err: err, timedOut: timedOut)
        }
    }

    /// How long a command's output is still read after it exited.
    private static let outputGrace: TimeInterval = 2

    /// The first of the usual install places that holds `name`. An app started from the Dock has a
    /// short PATH, so the places are checked directly.
    static func find(_ name: String, also extra: [String] = []) -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = ["/usr/local/bin/\(name)", "/opt/homebrew/bin/\(name)", "\(home)/.local/bin/\(name)"] + extra
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Runs a command and returns its exit status and output.
    /// The end is learnt from the process's termination handler. `waitUntilExit` was used before and
    /// sometimes never returned for a command that had already finished; every later refresh then
    /// waited behind it, and the cards kept showing what was true at that moment.
    /// `environment` is added to this app's own; `input` is written to the command's standard input.
    static func run(_ executable: String, _ args: [String], environment: [String: String] = [:],
                    input: Data? = nil, directory: URL? = nil, timeout: TimeInterval = 180) async throws -> Result {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = args
            // Outside any repository by default, so a tool never infers a checkout from where this app was started.
            process.currentDirectoryURL = directory ?? FileManager.default.homeDirectoryForCurrentUser
            if !environment.isEmpty {
                process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
            }
            let outPipe = Pipe(), errPipe = Pipe()
            let inPipe = input == nil ? nil : Pipe()
            process.standardOutput = outPipe
            process.standardError = errPipe
            process.standardInput = inPipe ?? FileHandle.nullDevice

            let collected = Collected()
            let queue = DispatchQueue.global(qos: .userInitiated)
            let outHandle = outPipe.fileHandleForReading, errHandle = errPipe.fileHandleForReading
            let finish: @Sendable () -> Void = {
                guard let result = collected.result(status: process.terminationStatus) else { return }
                outHandle.readabilityHandler = nil
                errHandle.readabilityHandler = nil
                continuation.resume(returning: result)
            }
            let finished = DispatchGroup()
            // Both pipes are drained while the command runs; a full pipe would block it forever.
            for (handle, isError) in [(outHandle, false), (errHandle, true)] {
                finished.enter()
                handle.readabilityHandler = { handle in
                    let data = handle.availableData
                    if data.isEmpty {
                        handle.readabilityHandler = nil
                        finished.leave()
                    } else {
                        collected.append(data, error: isError)
                    }
                }
            }
            finished.enter()
            process.terminationHandler = { _ in
                finished.leave()
                // A pipe only ends when every process holding it has let go, and a command can
                // leave one behind (orca opening its app, a daemon). Waiting for that end kept the
                // caller waiting for as long as the other process lived, with nothing on screen.
                queue.asyncAfter(deadline: .now() + outputGrace, execute: finish)
            }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                outHandle.readabilityHandler = nil
                errHandle.readabilityHandler = nil
                continuation.resume(throwing: error)
                return
            }
            if let input, let inPipe {
                // On its own queue: a long input fills the pipe and waits for the command to read it.
                queue.async {
                    try? inPipe.fileHandleForWriting.write(contentsOf: input)
                    try? inPipe.fileHandleForWriting.close()
                }
            }
            // A command that hangs must not hold up everything after it.
            queue.asyncAfter(deadline: .now() + timeout) {
                if process.isRunning {
                    collected.markTimedOut()
                    process.terminate()
                }
            }
            finished.notify(queue: queue, execute: finish)
        }
    }
}
