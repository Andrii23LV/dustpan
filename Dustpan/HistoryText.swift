import DustpanExecution
import DustpanModel
import Foundation

/// Turns data from the core into text in the user's language.
extension Reason {
    var text: LocalizedStringResource {
        switch self {
        case .projectInactive(let days): "Project unchanged for \(days) days"
        case .notOpened(let days): "Not opened for \(days) days"
        case .worktreeInactive(let days): "Clean and pushed, unchanged for \(days) days"
        case .cache(let cache): cache.consequence
        case .ignoredInWorktree: "Was not in git, so it is kept in the Trash"
        case .unusedInDocker: "Was not in use"
        case .added(let days): "Added \(days) days ago, last opened unknown"
        case .unchanged(let days): "Unchanged for \(days) days, other dates unknown"
        case .installer(_, isCertain: true): "Installer, already installed"
        case .installer(let app, isCertain: false): "Probably the installer of \(app.escaped), which is installed"
        case .duplicate(let path): "Same contents as “\((path as NSString).lastPathComponent.escaped)”"
        case .notLaunched(let days): "Last launched \(days) days ago"
        case .launchUnknown: "Last launch unknown"
        case .leftover(_, let app):
            "Left by “\(((app as NSString).lastPathComponent as NSString).deletingPathExtension.escaped)”"
        case .sorted(let rule?): "Rule “\(rule.escaped)”"
        case .sorted(nil): "File type"
        }
    }
}

extension Problem {
    var text: LocalizedStringResource {
        switch self {
        case .protectedPlace: "This place is protected"
        case .secretFile: "May contain passwords or keys"
        case .cloudOnly: "Stored only in iCloud"
        case .changed: "Changed after the scan"
        case .reasonExpired: "The reason no longer applies"
        case .missing: "No longer there"
        case .noPermission: "No permission to change it"
        case .placeTaken: "Another file is at its place"
        case .notInTrash: "No longer in the Trash"
        case .interrupted: "Dustpan quit before it got to this item"
        case .system(let code, _): "macOS reported error \(code)"
        case .containsRepository: "Contains another git repository"
        case .commitMissing: "The commit is no longer in the repository"
        case .repositoryMissing: "The repository is no longer there"
        case .worktreeNotRestored: "Its worktree has to be put back first"
        case .git(let message): "Git refused: \(message.escapedLines)"
        case .leftovers: "Some files could not be deleted and are still in its folder"
        case .inUse: "A container uses it now"
        case .docker(let message): "Docker refused: \(message.escapedLines)"
        case .tagsRemoved(let tags, let message):
            "Only some tags are gone: \(tags.map(\.escaped).formatted(.list(type: .and))). Docker refused: \(message.escapedLines)"
        }
    }
}

extension ItemKind {
    var title: LocalizedStringResource {
        switch self {
        case .file: "Files"
        case .folder: "Folders"
        case .app: "Apps"
        case .nodeModules: "node_modules"
        case .cache: "Caches"
        case .worktree: "Worktrees"
        case .dockerImage: "Docker images"
        case .dockerContainer: "Docker containers"
        case .dockerVolume: "Docker volumes"
        case .dockerCache: "Docker build cache"
        }
    }
}

extension HistoryEntry {
    /// For the preview window, which knows only findings (PRV-040).
    var finding: Finding? { trashed.map { Finding(name: displayName, items: [$0]) } }

    /// These folders have the same name in every project, so the project comes first.
    var displayName: String {
        if let docker { return docker.item.title }
        if let worktree {
            let repository = (worktree.repository as NSString).lastPathComponent
            return "\(repository) / \(worktree.branch ?? String(worktree.commit.prefix(7)))".escaped
        }
        guard kind == .nodeModules || kind == .cache else { return name.escaped }
        let parent = ((originalPath as NSString).deletingLastPathComponent as NSString).lastPathComponent
        return "\(parent) / \(name)".escaped
    }

    /// Git downloads nothing and starts no programs for Dustpan, but the user may let it (FR-109).
    var restoreAdvice: LocalizedStringResource? {
        guard kind == .worktree, state == .failed, case .git = problem else { return nil }
        return
            "Dustpan runs git without a network and without programs from the repository. If you trust it, make the worktree with git worktree add in a terminal, then put its files back here"
    }

    var stateText: LocalizedStringResource? {
        switch state {
        case .done: problem?.text ?? (docker == nil ? nil : "Deleted")
        case .shown: "Shown only"
        case .restored: "Put back"
        case .gone: "No longer in the Trash"
        case .intended, .unknown: "Result unknown"
        case .skipped, .failed: problem?.text ?? (docker == nil ? "Not moved" : "Not deleted")
        }
    }
}

extension HistoryOperation {
    /// What the row is about: what changed, or everything when nothing did.
    /// The ignored files of a worktree belong to it and are seen only in the expanded row.
    var subjects: [HistoryEntry] {
        let all = changed.isEmpty ? entries : changed
        let own = all.filter { $0.reason != .ignoredInWorktree }
        return own.isEmpty ? all : own
    }

    var title: LocalizedStringResource {
        let subjects = subjects
        let count = subjects.count
        let name = subjects[0].displayName
        if status == .unknown || (kind == .restore && changed.isEmpty && entries.contains { $0.state == .unknown }) {
            return count == 1 ? "Result unknown: \(name)" : "Result unknown: \(count) items"
        }
        if kind == .restore {
            if changed.isEmpty { return count == 1 ? "Not put back: \(name)" : "Not put back: \(count) items" }
            return count == 1 ? "Put back: \(name)" : "Put back: \(count) items"
        }
        if kind == .delete {
            if changed.isEmpty { return count == 1 ? "Not deleted: \(name)" : "Not deleted: \(count) items" }
            return count == 1 ? "Deleted from Docker: \(name)" : "Deleted from Docker: \(count) items"
        }
        if changed.isEmpty { return count == 1 ? "Not moved: \(name)" : "Not moved: \(count) items" }
        if kind == .sort { return count == 1 ? "Sorted: \(name)" : "Sorted: \(count) files" }
        let worktrees = subjects.count { $0.kind == .worktree }
        if worktrees > 0, worktrees < count { return "Cleaned up: \(count) items" }
        if count == 1 { return worktrees == 1 ? "Worktree removed: \(name)" : "To Trash: \(name)" }
        switch subjects.allSatisfy({ $0.kind == subjects[0].kind }) ? subjects[0].kind : .folder {
        case .file: return "To Trash: \(count) files"
        case .app: return "To Trash: \(count) apps"
        case .nodeModules: return "To Trash: \(count) node_modules folders"
        case .cache: return "To Trash: \(count) caches"
        case .worktree: return "Worktrees removed: \(count)"
        case .folder, .dockerImage, .dockerContainer, .dockerVolume, .dockerCache:
            return "To Trash: \(count) items"
        }
    }

    var subtitle: LocalizedStringResource? {
        let subjects = subjects
        if kind != .restore, subjects.count == 1, kind != .sort || changed.isEmpty {
            return changed.isEmpty ? subjects[0].stateText : subjects[0].reason.text
        }
        if kind == .delete { return "\(subjects.prefix(3).map(\.displayName).formatted(.list(type: .and)))" }
        // For a restore, the folder the items went back to. For sorting, where they are now.
        let folders = Set(
            subjects.map {
                let path = kind == .sort ? $0.resultPath ?? $0.originalPath : $0.originalPath
                return ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent.escaped
            }
        )
        guard !folders.isEmpty else { return nil }
        guard folders.count <= 3 else {
            return kind == .trash ? "From \(folders.count) folders" : "To \(folders.count) folders"
        }
        let list = folders.sorted().formatted(.list(type: .and))
        return kind == .trash ? "From \(list)" : "To \(list)"
    }

    /// Shown next to a success, so that a failure is not hidden behind it.
    var problemText: LocalizedStringResource? {
        guard !changed.isEmpty, problemCount > 0 else { return nil }
        return "Not done: \(problemCount) items"
    }

    var statusText: LocalizedStringResource? {
        switch status {
        case .irreversible where kind == .delete: return "Can't be put back"
        case .canRestore, .irreversible: return nil
        case .restored(let count, let total) where count < total: return "Put back \(count) of \(total)"
        case .restored:
            let date = entries.filter { $0.state == .restored }.map(\.updatedAt).max() ?? startedAt
            return
                "Put back on \(date.formatted(.dateTime.day().month(.wide))) at \(date.formatted(date: .omitted, time: .shortened))"
        case .gone: return kind == .sort ? "No longer in its folder" : "No longer in the Trash"
        case .nothingDone: return entries.allSatisfy { $0.state == .shown } ? "Shown only" : "Nothing changed"
        case .unknown: return "Result unknown"
        }
    }

    var statusSymbol: String {
        switch status {
        case .restored: "checkmark.circle"
        case .gone: "trash.slash"
        case .unknown: "questionmark.circle"
        case .canRestore, .irreversible, .nothingDone: "minus.circle"
        }
    }

    var size: Int64 { (changed.isEmpty ? entries : changed).reduce(0) { $0 + $1.size } }
}
