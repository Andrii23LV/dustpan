import CoreGraphics
import DustpanModel
import DustpanSystem
import Foundation
import QuickLookThumbnailing
import Synchronization

/// Small pictures of files, made by the system and kept only in memory. Asks only for the types that were checked.
public actor Thumbnails {
    public enum Result: Sendable {
        case image(CGImage)
        /// The system could not read the file.
        case failed
        /// Not allowed, no longer needed, or the system did not answer in time.
        case none
    }

    /// Starts the work and returns a way to stop it.
    typealias Source =
        @Sendable (_ file: URL, _ size: CGSize, _ scale: CGFloat, _ done: @escaping @Sendable (CGImage?) -> Void) ->
        @Sendable () -> Void

    private struct Key: Hashable {
        var identity: FileIdentity
        var width, height, scale: CGFloat
    }

    public static let shared = Thumbnails()

    private let source: Source
    private let timeout: Duration
    private let memory: Int
    /// The one used last is at the end.
    private var images: [(key: Key, image: CGImage)] = []
    private var running = 0
    private var waiting: [(id: UUID, start: CheckedContinuation<Void, Never>)] = []
    private var pressure: (any DispatchSourceMemoryPressure)?

    init(source: @escaping Source = Thumbnails.system, timeout: Duration = .seconds(3), memory: Int = 50 << 20) {
        self.source = source
        self.timeout = timeout
        self.memory = memory
    }

    /// Cancel the task when another file is selected: the request stops too.
    public func thumbnail(of file: FilePreview, size: CGSize, scale: CGFloat) async -> Result {
        let key = Key(identity: file.identity, width: size.width, height: size.height, scale: scale)
        await enter()
        defer { leave() }
        // Right before the system gets the path: the file may have changed or left for iCloud while this one waited.
        guard !Task.isCancelled, await file.preview(isRevealed: false) == .quickLook else { return .none }
        if let index = images.firstIndex(where: { $0.key == key }) {
            images.append(images.remove(at: index))
            return .image(images[images.count - 1].image)
        }
        let result = await make(URL(filePath: file.path), size, scale)
        // The system got a place, and another file may have come there since.
        guard (try? FileStatus(path: file.path))?.identity == file.identity else { return .none }
        // Sound without a cover has no picture either, so it must not look damaged.
        if case .failed = result, FileType(file.path) == .system(limit: .max) { return .none }
        if case .image(let image) = result { keep(image, for: key) }
        return result
    }

    /// The window is closed, or the Mac is short of memory.
    public func clear() { images = [] }

    var usedMemory: Int { images.reduce(0) { $0 + $1.image.bytesPerRow * $1.image.height } }

    private func keep(_ image: CGImage, for key: Key) {
        if pressure == nil {
            let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical])
            source.setEventHandler { [weak self] in Task { await self?.clear() } }
            source.activate()
            pressure = source
        }
        images.removeAll { $0.key == key }
        images.append((key, image))
        while usedMemory > memory { images.removeFirst() }
    }

    // MARK: Two at a time

    private func enter() async {
        if running < 2 {
            running += 1
            return
        }
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { start in
                // A place is taken in any case, so that leaving is always the same.
                if Task.isCancelled {
                    running += 1
                    start.resume()
                } else {
                    waiting.append((id, start))
                }
            }
        } onCancel: {
            Task { await self.skip(id) }
        }
    }

    private func leave() {
        running -= 1
        guard running < 2, !waiting.isEmpty else { return }
        running += 1
        waiting.removeFirst().start.resume()
    }

    /// A cancelled one does not wait. It passes through without asking the system.
    private func skip(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        running += 1
        waiting.remove(at: index).start.resume()
    }

    // MARK: One request

    private func make(_ file: URL, _ size: CGSize, _ scale: CGFloat) async -> Result {
        let answer = Answer()
        let timer = Task {
            try await Task.sleep(for: timeout)
            answer.stop()
        }
        defer { timer.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                answer.wait(continuation)
                let stop = source(file, size, scale) { image in answer.finish(image.map(Result.image) ?? .failed) }
                answer.onStop(stop)
            }
        } onCancel: {
            answer.stop()
        }
    }

    /// The first of three wins: the system, the time limit, the cancellation.
    private final class Answer: Sendable {
        private struct State {
            var result: Result?
            var continuation: CheckedContinuation<Result, Never>?
            var isStopped = false
            var stop: (@Sendable () -> Void)?
        }
        private let state = Mutex(State())

        func wait(_ continuation: CheckedContinuation<Result, Never>) {
            let result = state.withLock { state in
                if state.result == nil { state.continuation = continuation }
                return state.result
            }
            if let result { continuation.resume(returning: result) }
        }

        func finish(_ result: Result) {
            let continuation = state.withLock { state in
                guard state.result == nil else { return CheckedContinuation<Result, Never>?.none }
                state.result = result
                defer { state.continuation = nil }
                return state.continuation
            }
            continuation?.resume(returning: result)
        }

        func onStop(_ stop: @escaping @Sendable () -> Void) {
            let isStopped = state.withLock { state in
                state.stop = stop
                return state.isStopped
            }
            if isStopped { stop() }
        }

        func stop() {
            let stop = state.withLock { state in
                guard state.result == nil else { return (@Sendable () -> Void)?.none }
                state.isStopped = true
                return state.stop
            }
            finish(.none)
            stop?()
        }
    }

    private static let system: Source = { file, size, scale, done in
        // Without `.icon`: the app shows the icon itself, at once.
        let request = QLThumbnailGenerator.Request(
            fileAt: file,
            size: size,
            scale: scale,
            representationTypes: .thumbnail
        )
        nonisolated(unsafe) let sent = request
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { picture, _ in done(picture?.cgImage) }
        return { QLThumbnailGenerator.shared.cancel(sent) }
    }
}
