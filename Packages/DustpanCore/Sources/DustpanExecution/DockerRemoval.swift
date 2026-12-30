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
            // Every tag on its own: an ID with several tags would need "--force" (FR-210).
            var references = [item.id]
            if item.kind == .image, let digest = item.digests.first {
                references = item.tags.isEmpty ? [digest] : item.tags
            }
            var isDone = true
            for reference in references {
                let isRemoved = try mutator.removeDocker(item.kind, reference, context: context, docker: docker)
                isDone = isDone && isRemoved
            }
            return isDone ? .done : .shown
        } catch let failure as Command.Failure {
            // Killed halfway, the command may still have reached Docker.
            guard !failure.isTimeout else { return .unknown }
            return .failed(.docker(failure.message.trimmingCharacters(in: .whitespacesAndNewlines)))
        } catch {
            return .failed(Problem(error))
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
            return nil
        }
    }

    /// Settles what a crash left unfinished (SAFE-003).
    static func recoverDocker(_ journal: Journal, _ docker: Docker?) throws {
        for entry in try journal.operations().flatMap(\.entries) where entry.state == .intended {
            guard let record = entry.docker else { continue }
            let isThere: Bool? =
                switch record.item.kind {
                case .buildCache: nil
                case .image: try? docker?.images(record.context, ids: [record.item.id]).isEmpty == false
                case .container:
                    try? docker?.containers(record.context).contains { $0.id == record.item.id }
                case .volume: try? docker?.volumes(record.context, names: [record.item.id]).isEmpty == false
                }
            switch isThere {
            case true?: try journal.update(entry.id, state: .skipped, problem: .interrupted, at: .now)
            case false?: try journal.update(entry.id, state: .done, at: .now)
            case nil: try journal.update(entry.id, state: .unknown, at: .now)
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
