import DustpanExecution
import DustpanModel
import Foundation

/// Turns data from the core into text in the user's language.
extension Reason {
    var text: LocalizedStringResource {
        switch self {
        case .projectInactive(let days): "Project unchanged for \(days) days"
        case .notOpened(let days): "Not opened for \(days) days"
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
        }
    }
}

extension HistoryEntry {
    /// These folders have the same name in every project, so the project comes first.
    var displayName: String {
        guard kind == .nodeModules || kind == .cache else { return name }
        let parent = ((originalPath as NSString).deletingLastPathComponent as NSString).lastPathComponent
        return "\(parent) / \(name)"
    }

    var stateText: LocalizedStringResource? {
        switch state {
        case .done: problem?.text
        case .shown: "Shown only"
        case .restored: "Put back"
        case .gone: "No longer in the Trash"
        case .intended, .unknown: "Result unknown"
        case .skipped, .failed: problem?.text ?? "Not moved"
        }
    }
}

extension HistoryOperation {
    var title: LocalizedStringResource {
        let subjects = changed.isEmpty ? entries : changed
        let count = subjects.count
        let name = subjects[0].displayName
        if status == .unknown || (kind == .restore && changed.isEmpty && entries.contains { $0.state == .unknown }) {
            return count == 1 ? "Result unknown: \(name)" : "Result unknown: \(count) items"
        }
        if kind == .restore {
            if changed.isEmpty { return count == 1 ? "Not put back: \(name)" : "Not put back: \(count) items" }
            return count == 1 ? "Put back: \(name)" : "Put back: \(count) items"
        }
        if changed.isEmpty { return count == 1 ? "Not moved: \(name)" : "Not moved: \(count) items" }
        if count == 1 { return "To Trash: \(name)" }
        switch subjects.allSatisfy({ $0.kind == subjects[0].kind }) ? subjects[0].kind : .folder {
        case .file: return "To Trash: \(count) files"
        case .app: return "To Trash: \(count) apps"
        case .nodeModules: return "To Trash: \(count) node_modules folders"
        case .cache: return "To Trash: \(count) caches"
        case .folder: return "To Trash: \(count) items"
        }
    }

    var subtitle: LocalizedStringResource? {
        let subjects = changed.isEmpty ? entries : changed
        if kind == .trash, subjects.count == 1 {
            return changed.isEmpty ? subjects[0].stateText : subjects[0].reason.text
        }
        // For a restore, the folder the items went back to.
        let folders = Set(
            subjects.map { (($0.originalPath as NSString).deletingLastPathComponent as NSString).lastPathComponent }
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
        case .canRestore, .irreversible: return nil
        case .restored(let count, let total) where count < total: return "Put back \(count) of \(total)"
        case .restored:
            let date = entries.filter { $0.state == .restored }.map(\.updatedAt).max() ?? startedAt
            return
                "Put back on \(date.formatted(.dateTime.day().month(.wide))) at \(date.formatted(date: .omitted, time: .shortened))"
        case .gone: return "No longer in the Trash"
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
