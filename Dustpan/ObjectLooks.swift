import DustpanModel
import DustpanPreview
import DustpanSystem
import SwiftUI

// What the preview window shows for everything the system has no preview for (PRV-030 … PRV-034).

/// What is known without the content: in the middle, like every empty state of the app.
struct FactsLook<Icon: View, More: View>: View {
    let facts: [Finding.Fact]
    @ViewBuilder let icon: Icon
    @ViewBuilder let more: More

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 24) {
                    icon
                    Group {
                        if !facts.isEmpty {
                            Panel {
                                ForEach(facts) { fact in
                                    HStack(alignment: .firstTextBaseline, spacing: 16) {
                                        Text(fact.title).foregroundStyle(.quiet).frame(width: 130, alignment: .leading)
                                        Text(verbatim: fact.value).frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .accessibilityElement(children: .combine)
                                    if fact.id != facts.last?.id { Divider() }
                                }
                            }
                        }
                        more
                    }
                    .textSelection(.enabled)
                    .frame(maxWidth: 480)
                }
                .padding(24)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
        }
    }
}

extension FactsLook where More == EmptyView {
    init(facts: [Finding.Fact], @ViewBuilder icon: () -> Icon) {
        self.init(facts: facts, icon: icon) {}
    }
}

/// Most previews are ready at once, so this one does not flash.
struct LateProgress: View {
    var title: LocalizedStringKey = "Preparing preview…"
    @State private var isLate = false

    var body: some View {
        ProgressView(title)
            .opacity(isLate ? 1 : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task {
                try? await Task.sleep(for: .milliseconds(500))
                isLate = true
            }
    }
}

/// Why there is nothing to show, and what can be done about it.
private struct ObstacleLook: View {
    let obstacle: PreviewContent.Obstacle
    let kind: ItemKind
    let isBusy: Bool
    /// `nil` for things in the Trash: a scan does not look there.
    let scan: (() -> Void)?

    var body: some View {
        ContentUnavailableView {
            Label {
                Text(obstacle.text(for: kind))
            } icon: {
                Image(systemName: obstacle.symbol)
            }
        } actions: {
            if let scan, obstacle == .changed || obstacle == .missing {
                Button("Scan Again", systemImage: "arrow.clockwise", action: scan)
                    .pointerStyle(.link)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isBusy)
            } else if obstacle == .noAccess {
                GrantAccessButton().keyboardShortcut(.defaultAction)
            }
        }
    }
}

extension PreviewContent.Obstacle {
    fileprivate func text(for kind: ItemKind) -> LocalizedStringResource {
        switch (self, kind) {
        case (.changed, .worktree): "The worktree has changed since the scan"
        case (.changed, .app): "Another app is here since the scan"
        case (.missing, .app): "The app is no longer there"
        case (.changed, _): "Another folder is here since the scan"
        case (.missing, _): "The folder is no longer there"
        case (.noAccess, _): "No access to the folder"
        case (.cloudOnly, _): "The folder is stored in iCloud"
        case (.noPreview, _), (.tooLarge, _), (.damaged, _): "The folder can't be shown"
        }
    }
}

/// One line of a list: what it is and how much it takes.
private struct ContentRow<Icon: View>: View {
    let title: String
    var note: String?
    /// How much this is next to the largest one.
    var share: Double?
    let size: String
    @ViewBuilder let icon: Icon

    var body: some View {
        HStack(spacing: 12) {
            icon
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: title).lineLimit(1).truncationMode(.middle)
                if let note { Text(verbatim: note).font(.callout).foregroundStyle(.quiet) }
            }
            Spacer(minLength: 12)
            if let share { ShareBar(share: share, color: .accentColor).frame(width: 90) }
            Text(verbatim: size).monospacedDigit().frame(width: 80, alignment: .trailing)
        }
        .tableRow()
        .accessibilityElement(children: .combine)
    }
}

/// How much there is in all, under a list.
private struct ContentSummary: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(.callout).foregroundStyle(.quiet).monospacedDigit()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .overlay(alignment: .top) { Divider() }
    }
}

// MARK: Folders

/// What takes the space in a folder (PRV-030).
struct FolderLook: View {
    let finding: Finding
    let home: String
    let isBusy: Bool
    let scan: (() -> Void)?
    @State private var content: PreviewContent?

    var body: some View {
        Group {
            switch content {
            case .folder(let folder) where folder.entries.isEmpty:
                ContentUnavailableView("The folder is empty", systemImage: "folder")
            case .folder(let folder): list(of: folder)
            case .unavailable(let obstacle):
                ObstacleLook(obstacle: obstacle, kind: .folder, isBusy: isBusy, scan: scan)
            default: ProgressView("Counting what is inside…")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            await load()
            // Until the window shows something else: the folder may go away or come back (PRV-030).
            while (try? await Task.sleep(for: .seconds(1))) != nil {
                if needsReload { await load() }
            }
        }
    }

    private var folders: [FolderPreview] {
        finding.items.map { FolderPreview(path: $0.path, identity: $0.identity) }
    }

    private var needsReload: Bool {
        guard case .folder(let shown) = content else { return true }
        guard folders.count > 1 else { return folders[0].obstacle != nil }
        return folders.count { $0.obstacle == nil } != shown.entries.count
    }

    private func load() async {
        let folders = folders
        guard folders.count > 1 else {
            content = await folders[0].preview(isRevealed: false)
            return
        }
        // A project with several packages has several folders in one row.
        let entries = zip(finding.items, folders).filter { $1.obstacle == nil }.map { item, _ in
            FolderContents.Entry(path: item.path, isFolder: true, size: item.size)
        }
        content =
            entries.isEmpty
            ? .unavailable(.missing) : .folder(FolderContents(entries: entries.sorted { $0.size > $1.size }))
    }

    private func list(of folder: FolderContents) -> some View {
        VStack(spacing: 0) {
            List {
                let largest = folder.entries[0].size
                ForEach(folder.entries) { entry in
                    ContentRow(
                        title: finding.items.count > 1 ? entry.path.shortened(home: home) : entry.name.escaped,
                        note: entry.note.map { String(localized: $0.text) }
                            ?? entry.fileCount.map { String(localized: "\($0) files") },
                        share: largest > 0 ? Double(entry.size) / Double(largest) : 0,
                        size: entry.size == 0 && entry.note != nil ? "—" : entry.size.sizeText
                    ) { EntryIcon(entry: entry) }
                }
            }
            .plainList()
            ContentSummary(text: summary(of: folder))
        }
    }

    private func summary(of folder: FolderContents) -> String {
        if finding.items.count > 1 { return String(localized: "\(folder.entries.count) folders") }
        var parts = [String(localized: "\(folder.fileCount) files")]
        if folder.more > 0 {
            parts.append(
                String(localized: "The \(folder.entries.count) largest are shown, \(folder.more) more are not")
            )
        }
        if !folder.isComplete { parts.append(String(localized: FolderContents.Note.unreadable.text)) }
        return parts.joined(separator: ". ")
    }
}

extension FolderContents.Note {
    fileprivate var text: LocalizedStringResource {
        switch self {
        case .cloudOnly: "Only in iCloud"
        case .unreadable: "Not everything could be read"
        case .otherVolume: "Another disk, it stays as it is"
        }
    }
}

// MARK: Archives

/// PRV-032
struct ArchiveLook: View {
    let archive: ArchiveContents

    var body: some View {
        if archive.entries.isEmpty {
            ContentUnavailableView("The archive is empty", systemImage: "archivebox")
        } else {
            VStack(spacing: 0) {
                // By the place in the list: an archive may have the same path twice.
                List(Array(archive.entries.enumerated()), id: \.offset) { _, entry in
                    ContentRow(title: entry.path.escaped, size: entry.size?.sizeText ?? "—") {
                        ItemIcon(kind: entry.isFolder ? .folder : .file, name: entry.path)
                    }
                }
                .plainList()
                ContentSummary(text: summary)
            }
        }
    }

    private var summary: String {
        if archive.isCut { return String(localized: "The first \(archive.entries.count) lines are shown") }
        let count = String(localized: "\(archive.entries.count) items")
        return archive.isComplete ? count : count + ". " + String(localized: FolderContents.Note.unreadable.text)
    }
}

// MARK: Worktrees and apps

/// Loads what a worktree or an app shows, and again when it goes away or comes back.
private struct SourceLook<Source: FolderSource, Content: View>: View {
    let source: Source
    let kind: ItemKind
    /// They stay when the rest cannot be shown: they may say what to do about it.
    let facts: [Finding.Fact]
    let isBusy: Bool
    let scan: (() -> Void)?
    @ViewBuilder let look: (PreviewContent) -> Content
    @State private var content: PreviewContent?

    var body: some View {
        Group {
            switch content {
            case .unavailable(let obstacle):
                FactsLook(facts: facts) { ObstacleLook(obstacle: obstacle, kind: kind, isBusy: isBusy, scan: scan) }
            case let content?: look(content)
            case nil: LateProgress()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            var obstacle = source.obstacle
            content = await source.preview(isRevealed: false)
            while (try? await Task.sleep(for: .seconds(1))) != nil {
                guard source.obstacle != obstacle else { continue }
                obstacle = source.obstacle
                content = await source.preview(isRevealed: false)
            }
        }
    }
}

/// What was done here, and what git does not keep (PRV-031).
struct WorktreeLook: View {
    let finding: Finding
    let isBusy: Bool
    let scan: (() -> Void)?

    var body: some View {
        let item = finding.items[0]
        let worktree = finding.worktree ?? .init(repository: "", branch: nil, commit: "")
        SourceLook(
            source: WorktreePreview(path: item.path, identity: item.identity, worktree: worktree),
            kind: .worktree,
            facts: finding.facts,
            isBusy: isBusy,
            scan: scan
        ) { content in
            if case .worktree(let contents) = content {
                // The list below says more about the ignored files.
                FactsLook(
                    facts: finding.facts.filter { !["Ignored files", "Go to the Trash separately"].contains($0.id) }
                ) {
                    FindingIcon(finding: finding, size: 96)
                } more: {
                    commits(contents.commits)
                    if !contents.ignored.isEmpty { ignored(contents) }
                }
            }
        }
    }

    private func commits(_ commits: [WorktreeContents.Commit]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Last commits").font(.headline).accessibilityAddTraits(.isHeader)
            Panel {
                ForEach(commits) { commit in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(verbatim: String(commit.id.prefix(7))).font(.callout.monospaced()).foregroundStyle(.quiet)
                        Text(verbatim: commit.subject.escaped).lineLimit(2)
                        Spacer(minLength: 8)
                        Text(commit.date, format: .dateTime.day().month().year()).foregroundStyle(.quiet)
                            .monospacedDigit().fixedSize()
                    }
                    .accessibilityElement(children: .combine)
                    if commit.id != commits.last?.id { Divider() }
                }
            }
        }
    }

    private func ignored(_ contents: WorktreeContents) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Ignored files").font(.headline).accessibilityAddTraits(.isHeader)
            Panel(spacing: 6) {
                ForEach(contents.ignored) { file in
                    HStack(spacing: 10) {
                        ItemIcon(kind: file.isFolder ? .folder : .file, name: file.path, size: 16)
                        Text(verbatim: file.path.escaped).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 8)
                        if finding.canBeRemoved {
                            Text(file.goesToTrash ? "To the Trash" : "Can be made again").foregroundStyle(.quiet)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
                if contents.more > 0 { Text("and \(contents.more) more").foregroundStyle(.quiet) }
            }
        }
    }
}

/// Where the app comes from (PRV-033).
struct AppLook: View {
    let finding: Finding
    let isBusy: Bool
    let scan: (() -> Void)?

    var body: some View {
        let item = finding.items[0]
        SourceLook(
            source: AppPreview(path: item.path, identity: item.identity),
            kind: .app,
            facts: finding.facts,
            isBusy: isBusy,
            scan: scan
        ) { content in
            if case .app(let app) = content {
                FactsLook(facts: app.facts + finding.facts) { FindingIcon(finding: finding, size: 96) }
            }
        }
    }
}

extension AppFacts {
    fileprivate var facts: [Finding.Fact] {
        [
            Finding.Fact(title: "Version", value: version?.escaped ?? String(localized: "Unknown")),
            Finding.Fact(title: "Developer", value: developer.text),
            Finding.Fact(
                title: "Installed",
                value: installedAt?.formatted(date: .long, time: .omitted) ?? String(localized: "Unknown")
            ),
        ]
    }
}

extension AppFacts.Developer {
    fileprivate var text: String {
        switch self {
        case .named(let name): name.escaped
        case .appStore: String(localized: "Not named, the app is from the App Store")
        case .apple: "Apple"
        case .unknown: String(localized: "Unknown: there is no signature that Apple confirms")
        }
    }
}

// MARK: Docker

/// Only what the scan knows. Nobody looks into a volume (PRV-034).
struct DockerLook: View {
    let row: DockerContent.Row

    var body: some View {
        if row.items.count == 1 {
            FactsLook(facts: facts(of: row.items[0])) { SymbolIcon(name: row.items[0].kind.symbol, size: 96) }
        } else {
            VStack(spacing: 0) {
                List(row.items) { item in
                    ContentRow(
                        title: item.title,
                        note: item.details(separator: " · "),
                        share: row.items[0].size > 0 ? Double(item.size) / Double(row.items[0].size) : 0,
                        size: item.size.sizeText
                    ) { SymbolIcon(name: item.kind.symbol, size: 32) }
                }
                .plainList()
                ContentSummary(text: String(localized: "\(row.items.count) items"))
            }
        }
    }

    private func facts(of item: DockerItem) -> [Finding.Fact] {
        func date(_ date: Date) -> String { date.formatted(date: .long, time: .omitted) + " (" + date.agoText + ")" }
        var facts = [Finding.Fact(title: "Why", value: String(localized: row.reason))]
        if !item.tags.isEmpty {
            facts.append(.init(title: "Tags", value: item.tags.map(\.escaped).joined(separator: "\n")))
        }
        if let createdAt = item.createdAt { facts.append(.init(title: "Created", value: date(createdAt))) }
        if let stoppedAt = item.stoppedAt { facts.append(.init(title: "Stopped", value: date(stoppedAt))) }
        let size = item.size.sizeText
        facts.append(
            .init(
                title: "Size",
                value: item.guaranteedSize < item.size
                    ? String(localized: "\(size), at least \(item.guaranteedSize.sizeText) will be freed") : size
            )
        )
        if let place = item.mountPoint { facts.append(.init(title: "Mount point in Docker", value: place.escaped)) }
        if item.kind == .volume {
            facts.append(.init(title: "Contents", value: String(localized: "Dustpan doesn't look inside volumes")))
        }
        facts.append(.init(title: "How to restore", value: String(localized: row.recovery)))
        return facts
    }
}

/// A small picture for what the system may show, the icon for the rest. The rules are the same as for a selected file.
private struct EntryIcon: View {
    let entry: FolderContents.Entry
    @State private var picture: CGImage?
    @Environment(\.displayScale) private var scale
    private static let size: CGFloat = 32

    var body: some View {
        Group {
            if let picture {
                Image(decorative: picture, scale: scale).resizable().scaledToFit().clipShape(.rect(cornerRadius: 3))
            } else {
                ItemIcon(kind: entry.isFolder ? .folder : .file, name: entry.name, size: Self.size)
            }
        }
        .frame(width: Self.size, height: Self.size)
        .task {
            guard !entry.isFolder, entry.note == nil, let identity = try? FileStatus(path: entry.path).identity else {
                return
            }
            let size = CGSize(width: Self.size, height: Self.size)
            let file = FilePreview(path: entry.path, identity: identity)
            if case .image(let image) = await Thumbnails.shared.thumbnail(of: file, size: size, scale: scale) {
                picture = image
            }
        }
    }
}

/// How much this is next to the largest one.
struct ShareBar: View {
    let share: Double
    let color: Color

    var body: some View {
        GeometryReader { geometry in
            Capsule().fill(color).frame(width: share > 0 ? max(3, geometry.size.width * share) : 0)
        }
        .frame(height: 4)
        .background(.quaternary, in: .capsule)
        .accessibilityHidden(true)
    }
}
