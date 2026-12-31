import DustpanExecution
import DustpanModel
import DustpanScan
import SwiftUI
import UniformTypeIdentifiers

struct HistoryView: View {
    @Bindable var model: HistoryModel
    @AppStorage(HistoryRetention.key) private var keepingDays = HistoryRetention.standard
    @State private var export: HistoryFile?
    @FocusState private var isSearching: Bool

    var body: some View {
        VStack(spacing: 0) {
            SectionHeader(section: .history) { controls }
            Group {
                if model.operations.isEmpty {
                    ContentUnavailableView("Your actions will appear here", systemImage: AppSection.history.symbol)
                } else if model.days.isEmpty {
                    ContentUnavailableView.search(text: model.search)
                } else {
                    list
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .fileExporter(
            isPresented: Binding(get: { export != nil }, set: { if !$0 { export = nil } }),
            document: export,
            contentType: export?.type ?? .json,
            defaultFilename: "Dustpan"
        ) { _ in }
    }

    @ViewBuilder private var controls: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.quiet).accessibilityHidden(true)
            TextField("Name or path", text: $model.search)
                .textFieldStyle(.plain)
                .focused($isSearching)
                .onExitCommand { model.search = "" }
        }
        .padding(.horizontal, 8)
        .frame(width: 200, height: 26)
        .background(.quinary, in: .rect(cornerRadius: 7))
        .onChange(of: model.findRequests) { isSearching = true }
        Picker("Type", selection: $model.kind) {
            Label("All Types", systemImage: "line.3.horizontal.decrease").tag(ItemKind?.none)
            Divider()
            ForEach(ItemKind.allCases, id: \.self) { kind in
                Label {
                    Text(kind.title)
                } icon: {
                    Image(systemName: kind.symbol)
                }.tag(ItemKind?.some(kind))
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .fixedSize()
        .pointerStyle(.link)
        Menu {
            Button("JSON", systemImage: "curlybraces") {
                export = HistoryFile(type: .json, data: try? model.operations.json())
            }
            Button("CSV", systemImage: "tablecells") {
                export = HistoryFile(type: .commaSeparatedText, data: try? model.operations.csv())
            }
        } label: {
            Label("Export…", systemImage: "square.and.arrow.up").labelStyle(.titleAndIcon)
        }
        .fixedSize()
        .pointerStyle(.link)
        .disabled(model.operations.isEmpty)
    }

    private var list: some View {
        List(selection: $model.focused) {
            Group {
                let totals = model.totals
                Label {
                    if totals.freed > 0 {
                        Text("\(size(totals.freed)) freed. Another \(size(totals.inTrash)) is in the Trash.")
                    } else {
                        Text("\(size(totals.inTrash)) in the Trash. Space is freed when you empty it.")
                    }
                } icon: {
                    Image(systemName: "trash").foregroundStyle(.symbol)
                }
                .foregroundStyle(.quiet)
                if model.recreatedFolders {
                    Label(
                        "The original folder was missing, so Dustpan created it again.",
                        systemImage: "folder.badge.plus"
                    )
                    .foregroundStyle(.quiet)
                }
                if model.detachedWorktrees {
                    Label(
                        "The branch has moved or is open elsewhere, so the worktree is back at its commit without a branch.",
                        systemImage: "arrow.triangle.branch"
                    )
                    .foregroundStyle(.quiet)
                }
            }
            .tableRow()
            .listRowSeparator(.hidden)
            ForEach(model.days) { day in
                GroupTitle(title: title(of: day.id))
                // The numbers of operations and files may be the same, so the rows need IDs of another type.
                ForEach(day.operations, id: \.rowID) { OperationRow(operation: $0, model: model).tableRow() }
            }
        }
        .plainList()
        .previewKeys(model)
    }

    private var footer: some View {
        Label {
            Text(
                keepingDays == 0
                    ? "History is kept forever. You can put files back until you empty the Trash."
                    : "History is kept for \(keepingDays) days. You can put files back until you empty the Trash."
            )
        } icon: {
            Image(systemName: "clock.arrow.circlepath")
        }
        .font(.callout)
        .foregroundStyle(.quiet)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .overlay(alignment: .top) { Divider() }
    }

    private func title(of day: Date) -> LocalizedStringResource {
        let date = day.formatted(.dateTime.day().month(.wide))
        if Calendar.current.isDateInToday(day) { return "Today, \(date)" }
        if Calendar.current.isDateInYesterday(day) { return "Yesterday, \(date)" }
        return "\(date)"
    }
}

extension HistoryOperation {
    fileprivate var rowID: String { "operation \(id)" }
}

private struct OperationRow: View {
    let operation: HistoryOperation
    let model: HistoryModel

    private var isExpanded: Bool { model.expanded.contains(operation.id) }

    // Not a DisclosureGroup: its arrow is not centered in rows with two lines.
    var body: some View {
        HStack(spacing: 12) {
            Button {
                model.expanded.formSymmetricDifference([operation.id])
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.quiet)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: Self.arrowWidth)
                    Text(operation.startedAt.formatted(date: .omitted, time: .shortened))
                        .monospacedDigit().foregroundStyle(.quiet).frame(width: Self.timeWidth, alignment: .leading)
                    OperationIcon(operation: operation)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(operation.title).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                        if let subtitle = operation.subtitle {
                            Text(subtitle).font(.callout).foregroundStyle(.quiet).lineLimit(1)
                        }
                        if let problem = operation.problemText {
                            Label {
                                Text(problem)
                            } icon: {
                                Image(systemName: "exclamationmark.triangle")
                            }
                            .font(.callout).foregroundStyle(.blocked)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .accessibilityValue(isExpanded ? Text("Expanded") : Text("Collapsed"))
            // One file: no need to open the row to find the button.
            if operation.entries.count == 1, !isExpanded { previewButton(operation.entries[0]) }
            Text(size(operation.size)).monospacedDigit().frame(minWidth: Self.sizeWidth, alignment: .trailing)
            HStack {
                if case .canRestore = operation.status {
                    restoreButton(operation.entries, name: String(localized: operation.title))
                } else if let text = operation.statusText {
                    Label {
                        Text(text)
                    } icon: {
                        Image(systemName: operation.statusSymbol)
                    }
                    .foregroundStyle(.quiet).multilineTextAlignment(.trailing)
                }
            }
            .frame(width: 190, alignment: .trailing)
        }
        .padding(.vertical, 6)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        .selectionDisabled()
        if isExpanded {
            ForEach(operation.entries) { entry in
                HStack(spacing: 12) {
                    ItemIcon(kind: entry.kind, name: entry.name)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(entry.displayName).lineLimit(1).truncationMode(.middle)
                        let place =
                            entry.docker?.item.details(separator: " · ")
                            ?? ((operation.kind == .sort ? entry.resultPath : nil) ?? entry.originalPath).escaped
                        Text(place)
                            .font(.callout).foregroundStyle(.quiet).lineLimit(1).truncationMode(.middle)
                            .tip(place)
                        if operation.kind == .restore, let advice = entry.restoreAdvice {
                            Text(advice).font(.callout).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 12)
                    previewButton(entry)
                    Text(size(entry.size)).monospacedDigit().foregroundStyle(.quiet)
                        .frame(minWidth: Self.sizeWidth, alignment: .trailing)
                    // Not a Group: an empty one would lose the frame and break the column.
                    HStack {
                        if let text = entry.stateText {
                            Text(text).foregroundStyle(.quiet).multilineTextAlignment(.trailing)
                        }
                        if operation.kind == .trash || operation.kind == .sort, entry.state == .done,
                            operation.entries.count > 1
                        {
                            // The usual text is not readable on the color of a selected row.
                            if model.focused == entry.id {
                                restoreButton([entry], name: entry.displayName).buttonStyle(.borderedProminent)
                            } else {
                                restoreButton([entry], name: entry.displayName)
                            }
                        }
                        if entry.state == .done,
                            let references = entry.docker?.item.pullReferences.compactMap(\.shellQuoted),
                            !references.isEmpty
                        {
                            let commands = references.map { "docker pull " + $0 }.joined(separator: "\n")
                            Button("Copy docker pull", systemImage: "document.on.document") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(commands, forType: .string)
                            }
                            .buttonBorderShape(.roundedRectangle(radius: 7))
                            .pointerStyle(.link)
                            .tip(commands)
                        }
                    }
                    .frame(width: 190, alignment: .trailing)
                }
                .padding(.vertical, 4)
                .padding(.leading, Self.arrowWidth + Self.timeWidth + 24)
                .alignmentGuide(.listRowSeparatorLeading) { _ in Self.arrowWidth + Self.timeWidth + 60 }
                .contentShape(.rect)
                .selectionDisabled(entry.trashPath == nil)
                .contextMenu { if entry.trashPath != nil { PreviewButton(row: entry, list: model) } }
            }
        }
    }

    nonisolated private static let arrowWidth: CGFloat = 10
    nonisolated private static let timeWidth: CGFloat = 64
    private static let sizeWidth: CGFloat = 64

    @ViewBuilder private func previewButton(_ entry: HistoryEntry) -> some View {
        if entry.trashPath != nil {
            Button("Quick Look", systemImage: "eye") {
                model.expanded.insert(operation.id)
                model.preview(entry)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .pointerStyle(.link)
            .disabled(model.isWorking)
            .tip(String(localized: "Quick Look"))
            .accessibilityLabel(Text("Quick Look: \(entry.displayName)"))
        }
    }

    private func restoreButton(_ entries: [HistoryEntry], name: String) -> some View {
        Button("Put Back", systemImage: "arrow.uturn.backward") { Task { await model.restore(entries) } }
            .buttonBorderShape(.roundedRectangle(radius: 7))
            .pointerStyle(.link)
            .disabled(model.isWorking)
            .accessibilityLabel(Text("Put Back: \(name)"))
    }
}

/// Something else is at the original place, so the user decides (ERR-005).
struct ConflictSheet: View {
    let conflict: HistoryModel.Conflict
    let model: HistoryModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Label {
                    Text("Put back \(conflict.restored) of \(conflict.total)")
                } icon: {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.blocked)
                }
                .font(.headline)
                Text("Another item with the same name is already there. Dustpan didn't overwrite anything.")
                    .foregroundStyle(.quiet)
                    .fixedSize(horizontal: false, vertical: true)
            }
            GroupBox {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(conflict.entries) { entry in
                            HStack(spacing: 10) {
                                ItemIcon(kind: entry.kind, name: entry.name)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(entry.name.escaped).fontWeight(.medium)
                                    Text(entry.originalPath.escaped)
                                        .font(.callout).foregroundStyle(.quiet).lineLimit(1).truncationMode(.middle)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(4)
                }
                .frame(maxHeight: 180)
                .fixedSize(horizontal: false, vertical: conflict.entries.count < 4)
            }
            HStack {
                Spacer()
                Button("Leave It There", role: .cancel) { model.conflict = nil }.pointerStyle(.link)
                Button {
                    Task { await model.restore(conflict.entries + conflict.waiting, keepingBoth: true) }
                } label: {
                    if conflict.entries.count == 1 {
                        let path = FileName.available(conflict.entries[0].sourcePath)
                        Text("Put Back as \((path as NSString).lastPathComponent.escaped)")
                    } else {
                        Text("Put Back with New Names")
                    }
                }
                .buttonStyle(.borderedProminent)
                .pointerStyle(.link)
                .disabled(model.isWorking)
            }
            .buttonBorderShape(.roundedRectangle(radius: 7))
            .controlSize(.large)
        }
        .padding(22)
        .frame(width: 460)
    }
}

enum HistoryRetention {
    static let key = "historyDays"
    static let standard = 180
    /// 0 keeps everything.
    static let choices = [30, 90, 180, 365, 0]
}

private struct HistoryFile: FileDocument {
    static let readableContentTypes: [UTType] = [.json, .commaSeparatedText]
    let type: UTType
    let data: Data

    init?(type: UTType, data: Data?) {
        guard let data else { return nil }
        self.type = type
        self.data = data
    }

    init(configuration: ReadConfiguration) throws { throw CocoaError(.featureUnsupported) }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

private func size(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .file)) }
