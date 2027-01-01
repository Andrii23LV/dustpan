import DustpanExecution
import DustpanModel
import SwiftUI

struct DockerView: View {
    @Bindable var model: DockerModel
    let history: HistoryModel

    var body: some View {
        VStack(spacing: 0) {
            SectionHeader(section: .docker) {
                if model.content != nil, model.state != nil, !model.isScanning {
                    Text("Docker is running on this Mac").font(.callout).foregroundStyle(.quiet)
                }
                if model.hasList {
                    SearchField(model: model)
                    OrderMenu(order: $model.order)
                }
                SectionScanControls(
                    wasScanned: model.state != nil || model.content != nil,
                    scannedAt: model.content == nil ? nil : model.scannedAt,
                    isScanning: model.isScanning,
                    isBusy: model.isBusy,
                    scan: model.scan,
                    stop: model.stop
                )
            }
            if model.content != nil {
                if !model.hasList {
                    ContentUnavailableView("Nothing to clean up here", systemImage: AppSection.docker.symbol)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    list
                }
            } else {
                DockerUnavailableView(model: model).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            // What was deleted stays on the screen even when Docker is gone (FR-006).
            if model.content != nil || model.summary != nil { DockerBar(model: model, history: history) }
        }
        .sheet(item: $model.confirmation) { DockerConfirmationSheet(confirmation: $0, model: model, history: history) }
    }

    private var list: some View {
        VStack(spacing: 0) {
            TableHeader {
                Columns {
                    Text("Name")
                } second: {
                    Text("Why")
                } third: {
                    Text("How to restore")
                } size: {
                    Text("Size")
                }
            }
            List(selection: $model.focused) {
                let rows = model.rows.filter(model.matchesSearch)
                let volumes = model.volumes.filter(model.matchesSearch)
                if !rows.isEmpty {
                    GroupTitle(title: "Images, Containers, and Cache")
                    ForEach(rows) {
                        DockerRow(row: $0, model: model, history: history)
                            .tableRow(isSelected: model.focused == $0.id)
                    }
                }
                if !volumes.isEmpty {
                    GroupTitle(
                        title: "Volumes without Containers",
                        note: "These may contain local databases. Each volume needs its own confirmation."
                    )
                    ForEach(volumes) {
                        DockerRow(row: $0, model: model, history: history)
                            .tableRow(isSelected: model.focused == $0.id)
                    }
                }
                if model.search.isEmpty, let text = inUse {
                    Label(text, systemImage: "lock").foregroundStyle(.quiet).tableRow().listRowSeparator(.hidden)
                        .selectionDisabled()
                }
            }
            .plainList()
            .searchResult(model.search, isEmpty: model.shownRows.isEmpty)
            .previewKeys(model)
        }
    }

    /// What takes the rest of the space (FR-206).
    private var inUse: String? {
        let items = model.content?.inUse ?? []
        func count(_ kind: DockerItem.Kind, _ text: (Int) -> LocalizedStringResource) -> String? {
            let count = items.count { $0.kind == kind }
            return count == 0 ? nil : String(localized: text(count))
        }
        let parts = [
            count(.image) { "\($0) images" }, count(.container) { "\($0) containers" },
            count(.volume) { "\($0) volumes" },
        ].compactMap(\.self)
        guard !parts.isEmpty else { return nil }
        let size = items.totalSize
        return String(localized: "In use: \(parts.formatted(.list(type: .and))), \(size.aboutText)")
    }
}

private struct DockerRow: View {
    let row: DockerModel.Row
    let model: DockerModel
    let history: HistoryModel

    private var isVolume: Bool { row.items[0].kind == .volume }

    var body: some View {
        Columns {
            HStack(spacing: 10) {
                if !isVolume {
                    Toggle(
                        isOn: Binding(get: { model.selected.contains(row.id) }, set: { _ in model.toggle(row) })
                    ) { Text("Select \(row.title)") }
                    .toggleStyle(.check)
                    .labelsHidden()
                    .disabled(model.isBusy)
                    .pointerStyle(.link)
                    .frame(width: 18)
                } else {
                    // The names stay in one column.
                    Color.clear.frame(width: 18, height: 1)
                }
                SymbolIcon(name: row.items[0].kind.symbol)
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.title).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    if let failure {
                        Label(warning: Text(failure)).font(.callout).lineLimit(2).tip(failure)
                    } else {
                        Text(row.subtitle).font(.callout).foregroundStyle(.quiet).lineLimit(1)
                    }
                }
                // Here is no panel with details for it.
                if model.focused == row.id {
                    Spacer(minLength: 4)
                    PreviewButton(row: row, list: model).labelStyle(.iconOnly).buttonStyle(.borderless)
                        .tip(String(localized: "Quick Look"))
                }
            }
        } second: {
            Text(row.reason).lineLimit(2)
        } third: {
            if isVolume {
                deleteButton
            } else {
                Text(row.recovery).lineLimit(2)
            }
        } size: {
            Text(row.size.sizeText).monospacedDigit()
        }
        .padding(.vertical, 4)
        .contentShape(.rect)
        .contextMenu { PreviewButton(row: row, list: model) }
        .tip(row.items.count == 1 ? row.items[0].details(separator: " · ") : "")
    }

    private var deleteButton: some View {
        Button(role: .destructive) {
            model.confirm([row])
        } label: {
            Text(row.id == .unnamedVolumes ? "Delete Volumes…" : "Delete Volume…").foregroundStyle(
                Color(.destructiveText)
            )
        }
        .buttonBorderShape(.roundedRectangle(radius: 7))
        .pointerStyle(.link)
        .disabled(model.isBusy || history.isWorking || history.isUnavailable)
        .accessibilityLabel(Text("Delete \(row.title)"))
    }

    /// The row of several things says how many of them stayed.
    private var failure: String? {
        let failures = row.items.compactMap { model.failures[$0.id] }
        guard let first = failures.first else { return nil }
        let text = String(localized: first.problem?.text ?? "Result unknown")
        return failures.count == 1
            ? String(localized: "Not deleted. \(text)") : String(localized: "\(failures.count) not deleted. \(text)")
    }
}

/// One action instead of the list (ERR-003).
private struct DockerUnavailableView: View {
    let model: DockerModel

    var body: some View {
        switch model.isStarting ? .notRunning : model.state {
        case nil:
            message("Nothing checked yet", nil) { scanButton("Scan") }
        case .notRunning:
            message(
                "Docker Desktop isn't running",
                "Start it to see images, containers, and volumes. Containers set to restart automatically may start too."
            ) {
                if model.isStarting {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Starting…").foregroundStyle(.quiet)
                        // Docker goes on; only the waiting ends.
                        Button("Stop", systemImage: "stop.fill") { model.stop() }.pointerStyle(.link)
                    }
                } else {
                    Button("Start Docker Desktop", systemImage: "play.fill") { model.start() }
                        .mainButton()
                        .pointerStyle(.link)
                }
            }
        case .notInstalled:
            message("Docker isn't installed on this Mac", nil) {}
        case .remote(let name):
            message(
                "Docker is connected to another computer",
                "The current context is “\(name.escaped)”. Dustpan only works with Docker on this Mac. Switch the context and scan again."
            ) { scanButton("Scan Again") }
        case .unavailable(let text):
            message("Docker doesn't answer", "\(text.escapedLines)") { scanButton("Scan Again") }
        case .ready:
            ProgressView("Scanning…")
        }
    }

    private func scanButton(_ title: LocalizedStringKey) -> some View {
        Button(title, systemImage: "arrow.clockwise") { model.scan() }.pointerStyle(.link).disabled(model.isBusy)
    }

    private func message(
        _ title: LocalizedStringKey,
        _ text: LocalizedStringKey?,
        @ViewBuilder action: () -> some View
    ) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: ItemKind.dockerContainer.symbol)
        } description: {
            if let text { Text(text) }
        } actions: {
            action().buttonBorderShape(.roundedRectangle(radius: 7)).controlSize(.large)
        }
    }
}

private struct DockerBar: View {
    let model: DockerModel
    let history: HistoryModel
    /// The summary whose bar has been swept.
    @State private var swept: UUID?

    var body: some View {
        HStack(spacing: 12) {
            if model.isDeleting {
                VStack(alignment: .leading, spacing: 4) {
                    if let progress = model.progress, progress.completed < progress.total {
                        HStack(spacing: 6) {
                            Text("Deleting: \(progress.completed + 1) of \(progress.total)")
                                .fontWeight(.semibold).monospacedDigit()
                            Text(progress.current ?? "").foregroundStyle(.quiet).lineLimit(1)
                        }
                        ProgressView(value: Double(progress.completed), total: Double(progress.total))
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                }
                Button("Stop", systemImage: "stop.fill") { model.stop() }.pointerStyle(.link)
            } else {
                if let summary = model.summary, model.chosen.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        DockerSummary(summary: summary, failures: model.failures.count)
                        if !summary.deleted.isEmpty {
                            SweepBar(
                                before: summary.before,
                                removed: summary.size,
                                color: AppSection.docker.color,
                                isSwept: swept == summary.id
                            ) { swept = summary.id }
                        }
                    }
                } else if model.chosen.isEmpty {
                    Text("Nothing selected").foregroundStyle(.quiet)
                } else {
                    let size = model.chosen.flatMap(\.items).totalSize
                    HStack(spacing: 6) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(model.chosen.count) of \(model.rows.count) selected, \(size.aboutText)")
                                .monospacedDigit()
                            HiddenCount(count: model.hiddenCount)
                        }
                        Text("Docker actions can't be undone").foregroundStyle(.quiet)
                    }
                }
                if model.summary == nil || !model.chosen.isEmpty { SelectionButtons(list: model) }
                Spacer(minLength: 0)
                if model.summary != nil, model.chosen.isEmpty {
                    // The result needs the space.
                    SelectionButtons(list: model).labelStyle(.iconOnly)
                }
                if !model.chosen.isEmpty { action }
            }
        }
        .buttonBorderShape(.roundedRectangle(radius: 7))
        .controlSize(.large)
        .padding(.horizontal, 20)
        .frame(height: 52)
        .overlay(alignment: .top) { Divider() }
    }

    private var action: some View {
        Button {
            model.confirmSelection()
        } label: {
            Label {
                Text(verbatim: String(localized: "Delete \(model.chosen.count) Items") + "…")
            } icon: {
                Image(systemName: "trash")
            }
        }
        .destructiveButton()
        .pointerStyle(.link)
        .disabled(model.isBusy || history.isWorking || history.isUnavailable)
    }
}

private struct DockerSummary: View {
    let summary: DockerModel.Summary
    let failures: Int

    var body: some View {
        Label {
            if summary.isUnavailable {
                Text("Nothing was deleted: Docker stopped or switched to another context.")
            } else if summary.shown > 0 {
                Text("Test mode: \(summary.shown) items would be deleted. Nothing in Docker has changed.")
            } else {
                HStack(spacing: 6) {
                    Text("Deleted \(summary.deleted.count) of \(summary.total), \(summary.size.aboutText).")
                        .fontWeight(.semibold)
                    Text(note).foregroundStyle(.quiet)
                }
            }
        } icon: {
            if failures > 0 || summary.isUnavailable {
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

    private var note: LocalizedStringResource {
        if failures > 0 {
            let text = String(localized: summary.reason?.problem?.text ?? "Result unknown")
            return failures == 1 ? "Not deleted. \(text)" : "\(failures) not deleted. \(text)"
        }
        if summary.deleted.count < summary.total { return "You stopped the rest." }
        // Docker keeps everything in one big file that shrinks later (FR-216).
        return "macOS may get the space back a little later."
    }
}

/// Every object by name, before it is gone for good (FR-209, FR-213).
struct DockerConfirmationSheet: View {
    let confirmation: DockerModel.Confirmation
    let model: DockerModel
    let history: HistoryModel

    var body: some View {
        let items = confirmation.items
        let size = items.totalSize
        let guaranteed = items.reduce(0) { $0 + $1.guaranteedSize }
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(confirmation.question).font(.headline)
                Group {
                    Text("\(size.aboutText). This can't be undone.")
                    if confirmation.isVolumes {
                        Label(warning: Text("A volume may hold a database. Its data will be gone for good."))
                            .foregroundStyle(.primary)
                    }
                    if Double(guaranteed) < Double(size) * 0.95 {
                        Text("At least \(guaranteed.sizeText) will be freed: other images share some of the layers.")
                    }
                }
                .foregroundStyle(.quiet)
                .fixedSize(horizontal: false, vertical: true)
            }
            List {
                ForEach(confirmation.rows) { row in
                    ForEach(row.items) { item in
                        HStack(spacing: 10) {
                            SymbolIcon(name: item.kind.symbol)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title).lineLimit(1).truncationMode(.middle)
                                // One under another: every tag that goes has to be seen (FR-210).
                                Text(item.details(separator: "\n")).font(.callout).foregroundStyle(.quiet)
                                    .fixedSize(horizontal: false, vertical: true)
                                if item.kind == .image {
                                    Text(row.recovery).font(.callout).foregroundStyle(.quiet)
                                }
                            }
                            Spacer(minLength: 12)
                            Text(item.size.sizeText).monospacedDigit().foregroundStyle(.quiet)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            .sheetList()
            .frame(
                height: min(
                    340,
                    items.reduce(20) {
                        $0 + ($1.kind == .image ? 62 : 46) + CGFloat($1.tags.count > 1 ? $1.tags.count * 16 : 0)
                    }
                )
            )
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { model.confirmation = nil }.pointerStyle(.link)
                // Not the default button: Return must not delete anything by accident.
                Button {
                    model.confirmation = nil
                    model.delete(confirmation, with: history)
                } label: {
                    Label {
                        Text("Delete Forever")
                    } icon: {
                        Image(systemName: "trash")
                    }
                }
                .destructiveButton()
                .pointerStyle(.link)
            }
            .buttonBorderShape(.roundedRectangle(radius: 7))
            .controlSize(.large)
        }
        .padding(24)
        .frame(width: 500)
    }
}
