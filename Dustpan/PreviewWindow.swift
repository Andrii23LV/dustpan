import DustpanModel
import DustpanPreview
import DustpanSystem
import SwiftUI

/// A large look at the focused row. It follows the list, and the arrows here move the list (PRV-011).
struct PreviewWindow: View {
    static let id = "preview"

    let list: (any PreviewList)?
    let home: String
    let scan: () -> Void
    /// The user closed the window.
    let onClose: () -> Void
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        VStack(spacing: 0) {
            // The title bar is transparent. With a line at the top nothing scrolls under it.
            Divider()
            look
        }
        .frame(minWidth: 480, maxWidth: .infinity, minHeight: 360, maxHeight: .infinity)
        .background { Backdrop() }
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .background {
            PreviewKeys { key in
                switch key {
                case .close: onClose()
                case .up: list?.moveFocus(by: -1)
                case .down: list?.moveFocus(by: 1)
                }
            }
        }
        // Here and not in the main window, which may be closed by now.
        .onChange(of: list?.hasPreview, initial: true) { _, hasPreview in
            if hasPreview != true { dismissWindow(id: Self.id) }
        }
        .onDisappear(perform: onClose)
    }

    private var look: some View {
        Group {
            if let finding = (list as? CleaningModel)?.previewed ?? (list as? HistoryModel)?.previewed?.finding {
                let isBusy = (list as? CleaningModel)?.isBusy ?? false
                let history = list as? HistoryModel
                let scan = history == nil ? scan : nil
                let names = history?.previewed.flatMap { history?.names(of: $0) } ?? []
                Group {
                    switch finding.kind {
                    case .file: FileLook(finding: finding, names: names, isBusy: isBusy, scan: scan)
                    case .worktree: WorktreeLook(finding: finding, isBusy: isBusy, scan: scan)
                    case .app: AppLook(finding: finding, isBusy: isBusy, scan: scan)
                    default: FolderLook(finding: finding, home: home, isBusy: isBusy, scan: scan)
                    }
                }
                .id(finding.lookID(isInTrash: history != nil))
                .navigationTitle(Text(verbatim: finding.title))
                .navigationSubtitle(Text(verbatim: finding.typeAndSize))
                .toolbar {
                    ToolbarItemGroup(placement: .primaryAction) { arrows }
                    ToolbarSpacer(.fixed, placement: .primaryAction)
                    ToolbarItem(placement: .primaryAction) {
                        Button("Show in Finder", systemImage: "folder") {
                            NSWorkspace.shared.activateFileViewerSelecting(
                                finding.items.map { URL(filePath: $0.path) }
                            )
                        }
                    }
                }
            } else if let docker = list as? DockerModel, let row = docker.previewed {
                DockerLook(row: row).id(row)
                    .navigationTitle(Text(verbatim: row.title))
                    .navigationSubtitle(Text(verbatim: "Docker · " + row.size.sizeText))
                    .toolbar { ToolbarItemGroup(placement: .primaryAction) { arrows } }
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var arrows: some View {
        Button("Previous", systemImage: "chevron.up") { list?.moveFocus(by: -1) }
            .disabled(list?.canMoveFocus(by: -1) != true)
        Button("Next", systemImage: "chevron.down") { list?.moveFocus(by: 1) }
            .disabled(list?.canMoveFocus(by: 1) != true)
    }
}

private struct FileLook: View {
    let facts: [Finding.Fact]
    let isBusy: Bool
    let scan: (() -> Void)?
    @State private var state: PreviewState
    @State private var isAsking = false
    /// How many times the user agreed.
    @State private var reveals = 0
    @Environment(\.displayScale) private var scale

    init(finding: Finding, names: [String], isBusy: Bool, scan: (() -> Void)?) {
        facts = finding.facts
        self.isBusy = isBusy
        self.scan = scan
        _state = State(initialValue: PreviewState(finding, names: names, isLarge: true))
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
                QuickLookView(path: state.item.path, identity: state.item.identity)
                    .accessibilityLabel(Text(verbatim: state.item.name.escaped))
            }
        case .text(let text, let isCut, let isWeb):
            VStack(spacing: 0) {
                if isWeb { note("Shown as text, so that the file can't reach the network", "network.slash") }
                if isCut { note("The first 1 MB is shown", "scissors") }
                PlainText(text: text)
            }
        case .address(let address):
            FactsLook(facts: [Finding.Fact(title: "Address", value: address.escaped)] + facts) { icon }
        case .entries(let archive): ArchiveLook(archive: archive)
        case .secret, .unavailable: FactsLook(facts: facts) { icon }
        case .archive: LateProgress()
        case .folder, .worktree, .app, nil: Color.clear
        }
    }

    private var icon: some View {
        PreviewExplanation(state: state, isBusy: isBusy, scan: scan) { isAsking = true }
    }

    private func note(_ text: LocalizedStringKey, _ symbol: String) -> some View {
        Label {
            Text(text)
        } icon: {
            if symbol == "exclamationmark.triangle" {
                StatusIcon(status: .warning)
            } else {
                Image(systemName: symbol)
            }
        }
        .font(.callout)
        .foregroundStyle(.quiet)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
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
