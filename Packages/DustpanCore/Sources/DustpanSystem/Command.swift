import Foundation

/// Runs an external program: absolute path, argument array, no shell, own environment, time limit (SAFE-012).
/// Not public: the app cannot run commands, only this package can.
package struct Command: Sendable {
    package struct Failure: Error, Hashable {
        package var status: Int32
        package var message: String
        package var isTimeout = false
    }

    package var executable: String
    package var environment: [String: String]
    /// `false` lets the program finish when the task is cancelled: "Stop" never cuts an action in half (FR-701).
    package var isCancellable = true

    package init(_ executable: String, environment: [String: String] = [:]) {
        self.executable = executable
        self.environment = environment
    }

    /// Blocks its thread until the program ends, the time is over or the task is cancelled.
    /// - Returns: standard output, also when `accepting` allows a status other than 0.
    package func run(
        _ arguments: [String],
        timeout: TimeInterval = 30,
        accepting: Set<Int32> = [0]
    ) throws -> (output: Data, status: Int32) {
        guard executable.hasPrefix("/"), access(executable, X_OK) == 0 else { throw POSIXError(.ENOENT) }
        let process = Process()
        process.executableURL = URL(filePath: executable)
        process.arguments = arguments
        // Otherwise git and docker would run as if the user waited for them (PERF-009).
        if Task.currentPriority <= .utility { process.qualityOfService = .utility }
        process.currentDirectoryURL = URL(filePath: "/")
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "C", "HOME": NSHomeDirectory()]
            .merging(environment) { $1 }
        process.standardInput = FileHandle.nullDevice
        let output = Collector()
        let errors = Collector()
        process.standardOutput = output.pipe
        process.standardError = errors.pipe
        let ended = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in ended.signal() }
        try process.run()

        // This clock stops while the Mac sleeps. Otherwise a closed lid would look like a program that hangs.
        let deadline = SuspendingClock.now + .seconds(timeout)
        var isTimeout = false
        while ended.wait(timeout: .now() + 0.05) == .timedOut {
            isTimeout = SuspendingClock.now > deadline
            guard isTimeout || (isCancellable && Task.isCancelled) else { continue }
            process.terminate()
            if ended.wait(timeout: .now() + 2) == .timedOut { kill(process.processIdentifier, SIGKILL) }
            break
        }
        process.waitUntilExit()
        if isCancellable { try Task.checkCancellation() }
        let status = process.terminationStatus
        guard !isTimeout, process.terminationReason == .exit, accepting.contains(status) else {
            let message = String(decoding: errors.finish() ?? Data(), as: UTF8.self)
            throw Failure(status: status, message: String(message.prefix(2000)), isTimeout: isTimeout)
        }
        // Half an answer must not look like "nothing found".
        guard let answer = output.finish() else {
            throw Failure(status: status, message: "The output could not be read", isTimeout: true)
        }
        return (answer, status)
    }

    /// Reads while the program runs: a full pipe would stop it.
    private final class Collector: @unchecked Sendable {
        let pipe = Pipe()
        private var data = Data()
        private let isDone = DispatchSemaphore(value: 0)

        init() {
            pipe.fileHandleForReading.readabilityHandler = { [self] handle in
                let part = handle.availableData
                if part.isEmpty {
                    handle.readabilityHandler = nil
                    isDone.signal()
                } else {
                    data += part
                }
            }
        }

        /// - Returns: `nil` when a child that outlived the program still holds the pipe.
        func finish() -> Data? {
            guard isDone.wait(timeout: .now() + 2) == .success else {
                pipe.fileHandleForReading.readabilityHandler = nil
                return nil
            }
            return data
        }
    }
}
