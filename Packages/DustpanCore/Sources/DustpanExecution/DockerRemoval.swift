import DustpanModel
import DustpanSystem
import Foundation

/// Docker is off, or the current context is not the one the user saw.
public struct DockerUnavailable: Error {}

extension Executor {
    /// Only what the user confirmed, one by one, by ID or name (FR-209). Cannot be undone.
    public func removeFromDocker(
        _ items: [DockerItem],
        context: String,
        progress: @Sendable (OperationProgress) async -> Void = { _ in }
    ) async throws -> OperationResult<DockerItem> {
        guard let docker, docker.state() == .ready(context: context) else { throw DockerUnavailable() }
        return try await perform(items, kind: .delete, undoOf: nil, name: \.name, progress: progress) {
            item,
            operation in
            var item = item
            // The scan may be old, and the history keeps this number for good.
            if item.kind == .buildCache, let size = try? docker.oldCacheSize(context) {
                (item.size, item.guaranteedSize) = (size, size)
            }
            let entry = try journal.addIntent(
                item.record,
                linkCount: 1,
                docker: DockerRecord(context: context, item: item),
                operation: operation,
                volumeUUID: "",
                at: .now
            )
            let outcome = remove(item, context: context, docker: docker)
            return (
                OperationResult.Line(subject: item, outcome: outcome),
                { [journal] in
                    try journal.update(entry, state: outcome.state, problem: outcome.problem, at: .now)
                }
            )
        }
    }

    private func remove(_ item: DockerItem, context: String, docker: Docker) -> Outcome {
        do {
            if let problem = try Self.check(item, context: context, docker: docker) { return .skipped(problem) }
        } catch {
            // Only a question so far: whatever went wrong, nothing was touched.
            return .skipped(Self.problem(error))
        }
        var removed: [String] = []
        do {
            // Every name on its own: an ID with several tags would need "--force" (FR-210).
            for reference in item.references {
                guard try mutator.removeDocker(item.kind, reference, context: context, docker: docker) else {
                    return .shown
                }
                removed.append(reference)
            }
            return .done
        } catch {
            // The connection may have broken after Docker got the request, so only Docker knows what happened.
            let problem = Self.problem(error)
            switch Self.presence(of: item, context: context, docker: docker) {
            case .gone: return .done
            case nil: return .unknown
            // Killed halfway, the command may still have reached Docker.
            case .there where (error as? Command.Failure)?.isTimeout == true: return .unknown
            case .there where removed.isEmpty: return .failed(problem)
            case .there, .changed:
                guard case .docker(let message) = problem else { return .unknown }
                return .failed(.tagsRemoved(removed, message: message))
            }
        }
    }

    private static func problem(_ error: any Error) -> Problem {
        guard let failure = error as? Command.Failure else { return Problem(error) }
        return .docker(failure.message.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private enum Presence { case there, changed, gone }

    /// - Returns: `nil` when Docker does not say.
    private static func presence(of item: DockerItem, context: String, docker: Docker?) -> Presence? {
        guard let docker else { return nil }
        do {
            switch item.kind {
            case .buildCache:
                let size = try docker.oldCacheSize(context)
                return size == 0 ? .gone : size == item.size ? .there : nil
            case .image:
                guard let now = try docker.images(context, ids: [item.id]).first else { return .gone }
                return now.tags == item.tags && now.digests == item.digests ? .there : .changed
            case .container:
                return try docker.containers(context).contains { $0.id == item.id } ? .there : .gone
            case .volume:
                // Another volume may have the same name already (FR-211).
                let now = try docker.volumes(context, names: [item.id]).first
                return now != nil && now?.createdAt == item.createdAt ? .there : .gone
            }
        } catch {
            return nil
        }
    }

    /// Whether it is still what the user saw, and still not needed (SAFE-004).
    private static func check(_ item: DockerItem, context: String, docker: Docker) throws -> Problem? {
        switch item.kind {
        case .image:
            // By tag, to see where every tag points now (FR-210).
            let found = try docker.images(context, ids: item.tags + [item.id])
            guard found.contains(where: { $0.id == item.id }) else { return .missing }
            guard found.count == item.tags.count + 1,
                found.allSatisfy({ $0.id == item.id && $0.tags == item.tags })
            else { return .changed }
            return try docker.containers(context).contains { $0.imageID == item.id } ? .inUse : nil
        case .container:
            guard let now = try docker.containers(context).first(where: { $0.id == item.id }) else { return .missing }
            guard now.isStopped else { return .inUse }
            return now.stoppedAt == item.stoppedAt ? nil : .changed
        case .volume:
            guard let now = try docker.volumes(context, names: [item.id]).first else { return .missing }
            // A volume has no ID: another one may have the same name (FR-211).
            guard let date = item.createdAt, now.createdAt == date else { return .changed }
            return try docker.containers(context).contains { $0.volumes.contains(item.id) } ? .inUse : nil
        case .buildCache:
            // Docker itself takes only records that are old enough.
            return item.size > 0 ? nil : .missing
        }
    }

    /// Settles what a crash left unfinished (SAFE-003).
    static func recoverDocker(_ journal: Journal, _ docker: Docker?) throws {
        for entry in try journal.operations().flatMap(\.entries) where entry.state == .intended {
            guard let record = entry.docker else { continue }
            // The name may belong to another computer by now (FR-201).
            let docker = docker?.state() == .ready(context: record.context) ? docker : nil
            switch presence(of: record.item, context: record.context, docker: docker) {
            case .there: try journal.update(entry.id, state: .skipped, problem: .interrupted, at: .now)
            case .gone: try journal.update(entry.id, state: .done, at: .now)
            case .changed, nil: try journal.update(entry.id, state: .unknown, at: .now)
            }
        }
    }
}

extension DockerItem {
    /// The history keeps files and Docker objects in one list.
    fileprivate var record: Item {
        let kind: ItemKind =
            switch kind {
            case .image: .dockerImage
            case .container: .dockerContainer
            case .volume: .dockerVolume
            case .buildCache: .dockerCache
            }
        return Item(
            kind: kind,
            path: name.isEmpty ? id : name,
            size: size,
            guaranteedSize: guaranteedSize,
            identity: FileIdentity(volumeID: 0, fileID: 0, size: size, modifiedAt: createdAt ?? .distantPast),
            reason: .unusedInDocker
        )
    }
}
