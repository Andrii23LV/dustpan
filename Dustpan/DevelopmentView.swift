import DustpanExecution
import DustpanModel
import SwiftUI

struct DevelopmentView: View {
    @Bindable var model: CleaningModel
    let history: HistoryModel
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    var body: some View {
        VStack(spacing: 0) {
            SectionHeader(section: .development, note: model.stopNote) {
                Picker("Show", selection: $model.group) {
                    Text("All").tag(CleaningModel.Group?.none)
                    ForEach([CleaningModel.Group.worktrees, .nodeModules, .caches], id: \.self) {
                        Text($0.title).tag(Optional($0))
                    }
                }
                .neutralSegments()
                .labelsHidden()
                .fixedSize()
                .pointerStyle(.link)
                SearchField(model: model)
                OrderMenu(order: $model.order)
                SectionScanControls(model) { model.scan() }
            }
            if model.findings.isEmpty, model.summary == nil {
                NothingFound(model: model, section: .development) { model.scan() }
            } else {
                HStack(spacing: 0) {
                    list
                    if model.showsDetails {
                        Divider()
                        FindingDetails(model: model) { model.scan() }.frame(width: DetailsHeader.width)
                    }
                }
            }
            CleaningBar(model: model, history: history)
        }
        .sheet(isPresented: $model.isConfirming) { ConfirmationSheet(model: model, history: history) }
    }

    private var list: some View {
        List(selection: $model.focused) {
            ForEach(CleaningModel.Group.allCases, id: \.self) { group in
                let rows = model.rows(of: group)
                if !rows.isEmpty {
                    GroupTitle(title: group.title)
                    ForEach(rows) { finding in
                        FindingRow(finding: finding, model: model)
                            .tableRow(isSelected: model.focused == finding.id)
                            .listRowSeparator(.hidden)
                            .contextMenu { FindingActions(finding: finding, model: model) }
                    }
                }
            }
        }
        .plainList()
        .searchResult(model.search, isEmpty: model.shownRows.isEmpty)
        .animation(reducesMotion ? nil : .standard, value: model.findings.map(\.id))
        .animation(reducesMotion ? nil : .standard, value: model.order)
        .previewKeys(model)
    }
}

private struct FindingRow: View {
    let finding: Finding
    let model: CleaningModel

    var body: some View {
        let failure = model.failures[finding.id]
        HStack(spacing: 10) {
            Group {
                if model.progress?.current == finding.id {
                    ProgressView().controlSize(.small)
                } else {
                    Toggle(
                        isOn: Binding(
                            get: { finding.canBeRemoved && model.selected.contains(finding.id) },
                            set: { _ in model.toggle(finding) }
                        )
                    ) { Text("Select \(finding.title)") }
                    .toggleStyle(.check)
                    .labelsHidden()
                    .disabled(!finding.canBeRemoved || model.isCleaning)
                    .pointerStyle(.link)
                }
            }
            .frame(width: 18)
            FindingIcon(finding: finding)
            VStack(alignment: .leading, spacing: 2) {
                Text(finding.title).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                Group {
                    if let failure {
                        Label(
                            warning: Text("Not moved. \(String(localized: failure.problem?.text ?? "Result unknown"))")
                        )
                    } else if !finding.canBeRemoved {
                        Label(warning: Text(finding.statusText))
                    } else {
                        Text(finding.statusText).foregroundStyle(.quiet)
                    }
                }
                .font(.callout)
                .lineLimit(1)
            }
            Spacer(minLength: 12)
            Text(finding.size > 0 ? finding.size.sizeText : "—").monospacedDigit()
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: Text("Select or Deselect")) { model.toggle(finding) }
    }
}

struct FindingIcon: View {
    let finding: Finding
    var size: CGFloat = 24

    var body: some View {
        switch finding.kind {
        case .app: AppIcon(path: finding.items[0].path).frame(width: size, height: size)
        case .file, .folder: ItemIcon(kind: finding.kind, name: finding.items[0].name, size: size)
        default: SymbolIcon(name: finding.reason == .cache(.derivedData) ? "hammer" : finding.kind.symbol, size: size)
        }
    }
}

/// The same actions in the context menu, in the details and in the menu bar (FR-008).
struct FindingActions: View {
    let finding: Finding?
    let model: CleaningModel

    var body: some View {
        PreviewButton(row: finding, list: model).keyboardShortcut("y")
        Button("Show in Finder", systemImage: "folder") {
            guard let finding else { return }
            NSWorkspace.shared.activateFileViewerSelecting(finding.items.map { URL(filePath: $0.path) })
        }
        Button("Copy Path", systemImage: "document.on.document") {
            guard let finding else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(finding.items.map(\.path).joined(separator: "\n"), forType: .string)
        }
        Button("Add to Exclusions", systemImage: "hand.raised") {
            if let finding { model.exclude(finding) }
        }
        .disabled(model.isCleaning)
    }
}

/// The same beginning of the details for everything: how it looks, what it is, what can be done.
struct DetailsHeader: View {
    static let width: CGFloat = 280

    let finding: Finding
    let model: CleaningModel
    let scan: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if finding.kind == .file {
                PreviewHeader(finding: finding, isBusy: model.isBusy, scan: scan).id(finding.previewID)
            } else {
                FindingIcon(finding: finding, size: 72).frame(maxWidth: .infinity).padding(.vertical, 12)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(finding.title).font(.title3.weight(.semibold))
                Text(verbatim: finding.typeAndSize).font(.callout).foregroundStyle(.quiet).monospacedDigit()
            }
            HStack(spacing: 8) {
                PreviewButton(row: finding, list: model, isWide: true)
                Button("Show in Finder", systemImage: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting(finding.items.map { URL(filePath: $0.path) })
                }
                .labelStyle(.iconOnly)
                .tip(String(localized: "Show in Finder"))
                .pointerStyle(.link)
            }
            .controlSize(.large)
            .buttonBorderShape(.roundedRectangle(radius: 7))
        }
    }
}

struct FindingDetails: View {
    let model: CleaningModel
    let scan: () -> Void

    var body: some View {
        ScrollView {
            if let finding = model.focusedFinding {
                VStack(alignment: .leading, spacing: 12) {
                    DetailsHeader(finding: finding, model: model, scan: scan)
                    Divider()
                    if let duplicate = finding.duplicate {
                        CopyList(finding: finding, duplicate: duplicate, model: model)
                    }
                    ForEach(facts(of: finding)) { fact in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(fact.title).font(.callout).foregroundStyle(.quiet)
                            Text(fact.value)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            } else {
                Text("Select a row to see the details")
                    .foregroundStyle(.quiet)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(24)
            }
        }
    }

    private func facts(of finding: Finding) -> [Finding.Fact] {
        let paths = finding.items.map { $0.path.shortened(home: model.workspace.home) }.joined(separator: "\n")
        // The copies have a list of their own.
        let place = finding.duplicate == nil ? [Finding.Fact(title: "Where", value: paths)] : []
        guard let failure = model.failures[finding.id] else {
            // The column may be too narrow for the whole reason.
            let why = Finding.Fact(title: "Why", value: String(localized: finding.reason.text))
            let isListed = [.file, .folder].contains(finding.kind) && finding.duplicate == nil
            return place + (isListed ? [why] : []) + finding.facts
        }
        guard let problem = failure.problem else {
            return place + [
                Finding.Fact(
                    title: "What happened",
                    value: String(localized: "Dustpan can't tell whether it was moved")
                ),
                Finding.Fact(title: "What to do", value: String(localized: "Scan again to see the current state")),
            ]
        }
        return place + [
            Finding.Fact(title: "What happened", value: String(localized: problem.text)),
            Finding.Fact(title: "State of the files", value: String(localized: "In place, nothing deleted")),
            Finding.Fact(title: "What to do", value: String(localized: problem.advice)),
        ]
    }
}

/// How much is selected, how the work goes, and what came out of it.
struct CleaningBar: View {
    let model: CleaningModel
    let history: HistoryModel
    /// The summary whose bar has been swept.
    @State private var swept: UUID?

    var body: some View {
        HStack(spacing: 12) {
            if let progress = model.progress {
                CleaningProgress(
                    progress: progress,
                    title: model.findings.first { $0.id == progress.current }?.title
                )
                Button("Stop", systemImage: "stop.fill") { model.stop() }.pointerStyle(.link)
            } else if let summary = model.summary {
                VStack(alignment: .leading, spacing: 8) {
                    SummaryText(summary: summary, failures: model.failures.count)
                    if !summary.moved.isEmpty {
                        SweepBar(
                            before: summary.before,
                            removed: summary.size,
                            color: model.section.tab.color,
                            isSwept: swept == summary.id
                        ) { swept = summary.id }
                    }
                }
                Spacer(minLength: 0).layoutPriority(-2)
                // The result needs the space.
                SelectionButtons(list: model).labelStyle(.iconOnly)
                if !summary.moved.isEmpty, model.failures.isEmpty {
                    OpenTrashButton().layoutPriority(-1)
                }
                if !summary.moved.isEmpty, let last = history.undoable(summary.operation) {
                    Button(
                        model.failures.isEmpty ? "Put All Back" : "Put Back \(summary.moved.count)",
                        systemImage: "arrow.uturn.backward"
                    ) { Task { await history.restore(last.entries) } }
                    .pointerStyle(.link)
                    .disabled(history.isWorking)
                }
                if model.needsNewScan {
                    Button("Scan Again", systemImage: "arrow.clockwise") { model.scan() }
                        .mainButton()
                        .pointerStyle(.link)
                        .disabled(model.isBusy || history.isWorking)
                } else if !model.failures.isEmpty {
                    Button("Try Again", systemImage: "arrow.clockwise") { model.retry(with: history) }
                        .mainButton()
                        .pointerStyle(.link)
                        .disabled(model.retried.isEmpty || model.isBusy || history.isWorking || history.isUnavailable)
                }
                // Something else is selected by now, maybe in another tab. It has its own confirmation.
                if model.chosen.contains(where: { model.failures[$0.id] == nil }) { action }
            } else {
                let chosen = model.chosen
                if chosen.isEmpty {
                    Text("Nothing selected").foregroundStyle(.quiet)
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(selection(chosen)).monospacedDigit()
                        HiddenCount(count: model.hiddenCount)
                    }
                }
                SelectionButtons(list: model)
                Spacer(minLength: 0)
                action
            }
        }
        .buttonBorderShape(.roundedRectangle(radius: 7))
        .controlSize(.large)
        .padding(.horizontal, 20)
        .frame(height: 52)
        .overlay(alignment: .top) { Divider() }
    }

    private func selection(_ chosen: [Finding]) -> LocalizedStringResource {
        // Leftovers are not in the list: they belong to the app next to them.
        let own = chosen.filter { $0.owner == nil }.count
        let size = chosen.totalSize.aboutText
        let all = model.rows.filter(\.canBeRemoved).count
        guard model.section == .apps else { return "\(own) of \(all) selected, \(size)" }
        return own < chosen.count
            ? "\(own) of \(all) selected, \(size) with leftovers"
            : "\(own) of \(all) selected, \(size) without leftovers"
    }

    private var action: some View {
        Button {
            model.isConfirming = true
        } label: {
            Label {
                // Nothing opens after the words that only say what to do first.
                Text(verbatim: String(localized: model.chosen.actionTitle) + (model.chosen.isEmpty ? "" : "…"))
            } icon: {
                Image(systemName: "trash")
            }
        }
        .mainButton()
        .pointerStyle(.link)
        .disabled(model.chosen.isEmpty || model.isBusy || history.isWorking || history.isUnavailable)
    }
}

/// Which row is on its way now.
struct CleaningProgress: View {
    /// `nil` for the first moment.
    let progress: CleaningModel.Progress?
    let title: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let progress {
                HStack(spacing: 6) {
                    let number = min(progress.completed + 1, progress.total)
                    Text("Cleaning up: \(number) of \(progress.total)").fontWeight(.semibold).monospacedDigit()
                    if let title { Text(title).foregroundStyle(.quiet).lineLimit(1) }
                }
                ProgressView(value: Double(progress.completed), total: Double(progress.total))
            } else {
                ProgressView().progressViewStyle(.linear)
            }
        }
    }
}

struct SummaryText: View {
    let summary: CleaningModel.Summary
    let failures: Int

    var body: some View {
        Label {
            if summary.shown > 0 {
                Text("Test mode: \(summary.shown) items would be cleaned up. Nothing on the disk has changed.")
            } else {
                HStack(spacing: 6) {
                    Text(result).fontWeight(.semibold)
                    Text(note).foregroundStyle(.quiet)
                }
            }
        } icon: {
            if failures > 0 {
                StatusIcon(status: .warning)
            } else if summary.shown > 0 {
                Image(systemName: "testtube.2").foregroundStyle(.symbol)
            } else {
                StatusIcon(status: .success)
            }
        }
        .monospacedDigit()
        .lineLimit(2)
    }

    private var result: LocalizedStringResource {
        let count = summary.moved.count
        if count < summary.total {
            return "Done: \(count) of \(summary.total) items, \(summary.size.aboutText)."
        }
        return summary.hasWorktrees
            ? "Cleaned up \(count) items, \(summary.size.aboutText)."
            : "\(count) items in the Trash, \(summary.size.aboutText)."
    }

    private var note: LocalizedStringResource {
        if failures > 0 { return "\(failures) stayed in place." }
        if summary.leftovers > 0 { return "Some files of a worktree could not be deleted and are still in its folder." }
        if summary.moved.count < summary.total { return "You stopped the rest." }
        return "Space is freed when you empty the Trash."
    }
}

extension [Finding] {
    var totalSize: Int64 { reduce(0) { $0 + $1.size } }

    /// Git deletes a worktree itself, so then it is not just a move to the Trash.
    var actionTitle: LocalizedStringResource {
        if isEmpty { return "Choose What to Clean Up" }
        return contains { $0.kind == .worktree } ? "Clean Up \(count) Items" : "Move \(count) Items to Trash"
    }
}

/// Everything that will be done, before it is done (FR-005).
struct ConfirmationSheet: View {
    let model: CleaningModel
    let history: HistoryModel

    var body: some View {
        let chosen = model.chosen
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: String(localized: chosen.actionTitle) + "?").font(.headline)
                ConfirmationText(chosen: chosen)
                    .foregroundStyle(.quiet)
                    .fixedSize(horizontal: false, vertical: true)
            }
            List(chosen) { finding in
                ConfirmationRow(finding: finding, paths: paths(of: finding), home: model.workspace.home)
            }
            .sheetList()
            .frame(height: min(340, chosen.reduce(16) { $0 + height(of: $1) }))
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { model.isConfirming = false }.pointerStyle(.link)
                // Not the default button: Return must not remove anything by accident.
                Button {
                    model.isConfirming = false
                    model.clean(with: history)
                } label: {
                    Label {
                        Text(chosen.actionTitle)
                    } icon: {
                        Image(systemName: "trash")
                    }
                }
                .mainButton()
                .pointerStyle(.link)
            }
            .buttonBorderShape(.roundedRectangle(radius: 7))
            .controlSize(.large)
        }
        .padding(24)
        .frame(width: 480)
    }

    /// Files with the same name may lie in different folders.
    private func paths(of finding: Finding) -> [String] {
        guard model.section != .development else { return [] }
        return finding.items.map(\.path)
    }

    private func height(of finding: Finding) -> CGFloat {
        (finding.worktree?.ignoredFiles.isEmpty == false ? 54 : 34) + CGFloat(paths(of: finding).count) * 19
    }
}

/// How much goes, where to, and how it comes back.
struct ConfirmationText: View {
    let chosen: [Finding]

    var body: some View {
        let guaranteed = chosen.reduce(0) { $0 + $1.guaranteedSize }
        if chosen.contains(where: { $0.kind == .worktree }) {
            Text(
                "\(chosen.totalSize.aboutText). Git removes the worktrees and keeps their branches. Everything else goes to the Trash. You can put it all back from History."
            )
        } else {
            Text(
                "\(chosen.totalSize.aboutText). Space is freed when you empty the Trash. Until then, you can put everything back from History."
            )
        }
        if Double(guaranteed) < Double(chosen.totalSize) * 0.95 {
            Text("At least \(guaranteed.sizeText) will be freed: other folders share some of the files.")
        }
    }
}

struct ConfirmationRow: View {
    let finding: Finding
    /// Why it is suggested, when the user decides here.
    var note: String?
    let paths: [String]
    let home: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                FindingIcon(finding: finding)
                Text(finding.title).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 12)
                Text(finding.size.sizeText).monospacedDigit().foregroundStyle(.quiet)
            }
            Group {
                if let note { Text(note) }
                if let files = finding.worktree?.ignoredFiles, !files.isEmpty {
                    Text("To the Trash: \(files.map(\.escaped).formatted(.list(type: .and)))")
                }
                ForEach(paths, id: \.self) { path in
                    let path = path.shortened(home: home)
                    Text(path).lineLimit(1).truncationMode(.middle).help(path)
                }
            }
            .font(.callout).foregroundStyle(.quiet).padding(.leading, 34)
        }
        .padding(.vertical, 2)
    }
}
