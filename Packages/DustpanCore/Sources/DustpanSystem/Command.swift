import Foundation
import Synchronization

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

    /// Far more than the list of files of a huge repository.
    private static let largestAnswer = 64 << 20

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
        let end = try start(arguments, timeout: timeout, limit: Self.largestAnswer)
        // The program was stopped, like one that hangs.
        guard !end.isFull else { throw Failure(status: end.status, message: "Too much output", isTimeout: true) }
        guard !end.isTimeout, end.isExit, accepting.contains(end.status) else {
            let message = String(decoding: end.errors ?? Data(), as: UTF8.self)
            throw Failure(status: end.status, message: String(message.prefix(2000)), isTimeout: end.isTimeout)
        }
        // Half an answer must not look like "nothing found".
        guard let answer = end.output else {
            throw Failure(status: end.status, message: "The output could not be read", isTimeout: true)
        }
        return (answer, end.status)
    }

    /// For an answer that is useful without its end: the program is stopped at the limit.
    /// - Parameter input: what the program reads.
    /// - Returns: what came until then, and why there is no more.
    package func part(
        _ arguments: [String],
        input: FileHandle,
        timeout: TimeInterval,
        limit: Int
    ) throws -> (output: Data, stop: Stop) {
        let end = try start(arguments, input: input, timeout: timeout, limit: limit)
        let isDone = end.isExit && end.status == 0 && end.output != nil
        return (end.output ?? Data(), end.isFull ? .limit : end.isTimeout ? .timeout : isDone ? .done : .failure)
    }

    package enum Stop: Sendable { case done, failure, limit, timeout }

    private struct End {
        var status: Int32
        var isExit: Bool
        var isTimeout: Bool
        var isFull: Bool
        /// `nil` when it could not be read to the end.
        var output: Data?
        var errors: Data?
    }

    private func start(
        _ arguments: [String],
        input: FileHandle = .nullDevice,
        timeout: TimeInterval,
        limit: Int = .max
    ) throws -> End {
        guard executable.hasPrefix("/"), access(executable, X_OK) == 0 else { throw POSIXError(.ENOENT) }
        let process = Process()
        process.executableURL = URL(filePath: executable)
        process.arguments = arguments
        // Otherwise git and docker would run as if the user waited for them (PERF-009).
        if Task.currentPriority <= .utility { process.qualityOfService = .utility }
        process.currentDirectoryURL = URL(filePath: "/")
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "C", "HOME": NSHomeDirectory()]
            .merging(environment) { $1 }
        process.standardInput = input
        let output = Collector(limit: limit)
        // The rest is dropped: nobody reads more, and it is no reason to stop the program.
        let errors = Collector(limit: 1 << 20)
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
            guard isTimeout || output.isFull || (isCancellable && Task.isCancelled) else { continue }
            process.terminate()
            if ended.wait(timeout: .now() + 2) == .timedOut { kill(process.processIdentifier, SIGKILL) }
            break
        }
        process.waitUntilExit()
        if isCancellable { try Task.checkCancellation() }
        let answer = output.finish()
        // Only now: nothing is added any more.
        let isFull = output.isFull
        return End(
            status: process.terminationStatus,
            isExit: process.terminationReason == .exit,
            isTimeout: isTimeout,
            isFull: isFull,
            output: answer,
            errors: errors.finish()
        )
    }

    /// Reads while the program runs: a full pipe would stop it.
    private final class Collector: @unchecked Sendable {
        let pipe = Pipe()
        private let limit: Int
        private let data = Mutex(Data())
        private let isDone = DispatchSemaphore(value: 0)

        var isFull: Bool { data.withLock { $0.count >= limit } }

        init(limit: Int) {
            self.limit = limit
            pipe.fileHandleForReading.readabilityHandler = { [self] handle in
                let part = handle.availableData
                if part.isEmpty {
                    handle.readabilityHandler = nil
                    isDone.signal()
                } else {
                    data.withLock { $0 += part.prefix(limit - $0.count) }
                }
            }
        }

        /// - Returns: `nil` when a child that outlived the program still holds the pipe.
        func finish() -> Data? {
            guard isDone.wait(timeout: .now() + 2) == .success else {
                pipe.fileHandleForReading.readabilityHandler = nil
                return nil
            }
            return data.withLock { $0 }
        }
    }
}
