import DustpanExecution
import DustpanModel
import SwiftUI

struct DockerView: View {
    @Bindable var model: DockerModel
    let history: HistoryModel

    var body: some View {
        VStack(spacing: 0) {
            SectionHeader(section: .docker) {
                if model.isScanning {
                    ProgressView().controlSize(.small)
                } else if model.content != nil {
                    Group {
                        if model.state != nil {
                            Text("Docker is running on this Mac")
                        } else if let date = model.scannedAt {
                            Text("Scanned \(date.relativeText)")
                        }
                    }
                    .font(.callout).foregroundStyle(.secondary)
                }
                if model.state != nil || model.content != nil {
                    Button("Scan Again", systemImage: "arrow.clockwise") { model.scan() }
                        .pointerStyle(.link)
                        .disabled(model.isBusy)
                }
            }
            if model.content != nil {
                if model.rows.isEmpty, model.volumes.isEmpty {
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
        List {
            if !model.rows.isEmpty {
                Section {
                    ForEach(model.rows) { DockerRow(row: $0, model: model, history: history) }
                } header: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Images, Containers, and Cache")
                        DockerColumns {
                            Text("Name").padding(.leading, 28)
                        } reason: {
                            Text("Why")
                        } recovery: {
                            Text("How to restore")
                        } size: {
                            Text("Size")
                        }
                        .font(.callout).fontWeight(.regular)
                    }
                }
            }
            if !model.volumes.isEmpty {
                Section {
                    ForEach(model.volumes) { DockerRow(row: $0, model: model, history: history) }
                } header: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Volumes without Containers")
                        Text("These may contain local databases. Each volume needs its own confirmation.")
                            .font(.callout).fontWeight(.regular)
                    }
                }
            }
            if let text = inUse {
                Label(text, systemImage: "lock").foregroundStyle(.secondary).listRowSeparator(.hidden)
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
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

/// The same widths in the header and in every row.
private struct DockerColumns<Name: View, Reason: View, Recovery: View, Size: View>: View {
    @ViewBuilder let name: Name
    @ViewBuilder let reason: Reason
    @ViewBuilder let recovery: Recovery
    @ViewBuilder let size: Size

    var body: some View {
        HStack(spacing: 12) {
            name.frame(maxWidth: .infinity, alignment: .leading)
            reason.frame(width: 190, alignment: .leading)
            recovery.frame(width: 200, alignment: .leading)
            size.frame(width: 80, alignment: .trailing)
        }
    }
}

private struct DockerRow: View {
    let row: DockerModel.Row
    let model: DockerModel
    let history: HistoryModel

    private var isVolume: Bool { row.items[0].kind == .volume }

    var body: some View {
        DockerColumns {
            HStack(spacing: 10) {
                if !isVolume {
                    Toggle(
                        isOn: Binding(get: { model.selected.contains(row.id) }, set: { _ in model.toggle(row) })
                    ) { Text("Select \(row.title)") }
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                    .disabled(model.isBusy)
                    .pointerStyle(.link)
                    .frame(width: 18)
                }
                SymbolIcon(name: row.items[0].kind.symbol)
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.title).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    if let failure {
                        Text(failure).font(.callout).foregroundStyle(Color(.blockedReason)).lineLimit(2).help(failure)
                    } else {
                        Text(row.subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
        } reason: {
            Text(row.reason).lineLimit(2)
        } recovery: {
            if isVolume {
                Button(role: .destructive) {
                    model.confirm([row])
                } label: {
                    Text(row.id == .unnamedVolumes ? "Delete Volumes…" : "Delete Volume…").foregroundStyle(.red)
                }
                .buttonBorderShape(.roundedRectangle(radius: 7))
                .pointerStyle(.link)
                .disabled(model.isBusy || history.isWorking || history.isUnavailable)
                .accessibilityLabel(Text("Delete \(row.title)"))
            } else {
                Text(row.recovery).lineLimit(2)
            }
        } size: {
            Text(row.size.sizeText).monospacedDigit()
        }
        .padding(.vertical, 4)
        .contentShape(.rect)
        .help(row.items.count == 1 ? row.items[0].details(separator: " · ") : "")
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
                        Text("Starting…").foregroundStyle(.secondary)
                    }
                } else {
                    Button("Start Docker Desktop", systemImage: "play.fill") { model.start() }
                        .buttonStyle(.borderedProminent)
                        .pointerStyle(.link)
                }
            }
        case .notInstalled:
            message("Docker isn't installed on this Mac", nil) {}
        case .remote(let name):
            message(
                "Docker is connected to another computer",
                "The current context is “\(name)”. Dustpan only works with Docker on this Mac. Switch the context and scan again."
            ) { scanButton("Scan Again") }
        case .unavailable(let text):
            message("Docker doesn't answer", "\(text)") { scanButton("Scan Again") }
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

    var body: some View {
        HStack(spacing: 12) {
            if model.isDeleting {
                VStack(alignment: .leading, spacing: 5) {
                    if let progress = model.progress, progress.completed < progress.total {
                        HStack(spacing: 6) {
                            Text("Deleting: \(progress.completed + 1) of \(progress.total)")
                                .fontWeight(.semibold).monospacedDigit()
                            Text(progress.current ?? "").foregroundStyle(.secondary).lineLimit(1)
                        }
                        ProgressView(value: Double(progress.completed), total: Double(progress.total))
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                }
                Button("Stop", systemImage: "stop.fill") { model.stop() }.pointerStyle(.link)
            } else {
                if let summary = model.summary, model.chosen.isEmpty {
                    DockerSummary(summary: summary, failures: model.failures.count)
                } else if model.chosen.isEmpty {
                    Text("Nothing selected").foregroundStyle(.secondary)
                } else {
                    let size = model.chosen.flatMap(\.items).totalSize
                    HStack(spacing: 6) {
                        Text("\(model.chosen.count) of \(model.rows.count) selected, \(size.aboutText)")
                            .monospacedDigit()
                        Text("Docker actions can't be undone.").foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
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
        .buttonStyle(.borderedProminent)
        .tint(.red)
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
                    Text(note).foregroundStyle(.secondary)
                }
            }
        } icon: {
            if failures > 0 || summary.isUnavailable {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(Color(.blockedReason))
            } else {
                Image(systemName: summary.shown > 0 ? "testtube.2" : "checkmark.circle.fill")
                    .foregroundStyle(Color(.symbolTint))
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
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text(confirmation.question).font(.headline)
                Group {
                    Text("\(size.aboutText). This can't be undone.")
                    if confirmation.isVolumes {
                        Label(
                            "A volume may hold a database. Its data will be gone for good.",
                            systemImage: "exclamationmark.triangle"
                        )
                        .foregroundStyle(Color(.blockedReason))
                    }
                    if Double(guaranteed) < Double(size) * 0.95 {
                        Text("At least \(guaranteed.sizeText) will be freed: other images share some of the layers.")
                    }
                }
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            List {
                ForEach(confirmation.rows) { row in
                    ForEach(row.items) { item in
                        HStack(spacing: 10) {
                            SymbolIcon(name: item.kind.symbol)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.title).lineLimit(1).truncationMode(.middle)
                                // One under another: every tag that goes has to be seen (FR-210).
                                Text(item.details(separator: "\n")).font(.callout).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                if item.kind == .image {
                                    Text(row.recovery).font(.callout).foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 12)
                            Text(item.size.sizeText).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            .listStyle(.bordered)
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
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .pointerStyle(.link)
            }
            .buttonBorderShape(.roundedRectangle(radius: 7))
            .controlSize(.large)
        }
        .padding(22)
        .frame(width: 500)
    }
}
