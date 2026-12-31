import DustpanModel
import DustpanPreview
import DustpanSystem
import SwiftUI

/// A large look at the focused row. It follows the list, and the arrows here move the list (PRV-011).
struct PreviewWindow: View {
    static let id = "preview"

    let model: CleaningModel?
    let scan: () -> Void
    /// The user closed the window.
    let onClose: () -> Void
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        Group {
            if let model, let finding = model.previewed {
                Group {
                    if finding.kind == .file {
                        FileLook(finding: finding, isBusy: model.isBusy, scan: scan).id(finding.previewID)
                    } else if [.folder, .nodeModules, .cache].contains(finding.kind) {
                        FolderLook(finding: finding, home: model.workspace.home, isBusy: model.isBusy, scan: scan)
                            .id(finding.items)
                    } else {
                        // shortcut: no contents of worktrees and apps, until P4 of the epic.
                        FactsLook(facts: finding.facts) { FindingIcon(finding: finding, size: 96) }
                    }
                }
                .navigationTitle(Text(verbatim: finding.title))
                .navigationSubtitle(Text(verbatim: finding.typeAndSize))
                .toolbar {
                    ToolbarItemGroup(placement: .primaryAction) {
                        Button("Previous", systemImage: "chevron.up") { model.moveFocus(by: -1) }
                            .disabled(!model.canMoveFocus(by: -1))
                        Button("Next", systemImage: "chevron.down") { model.moveFocus(by: 1) }
                            .disabled(!model.canMoveFocus(by: 1))
                    }
                    ToolbarSpacer(.fixed, placement: .primaryAction)
                    ToolbarItem(placement: .primaryAction) {
                        Button("Show in Finder", systemImage: "folder") {
                            NSWorkspace.shared.activateFileViewerSelecting(
                                finding.items.map { URL(filePath: $0.path) }
                            )
                        }
                    }
                }
            } else {
                Color.clear
            }
        }
        .frame(minWidth: 480, maxWidth: .infinity, minHeight: 360, maxHeight: .infinity)
        .background { Backdrop() }
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .background {
            PreviewKeys { key in
                switch key {
                case .close: onClose()
                case .up: model?.moveFocus(by: -1)
                case .down: model?.moveFocus(by: 1)
                }
            }
        }
        // Here and not in the main window, which may be closed by now.
        .onChange(of: model?.previewed == nil, initial: true) { _, isDone in
            if isDone { dismissWindow(id: Self.id) }
        }
        .onDisappear(perform: onClose)
    }
}

private struct FileLook: View {
    let facts: [Finding.Fact]
    let isBusy: Bool
    let scan: () -> Void
    @State private var state: PreviewState
    @State private var isAsking = false
    /// How many times the user agreed.
    @State private var reveals = 0
    @Environment(\.displayScale) private var scale

    init(finding: Finding, isBusy: Bool, scan: @escaping () -> Void) {
        facts = finding.facts
        self.isBusy = isBusy
        self.scan = scan
        _state = State(initialValue: PreviewState(finding))
    }

    var body: some View {
        content
            .task(id: reveals) {
                await state.load(scale: scale, isRevealed: reveals > 0)
                await state.watch(scale: scale)
            }
            .confirmationDialog(
                Text("Show the contents of “\(state.item.name.escaped)”?"),
                isPresented: $isAsking
            ) {
                Button("Show Contents") { reveals += 1 }
            } message: {
                Text("Anyone who can see your screen will see them")
            }
    }

    @ViewBuilder private var content: some View {
        switch state.content {
        case .quickLook:
            VStack(spacing: 0) {
                if state.isBroken { note("The file can't be shown. It may be damaged", "exclamationmark.triangle") }
                QuickLookView(path: state.item.path)
                    .accessibilityLabel(Text(verbatim: state.item.name))
            }
        case .text(let text, let isCut, let isWeb):
            VStack(spacing: 0) {
                if isWeb { note("Shown as text, so that the file can't reach the network", "network.slash") }
                if isCut { note("The first 1 MB is shown", "scissors") }
                PlainText(text: text)
            }
        case .address(let address):
            FactsLook(facts: [Finding.Fact(title: "Address", value: address.escaped)] + facts) { icon }
        case .archive, .folder, .secret, .unavailable: FactsLook(facts: facts) { icon }
        case nil: Color.clear
        }
    }

    private var icon: some View {
        PreviewExplanation(state: state, isBusy: isBusy, scan: scan) { isAsking = true }
    }

    private func note(_ text: LocalizedStringKey, _ symbol: String) -> some View {
        Label(text, systemImage: symbol)
            .font(.callout)
            .foregroundStyle(.quiet)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
    }
}

/// What is known without the content: in the middle, like every empty state of the app.
private struct FactsLook<Icon: View>: View {
    let facts: [Finding.Fact]
    @ViewBuilder let icon: Icon

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 24) {
                    icon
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
                        .textSelection(.enabled)
                        .frame(maxWidth: 480)
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
        }
    }
}

/// What takes the space in a folder (PRV-030).
private struct FolderLook: View {
    let finding: Finding
    let home: String
    let isBusy: Bool
    let scan: () -> Void
    @State private var content: PreviewContent?

    var body: some View {
        Group {
            switch content {
            case .folder(let folder) where folder.entries.isEmpty:
                ContentUnavailableView("The folder is empty", systemImage: "folder")
            case .folder(let folder): list(of: folder)
            case .unavailable(let obstacle):
                ContentUnavailableView {
                    Label {
                        Text(obstacle.folderText)
                    } icon: {
                        Image(systemName: obstacle.symbol)
                    }
                } actions: {
                    if obstacle == .changed || obstacle == .missing {
                        Button("Scan Again", systemImage: "arrow.clockwise", action: scan)
                            .pointerStyle(.link)
                            .keyboardShortcut(.defaultAction)
                            .disabled(isBusy)
                    } else if obstacle == .noAccess {
                        GrantAccessButton().keyboardShortcut(.defaultAction)
                    }
                }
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
                    HStack(spacing: 12) {
                        EntryIcon(entry: entry)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(
                                verbatim: finding.items.count > 1
                                    ? entry.path.shortened(home: home) : entry.name.escaped
                            )
                            .lineLimit(1).truncationMode(.middle)
                            if let note = entry.note {
                                Text(note.text).font(.callout).foregroundStyle(.quiet)
                            } else if let count = entry.fileCount {
                                Text("\(count) files").font(.callout).foregroundStyle(.quiet)
                            }
                        }
                        Spacer(minLength: 12)
                        ShareBar(share: largest > 0 ? Double(entry.size) / Double(largest) : 0, color: .accentColor)
                            .frame(width: 90)
                        Text(entry.size == 0 && entry.note != nil ? "—" : entry.size.sizeText).monospacedDigit().frame(
                            width: 80,
                            alignment: .trailing
                        )
                    }
                    .tableRow()
                    .accessibilityElement(children: .combine)
                }
            }
            .plainList()
            Text(summary(of: folder))
                .font(.callout).foregroundStyle(.quiet).monospacedDigit()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .overlay(alignment: .top) { Divider() }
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

extension PreviewContent.Obstacle {
    fileprivate var folderText: LocalizedStringResource {
        switch self {
        case .changed: "Another folder is here since the scan"
        case .missing: "The folder is no longer there"
        case .noAccess: "No access to the folder"
        case .cloudOnly: "The folder is stored in iCloud"
        case .noPreview, .tooLarge, .damaged: "The folder can't be shown"
        }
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

/// `Text` is too slow for a megabyte.
private struct PlainText: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.isEditable = false
        view.isRichText = false
        view.drawsBackground = false
        view.textContainerInset = NSSize(width: 12, height: 12)
        view.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        view.textColor = .labelColor
        view.string = text
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {}
}

/// The keys of the preview window. The file inside may be a web page or a player with keys of its own,
/// so they are taken before it gets them (decision 0013).
enum PreviewKey {
    case close, up, down

    init?(code: UInt16, modifiers: NSEvent.ModifierFlags) {
        guard modifiers.isDisjoint(with: [.command, .option, .control, .shift]) else { return nil }
        switch code {
        case 49, 53: self = .close
        case 126: self = .up
        case 125: self = .down
        default: return nil
        }
    }
}

private struct PreviewKeys: NSViewRepresentable {
    let action: (PreviewKey) -> Void

    func makeNSView(context: Context) -> KeyView { KeyView() }
    func updateNSView(_ view: KeyView, context: Context) { view.action = action }
    static func dismantleNSView(_ view: KeyView, coordinator: ()) { view.stop() }

    final class KeyView: NSView {
        var action: (PreviewKey) -> Void = { _ in }
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window, event.window === window, window.attachedSheet == nil,
                    let key = PreviewKey(code: event.keyCode, modifiers: event.modifierFlags)
                else { return event }
                // The system asks for the password of a PDF right in the view.
                if event.keyCode != 53, (window.firstResponder as? NSText)?.isEditable == true { return event }
                // Space is still held after it opened the window.
                if !(key == .close && event.isARepeat) { action(key) }
                return nil
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

/// The keys of every list of findings.
private struct FindingKeys: ViewModifier {
    let model: CleaningModel

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content
                .onKeyPress(.space, phases: .down) { _ in
                    guard let finding = model.focusedFinding else { return .ignored }
                    model.preview(finding)
                    return .handled
                }
                .onKeyPress(.return, phases: .down) { _ in
                    guard let finding = model.focusedFinding else { return .ignored }
                    model.toggle(finding)
                    return .handled
                }
                // The arrows of the preview window move the focus without the list.
                .onChange(of: model.focused) {
                    if model.isPreviewing, let focused = model.focused { proxy.scrollTo(focused) }
                }
        }
    }
}

extension View {
    func findingKeys(_ model: CleaningModel) -> some View { modifier(FindingKeys(model: model)) }
}
