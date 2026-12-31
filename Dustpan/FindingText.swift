import DustpanModel
import Foundation
import UniformTypeIdentifiers

extension Int64 {
    var sizeText: String { formatted(.byteCount(style: .file)) }
    /// Sizes of folders are never exact (FR-002).
    var aboutText: String { "≈ " + sizeText }
}

extension Date {
    /// "today at 15:42", "28 December 2026 at 09:12"
    var relativeText: String {
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        formatter.formattingContext = .middleOfSentence
        return formatter.string(from: self)
    }
}

nonisolated extension String {
    /// A name may hide what it is: "gpj.exe" can look like "exe.jpg".
    var escaped: String {
        let isHidden = { (scalar: Unicode.Scalar) in
            [.control, .lineSeparator, .paragraphSeparator].contains(scalar.properties.generalCategory)
                || scalar.properties.isBidiControl
        }
        guard unicodeScalars.contains(where: isHidden) else { return self }
        return unicodeScalars.map { isHidden($0) ? "\\u{\(String($0.value, radix: 16))}" : String($0) }.joined()
    }

    /// A message of a program: its lines stay.
    var escapedLines: String { components(separatedBy: "\n").map(\.escaped).joined(separator: "\n") }

    /// One word for the shell, whatever is in it. `nil` with hidden characters: a terminal may take them for keys.
    var shellQuoted: String? {
        guard escaped == self else { return nil }
        let isPlain = !isEmpty && wholeMatch(of: /[A-Za-z0-9@%+=:,.\/_-]+/) != nil
        return isPlain ? self : "'" + replacing("'", with: #"'\''"#) + "'"
    }

    /// `~/Work/app` for a path inside the home folder.
    func shortened(home: String) -> String {
        (hasPrefix(home + "/") ? "~" + dropFirst(home.count) : self).escaped
    }
}

extension Cache {
    var title: LocalizedStringResource {
        switch self {
        case .derivedData: "Xcode DerivedData"
        case .npm: "npm cache"
        case .npx: "npx cache"
        case .pnpmStore: "pnpm store"
        case .pnpmMetadata: "pnpm cache"
        case .yarn: "Yarn cache"
        case .yarnBerry: "Yarn Berry cache"
        case .bun: "Bun cache"
        case .uv: "uv cache"
        case .pip: "pip cache"
        case .homebrew: "Homebrew cache"
        case .nodeGyp: "node-gyp cache"
        case .nvm: "nvm cache"
        case .torch: "PyTorch models"
        case .rembg: "rembg models"
        }
    }

    /// What happens after the cache is gone (FR-130).
    var consequence: LocalizedStringResource {
        switch self {
        case .derivedData: "Xcode will make it again, the first build will take longer"
        case .npm, .pnpmMetadata, .yarn, .yarnBerry, .bun, .uv, .pip:
            "Packages will be downloaded again when needed"
        case .npx: "Tools started with npx will be downloaded again"
        case .pnpmStore: "Packages will be downloaded again. Projects already installed keep working"
        case .homebrew: "Old downloads, installed apps are not affected"
        case .nodeGyp: "Node.js headers will be downloaded again when needed"
        case .nvm: "Node.js archives, installed versions are not affected"
        case .torch, .rembg: "Models will be downloaded again, but your own ones won't"
        }
    }
}

extension Blocker {
    /// Follows "Can't remove: ".
    var text: LocalizedStringResource {
        switch self {
        case .changedFiles(let count): "\(count) changed files"
        case .hiddenChanges(let count): "\(count) files whose changes git was told to ignore"
        case .unpushedCommits(let count): "\(count) unpushed commits"
        case .noRemote: "the repository has no remote"
        case .locked: "the worktree is locked"
        case .submodules: "contains submodules"
        case .nestedRepository: "contains another repository or worktree"
        case .unfinishedOperation: "a merge or rebase isn't finished"
        case .folderMissing: "the folder is no longer there"
        case .ownPrograms: "git would start a program from the repository's settings"
        case .noLockfile: "no lockfile"
        case .trackedByGit: "git tracks these files"
        case .active(let days): days == 0 ? "changed today" : "changed \(days) days ago"
        case .unknownActivity: "last change unknown"
        case .inUse(let name): "in use by “\(name.escaped)”"
        case .cloudOnly: "some files are only in iCloud"
        case .unreadable: "some files can't be read"
        case .backgroundItem: "starts by itself in the background"
        }
    }

    var advice: LocalizedStringResource? {
        switch self {
        case .changedFiles: "Commit or discard the changes, then scan again"
        case .hiddenChanges:
            "Look at the files marked assume-unchanged or skip-worktree. Git would delete them silently"
        case .unpushedCommits: "Push the branch, then scan again"
        case .noRemote: "Without a remote, the commits exist only on this Mac"
        case .locked: "Unlock it with git worktree unlock if you no longer need it"
        case .noLockfile: "Without a lockfile, the same versions can't be installed again"
        case .inUse(let name): "Quit “\(name.escaped)”, then scan again"
        case .backgroundItem: "Turn it off in System Settings › General › Login Items, then scan again"
        case .ownPrograms:
            "Look at the filter, lfs and includeIf entries in the git config of the repository. Dustpan never starts such programs"
        case .folderMissing: "Git still remembers it. The command git worktree prune cleans up such records"
        default: nil
        }
    }
}

extension Problem {
    /// What to do after "Not moved" (ERR-001).
    var advice: LocalizedStringResource {
        switch self {
        case .changed, .reasonExpired, .missing: "Scan again to see the current state"
        case .noPermission: "Allow access in System Settings, then press Try Again"
        case .docker, .tagsRemoved, .inUse: "Look at it in Docker, then scan again"
        case .git: "Look at the worktree in a terminal, then press Try Again"
        default: "Check it in Finder. Nothing has been deleted"
        }
    }
}

extension CleaningModel.Group {
    var title: LocalizedStringResource {
        switch self {
        case .worktrees: "Worktrees"
        case .nodeModules: "node_modules"
        case .caches: "Caches"
        case .oldFiles: "Old"
        case .duplicates: "Duplicates"
        case .apps: "Apps"
        case .unknownApps: "Last launch unknown"
        case .leftovers: "Leftovers"
        }
    }

    func countText(_ count: Int) -> LocalizedStringResource {
        switch self {
        case .worktrees: "\(count) worktrees"
        case .nodeModules: "\(count) node_modules folders"
        case .caches: "\(count) caches"
        case .oldFiles: "\(count) old files"
        case .duplicates: "\(count) files with copies"
        case .apps: "\(count) apps"
        case .unknownApps: "\(count) with an unknown last launch"
        case .leftovers: "\(count) leftovers"
        }
    }
}

extension Finding {
    var title: String {
        if case .cache(let cache) = reason { return String(localized: cache.title) }
        if let owner {
            return ((owner as NSString).lastPathComponent as NSString).deletingPathExtension.escaped + " / "
                + name.escaped
        }
        return name.escaped
    }

    /// "PNG image · 24.7 MB"
    var typeAndSize: String {
        let type =
            switch kind {
            case .file: items[0].typeName
            case .folder: UTType.folder.localizedDescription ?? ""
            case .app: UTType.application.localizedDescription ?? ""
            case .worktree: "Git worktree"
            case .nodeModules: "Node.js"
            default: String(localized: "Cache")
            }
        // The system gives "папка" but "Образ диска".
        return [type.prefix(1).uppercased() + type.dropFirst(), size > 0 ? size.sizeText : ""].filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    /// Another copy that stays is another file to show.
    var previewID: String { (duplicate?.kept ?? items[0]).path }

    /// When it changes, the preview window starts over.
    func lookID(isInTrash: Bool) -> AnyHashable {
        // Finder changes the date of a folder just by opening it, so in the Trash only the path counts.
        if isInTrash || kind == .file { return previewID }
        return kind == .worktree || kind == .app ? AnyHashable(self) : AnyHashable(items)
    }

    /// All files of a group with the same content; otherwise the items themselves.
    /// Always in the same order, "a.pdf" before "a (1).pdf": a click must not move the rows.
    var copies: [Item] {
        guard let duplicate else { return items }
        return ([duplicate.kept] + items).sorted { ($0.path.count, $0.path) < ($1.path.count, $1.path) }
    }

    /// As many as fit in the panel. The one that stays is always there (PRV-023).
    func shownCopies(limit: Int = 20) -> [Item] {
        let shown = copies.prefix(limit)
        guard let kept = duplicate?.kept, !shown.contains(kept) else { return Array(shown) }
        // At the end: at the beginning it would move the other rows under the pointer.
        return shown.dropLast() + [kept]
    }

    var statusText: String {
        guard canBeRemoved else {
            // All of them, not only the first (FR-101).
            let reasons = blockers.map { String(localized: $0.text) }.joined(separator: ", ")
            return String(localized: "Can't remove: \(reasons)")
        }
        let text = String(localized: reason.text)
        return hasLocalDeploy ? text + ". " + String(localized: "Contains a local deploy") : text
    }

    /// Worth a second number only when clearly less comes back (FR-002).
    var freesLess: Bool { Double(guaranteedSize) < Double(size) * 0.95 }

    struct Fact: Identifiable {
        var id: String { title.key }
        var title: LocalizedStringResource
        var value: String
    }

    var facts: [Fact] {
        var facts: [Fact] = []
        func add(_ title: LocalizedStringResource, _ value: LocalizedStringResource) {
            facts.append(Fact(title: title, value: String(localized: value)))
        }
        if !canBeRemoved {
            facts.append(
                Fact(title: "Why it stays", value: blockers.map { String(localized: $0.text) }.joined(separator: "\n"))
            )
            let advice = blockers.compactMap(\.advice).map { String(localized: $0) }
            if !advice.isEmpty { facts.append(Fact(title: "What to do", value: advice.joined(separator: "\n"))) }
        }
        if let worktree {
            if let branch = worktree.branch {
                if canBeRemoved {
                    add("Branch", "\(branch.escaped), stays in the repository")
                } else {
                    add("Branch", "\(branch.escaped)")
                }
            } else {
                add("Branch", "None, commit \(String(worktree.commit.prefix(7)))")
            }
            if let main = worktree.mergedInto { add("Merged", "Already in \(main.escaped)") }
            if let date = worktree.lastFetch {
                add("Last fetch", "\(date.relativeText)")
            } else {
                add("Last fetch", "Unknown")
            }
            if canBeRemoved {
                if worktree.ignoredFiles.isEmpty {
                    add("Ignored files", "Only what can be made again")
                } else {
                    let files = worktree.ignoredFiles.prefix(8).map(\.escaped).joined(separator: "\n")
                    let more = worktree.ignoredFiles.count - 8
                    let rest = more > 0 ? "\n" + String(localized: "and \(more) more") : ""
                    facts.append(
                        Fact(title: "Go to the Trash separately", value: files + rest)
                    )
                }
            }
        }
        if let lastActivity, !lastActivity.isEmpty { add("Last change", "\(lastActivity.escaped)") }
        if items.count > 1, duplicate == nil { add("Folders", "\(items.count) folders") }
        if case .cache(let cache) = reason { add("What happens", cache.consequence) }
        if size > 0, freesLess {
            add("Size", "\(size.aboutText), at least \(guaranteedSize.sizeText) will be freed")
        }
        if canBeRemoved {
            switch kind {
            case .worktree:
                add("How to put back", "Dustpan makes the worktree again at the same commit and puts its files back")
            case .nodeModules: add("How to put back", "From the Trash, or install the packages again")
            default: add("How to put back", "From the Trash")
            }
        }
        return facts
    }
}
