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
            SectionHeader(section: .files) {
                Picker("Show", selection: page) {
                    Text("Old").tag(Page.old)
                    Text("Duplicates").tag(Page.duplicates)
                    Text("Sort").tag(Page.sorting)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .pointerStyle(.link)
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
                            FindingDetails(model: model, scan: scan).frame(width: 270)
                        }
                    }
                }
                CleaningBar(model: model, history: history)
            }
        }
        .sheet(isPresented: $model.isConfirming) { ConfirmationSheet(model: model, history: history) }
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
        List(selection: $model.focused) {
            Section {
                ForEach(model.rows) { finding in
                    row(of: finding)
                        .padding(.vertical, 4)
                        .accessibilityElement(children: .contain)
                        .accessibilityAction(named: Text("Select or Deselect")) { model.toggle(finding) }
                        .contextMenu { FindingActions(finding: finding, model: model) }
                }
            } header: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(
                        model.group == .duplicates
                            ? "Files with identical contents. One copy of each always stays."
                            : "Files not used for over \(model.preferences.thresholds.files) days. None is selected for you."
                    )
                    .font(.callout).fontWeight(.regular)
                    Columns(hidesThird: model.showsDetails) {
                        Text("File").padding(.leading, 28)
                    } second: {
                        Text(model.group == .duplicates ? "Copies" : "Why")
                    } third: {
                        Text(model.group == .duplicates ? "Stays" : "Folder")
                    } size: {
                        Text(model.group == .duplicates ? "Extra" : "Size")
                    }
                    .font(.callout).fontWeight(.regular)
                }
            }
        }
        .plainList(headerHeight: 50)
        .animation(reducesMotion ? nil : .easeOut(duration: 0.3), value: model.rows.map(\.id))
        .onKeyPress(.space) {
            guard let finding = model.focusedFinding else { return .ignored }
            model.toggle(finding)
            return .handled
        }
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
                FindingName(finding: finding, model: model)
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
    /// In the panel, where the copies of one folder are listed too.
    var showsName = false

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
            if showsName {
                Text(duplicate.kept.path.shortened(home: home))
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

private struct FolderText: View {
    let path: String
    let home: String

    var body: some View {
        Text(path.folderText(home: home)).lineLimit(1).truncationMode(.middle).help(path)
    }
}

extension String {
    /// "Documents / Finance": the folder of the file, from the home folder.
    func folderText(home: String) -> String { (self as NSString).deletingLastPathComponent.placeText(home: home) }

    /// "Documents / Finance"
    func placeText(home: String) -> String {
        guard hasPrefix(home + "/") else { return self }
        return dropFirst(home.count + 1).split(separator: "/").joined(separator: " / ")
    }
}
