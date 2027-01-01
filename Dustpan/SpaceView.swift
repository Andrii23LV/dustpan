import DustpanModel
import SwiftUI

/// Where the space goes: folders, the largest first. Opens from the bar of the disk in the overview (SPC-*).
struct SpaceView: View {
    @Bindable var model: SpaceModel
    let home: String
    @FocusState private var isListFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            if model.isCounting { SpaceProgress(model: model, home: home).padding(.horizontal, 20).padding(.top, 12) }
            if model.map == nil { if model.isCounting { Spacer() } else { start } } else { list }
        }
    }

    /// Looks like the header of a section, with the way back.
    private var header: some View {
        HStack(spacing: 10) {
            Button("Back", systemImage: "chevron.left") { model.goBack() }
                .labelStyle(.iconOnly)
                .tip(String(localized: "Back"))
                .pointerStyle(.link)
            VStack(alignment: .leading, spacing: 2) {
                Text("Where the space goes").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                if let path = model.path(of: model.current) {
                    Text(path.shortened(home: home)).lineLimit(1).truncationMode(.middle).tip(path.escaped)
                        .font(.callout).foregroundStyle(.quiet)
                } else {
                    Text("Project folders and ~/Library").font(.callout).foregroundStyle(.quiet)
                }
            }
            Spacer(minLength: 12)
            if model.isCounting {
                Button("Stop", systemImage: "stop.fill") { model.stop() }.pointerStyle(.link)
            } else if let date = model.countedAt {
                Text("Counted \(date.relativeText)").font(.callout).foregroundStyle(.quiet)
                Button("Count Again", systemImage: "arrow.clockwise") { model.start() }
                    .pointerStyle(.link)
                    .disabled(!model.canStart)
            }
        }
        .buttonBorderShape(.roundedRectangle(radius: 7))
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }

    private var start: some View {
        VStack(spacing: 12) {
            Image(systemName: "chart.bar.xaxis").font(.system(size: 44)).foregroundStyle(.symbol)
                .accessibilityHidden(true)
            Text(
                "Dustpan adds up what the folders with your projects and ~/Library take. It only reads, saves nothing, and doesn't look into private places."
            )
            .foregroundStyle(.quiet).multilineTextAlignment(.center).frame(maxWidth: 420)
            Button {
                model.start()
            } label: {
                Label("Count", systemImage: "sum").padding(.horizontal, 12)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.extraLarge)
            .buttonBorderShape(.roundedRectangle(radius: 9))
            .pointerStyle(.link)
            .disabled(!model.canStart)
            .padding(.top, 8)
            if !model.canStart {
                Text("You can start when the scan or the cleanup is over").font(.callout).foregroundStyle(.quiet)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(20)
    }

    private var list: some View {
        VStack(spacing: 0) {
            List(model.rows, selection: $model.selected) { row in
                SpaceRow(row: row, largest: model.rows.first?.size ?? 0, home: home, canOpen: model.canOpen(row)) {
                    model.open(row.id)
                }
                .tableRow()
            }
            .plainList()
            .contextMenu(forSelectionType: Int.self) { ids in
                if let id = ids.first, let row = model.rows.first(where: { $0.id == id }) {
                    Button("Open", systemImage: "arrow.right") { model.open(id) }.disabled(!model.canOpen(row))
                    SpaceActions(path: model.path(of: id))
                }
            } primaryAction: { ids in
                model.open(ids.first)
            }
            .onKeyPress(.rightArrow) { move { model.open(model.selected) } }
            .onKeyPress(.leftArrow) { move { model.goBack() } }
            .onKeyPress(.escape) { move { model.goBack() } }
            .focused($isListFocused)
            .onAppear { isListFocused = true }
            Divider()
            HStack(spacing: 10) {
                Text(
                    "This isn't what can be freed. Copies of a file can share space, so a sum may be larger than what is really taken."
                )
                .font(.callout).foregroundStyle(.quiet).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                SpaceActions(path: model.path(of: model.selected)).disabled(model.selected == nil)
            }
            .buttonBorderShape(.roundedRectangle(radius: 7))
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
    }

    private func move(_ action: () -> Void) -> KeyPress.Result {
        action()
        return .handled
    }
}

private struct SpaceActions: View {
    let path: String?

    var body: some View {
        Button("Show in Finder", systemImage: "folder") {
            guard let path else { return }
            NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path)])
        }
        .pointerStyle(.link)
        Button("Copy Path", systemImage: "document.on.document") {
            guard let path else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(path, forType: .string)
        }
        .pointerStyle(.link)
    }
}

/// Its own view, so that a new path does not draw the whole list again.
private struct SpaceProgress: View {
    let model: SpaceModel
    let home: String
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ProgressView(value: min(1, model.progress))
                .animation(reducesMotion ? nil : .smooth(duration: 0.4), value: model.progress)
                .accessibilityLabel("Counting…")
            Text(model.checking?.shortened(home: home) ?? "")
                .lineLimit(1).truncationMode(.middle).font(.callout).foregroundStyle(.quiet)
        }
        .padding(.bottom, 8)
    }
}

private struct SpaceRow: View {
    let row: SpaceModel.Row
    let largest: Int64
    let home: String
    let canOpen: Bool
    let open: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            SymbolIcon(name: symbol)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).lineLimit(1).truncationMode(.middle)
                if let note { Text(note).font(.callout).foregroundStyle(.quiet).lineLimit(1) }
            }
            Spacer(minLength: 12)
            ShareBar(share: largest == 0 ? 0 : Double(row.size) / Double(largest), color: .accentColor)
                .frame(width: 180)
                .opacity(isKnown ? 1 : 0)
                .accessibilityHidden(true)
            Text(isKnown ? row.size.sizeText : "—").monospacedDigit().frame(width: 84, alignment: .trailing)
            Button("Open", systemImage: "chevron.right", action: open)
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(.quiet)
                .frame(width: 24, height: 24)
                .contentShape(.rect)
                .pointerStyle(.link)
                .opacity(canOpen ? 1 : 0)
                .disabled(!canOpen)
                .accessibilityHidden(!canOpen)
        }
        .frame(minHeight: 36)
        .accessibilityElement(children: .combine)
    }

    private var name: String {
        guard case .folder(let folder) = row else { return String(localized: "Files in this folder") }
        return folder.parent == nil ? folder.name.shortened(home: home) : folder.name.escaped
    }

    private var isKnown: Bool {
        guard case .folder(let folder) = row else { return true }
        return folder.state == .counted || folder.size > 0
    }

    private var symbol: String {
        guard case .folder(let folder) = row else { return "doc.on.doc" }
        return switch folder.state {
        case .counted: "folder"
        case .protected: "lock"
        case .unreadable: "folder.badge.questionmark"
        case .cloudOnly: "icloud"
        case .otherVolume: "externaldrive"
        }
    }

    private var note: LocalizedStringResource? {
        guard case .folder(let folder) = row else { return nil }
        return switch folder.state {
        case .counted: folder.isIncomplete ? "Not everything inside was counted" : nil
        case .protected: "Protected, not checked"
        case .unreadable: "Couldn't be read"
        case .cloudOnly: "Only in iCloud"
        case .otherVolume: "On another disk"
        }
    }
}
