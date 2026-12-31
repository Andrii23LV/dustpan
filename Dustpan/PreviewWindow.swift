import DustpanModel
import DustpanPreview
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
                    } else {
                        // shortcut: no contents of folders, worktrees and apps, until P4 of the epic.
                        FactsLook(facts: finding.facts) { FindingIcon(finding: finding).scaleEffect(2).padding(12) }
                    }
                }
                .navigationTitle(Text(verbatim: finding.title))
                .navigationSubtitle(Text(verbatim: subtitle(of: finding)))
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

    private func subtitle(of finding: Finding) -> String {
        [finding.kind == .file ? finding.items[0].typeName : "", finding.size > 0 ? finding.size.sizeText : ""]
            .filter { !$0.isEmpty }.joined(separator: " · ")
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
        case .archive, .secret, .unavailable: FactsLook(facts: facts) { icon }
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

/// What is known without the content.
private struct FactsLook<Icon: View>: View {
    let facts: [Finding.Fact]
    @ViewBuilder let icon: Icon

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                icon.padding(.top, 24)
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(facts) { fact in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(fact.title).font(.callout).foregroundStyle(.quiet)
                            Text(verbatim: fact.value).fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .textSelection(.enabled)
                .frame(maxWidth: 380, alignment: .leading)
            }
            .frame(maxWidth: .infinity)
            .padding(24)
        }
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
