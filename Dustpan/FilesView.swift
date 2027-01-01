import DustpanExecution
import DustpanModel
import SwiftUI

struct FilesView: View {
    @Bindable var model: CleaningModel
    @Bindable var sorting: SortingModel
    let history: HistoryModel
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    private enum Page: CaseIterable { case old, duplicates, sorting }

    var body: some View {
        VStack(spacing: 0) {
            SectionHeader(section: .files, note: note) {
                Picker("Show", selection: page) {
                    Text("Old").tag(Page.old)
                    Text("Duplicates").tag(Page.duplicates)
                    Text("Sort").tag(Page.sorting)
                }
                .neutralSegments()
                .labelsHidden()
                .fixedSize()
                .pointerStyle(.link)
                // The plan of the sorting is a list of its own.
                if !sorting.isShown {
                    SearchField(model: model)
                    OrderMenu(order: $model.order)
                }
                SectionScanControls(model, scan: scan)
            }
            if sorting.isShown {
                SortingView(sorting: sorting, model: model, history: history, scan: scan)
            } else {
                if model.rows.isEmpty, model.summary == nil {
                    NothingFound(model: model, section: .files, scan: scan)
                } else {
                    HStack(spacing: 0) {
                        list
                        if model.showsDetails {
                            Divider()
                            FindingDetails(model: model, scan: scan).frame(width: DetailsHeader.width)
                        }
                    }
                }
                CleaningBar(model: model, history: history)
            }
        }
        .sheet(isPresented: $model.isConfirming) { ConfirmationSheet(model: model, history: history) }
    }

    private var note: LocalizedStringResource? {
        if !sorting.isShown, let note = model.stopNote { return note }
        if sorting.isShown {
            return sorting.moves.isEmpty
                ? nil : "\(sorting.moves.count) files right in Downloads. Nothing is overwritten."
        }
        guard !model.rows.isEmpty else { return nil }
        return model.group == .duplicates
            ? "Files with identical contents. One copy of each always stays."
            : "Files not used for over \(model.preferences.thresholds.files) days. None is selected for you."
    }

    private var page: Binding<Page> {
        Binding {
            sorting.isShown ? .sorting : model.group == .duplicates ? .duplicates : .old
        } set: { page in
            sorting.isShown = page == .sorting
            if page != .sorting { model.group = page == .duplicates ? .duplicates : .oldFiles }
        }
    }

    private func scan() {
        model.scan()
        sorting.plan()
    }

    private var list: some View {
        VStack(spacing: 0) {
            TableHeader {
                Columns(hidesThird: model.showsDetails) {
                    Text("File")
                } second: {
                    Text(model.group == .duplicates ? "Copies" : "Why")
                } third: {
                    Text(model.group == .duplicates ? "Stays" : "Folder")
                } size: {
                    Text(model.group == .duplicates ? "Extra" : "Size")
                }
            }
            rows
        }
    }

    private var rows: some View {
        List(selection: $model.focused) {
            ForEach(model.shownRows) { finding in
                // One view for each row: with a bare `if` the list builds all rows at once.
                HStack(spacing: 0) { row(of: finding) }
                    .padding(.vertical, 4)
                    .tableRow(isSelected: model.focused == finding.id)
                    .accessibilityElement(children: .contain)
                    .accessibilityAction(named: Text("Select or Deselect")) { model.toggle(finding) }
                    .contextMenu { FindingActions(finding: finding, model: model) }
            }
        }
        .plainList()
        .searchResult(model.search, isEmpty: model.shownRows.isEmpty)
        .animation(reducesMotion ? nil : .standard, value: model.rows.map(\.id))
        .animation(reducesMotion ? nil : .standard, value: model.order)
        .previewKeys(model)
    }

    @ViewBuilder private func row(of finding: Finding) -> some View {
        if let duplicate = finding.duplicate {
            Columns(hidesThird: model.showsDetails) {
                FindingName(
                    finding: finding,
                    model: model,
                    // APFS keeps the content of a clone only once (FR-305).
                    note: finding.guaranteedSize == 0 ? "Clones: deleting them frees no space" : nil
                )
            } second: {
                Text("\(finding.items.count + 1), extra: \(finding.items.count)")
            } third: {
                CopyPicker(finding: finding, duplicate: duplicate, model: model)
            } size: {
                Text(finding.size.sizeText).monospacedDigit()
            }
        } else {
            Columns(hidesThird: model.showsDetails) {
                FindingName(
                    finding: finding,
                    model: model,
                    note: model.isAppListOld && finding.isInstaller
                        ? "Apps have changed since the scan. This may be out of date." : nil
                )
            } second: {
                Text(finding.reason.text).lineLimit(2)
            } third: {
                FolderText(path: finding.id, home: model.workspace.home)
            } size: {
                Text(finding.size.sizeText).monospacedDigit()
            }
        }
    }
}

/// The user decides which copy stays, never whether one does.
struct CopyPicker: View {
    let finding: Finding
    let duplicate: Finding.Duplicate
    let model: CleaningModel
    /// In the panel the whole path is next to it.
    var isInPanel = false

    var body: some View {
        let home = model.workspace.home
        Menu {
            Section("Keep this copy") {
                Button(duplicate.kept.path.shortened(home: home), systemImage: "checkmark") {}
                ForEach(finding.items) { item in
                    Button(item.path.shortened(home: home)) { model.keep(item, in: finding) }
                }
            }
        } label: {
            if isInPanel {
                Text("Change…")
            } else {
                FolderText(path: duplicate.kept.path, home: home)
            }
        }
        .menuStyle(.borderlessButton)
        .pointerStyle(.link)
        .disabled(model.isBusy)
        .accessibilityLabel(Text("Stays: \(duplicate.kept.path.shortened(home: home))"))
    }
}

/// Every copy of a group, and which of them stays (PRV-020 … PRV-023).
struct CopyList: View {
    let finding: Finding
    let duplicate: Finding.Duplicate
    let model: CleaningModel

    var body: some View {
        let home = model.workspace.home
        let shown = finding.shownCopies()
        VStack(alignment: .leading, spacing: 10) {
            Label("The contents match byte for byte (SHA-256)", systemImage: "equal.circle")
                .font(.callout).foregroundStyle(.quiet)
            ForEach(shown) { copy in
                let path = copy.path.shortened(home: home)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: path.escaped)
                    let date = copy.identity.modifiedAt.formatted(date: .abbreviated, time: .omitted)
                    Text(verbatim: String(localized: "Modified \(date)") + " · " + copy.size.sizeText)
                        .font(.callout).foregroundStyle(.quiet).monospacedDigit()
                    if copy == duplicate.kept {
                        Label {
                            Text("Stays")
                        } icon: {
                            StatusIcon(status: .success)
                        }
                        .frame(minHeight: 24)
                    } else {
                        Button("Keep This Copy") { model.keep(copy, in: finding) }
                            .buttonBorderShape(.roundedRectangle(radius: 7))
                            .pointerStyle(.link)
                            .disabled(model.isBusy)
                            .accessibilityLabel(Text("Keep this copy: \(path)"))
                            .frame(minHeight: 24)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quinary, in: .rect(cornerRadius: 8))
                .accessibilityElement(children: .contain)
            }
            if finding.copies.count > shown.count {
                HStack {
                    Text("and \(finding.copies.count - shown.count) more").foregroundStyle(.quiet)
                    CopyPicker(finding: finding, duplicate: duplicate, model: model, isInPanel: true).fixedSize()
                }
            }
        }
    }
}

private struct FolderText: View {
    let path: String
    let home: String

    var body: some View {
        Text(path.folderText(home: home)).lineLimit(1).truncationMode(.middle).tip(path.escaped)
    }
}

extension String {
    /// "Documents / Finance": the folder of the file, from the home folder.
    func folderText(home: String) -> String { (self as NSString).deletingLastPathComponent.placeText(home: home) }

    /// "Documents / Finance"
    func placeText(home: String) -> String {
        guard hasPrefix(home + "/") else { return escaped }
        return dropFirst(home.count + 1).split(separator: "/").joined(separator: " / ").escaped
    }
}

extension Finding {
    fileprivate var isInstaller: Bool { if case .installer = reason { true } else { false } }
}
