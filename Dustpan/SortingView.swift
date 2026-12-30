import DustpanExecution
import DustpanModel
import SwiftUI

/// The whole plan at once, so the button works without another question (FR-326).
struct SortingView: View {
    @Bindable var sorting: SortingModel
    @Bindable var model: CleaningModel
    let history: HistoryModel
    let scan: () -> Void

    private var home: String { model.workspace.home }

    var body: some View {
        HStack(spacing: 0) {
            Group {
                if sorting.plannedAt == nil {
                    if sorting.isPlanning {
                        ProgressView("Scanning…")
                    } else {
                        ContentUnavailableView {
                            Label("Nothing checked yet", systemImage: AppSection.files.symbol)
                        } actions: {
                            Button("Scan", systemImage: "arrow.clockwise", action: scan).pointerStyle(.link)
                        }
                    }
                } else if sorting.isUnreadable {
                    ContentUnavailableView {
                        Label("Dustpan can't look into Downloads", systemImage: "lock")
                    } description: {
                        Text("Allow access in System Settings › Privacy & Security › Files & Folders, then scan again.")
                    } actions: {
                        Button("Scan Again", systemImage: "arrow.clockwise", action: scan).pointerStyle(.link)
                    }
                } else if sorting.moves.isEmpty {
                    ContentUnavailableView("Downloads is already tidy", systemImage: "checkmark.circle")
                } else {
                    list
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            rules.frame(width: 250)
        }
        bar
            .sheet(item: $sorting.edited) { SortRuleEditor(rule: $0, sorting: sorting, home: home, save: save) }
    }

    // MARK: Plan

    private var list: some View {
        List {
            Section {
                ForEach(sorting.moves) { move in
                    HStack(spacing: 12) {
                        HStack(spacing: 10) {
                            ItemIcon(kind: .file, name: move.item.name)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(move.item.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                                if let failure = sorting.failures[move.id] {
                                    Text("Not moved. \(String(localized: failure.problem?.text ?? "Result unknown"))")
                                        .font(.callout).foregroundStyle(.blocked).lineLimit(2)
                                } else if move.name != move.item.name {
                                    Text("Becomes \(move.name)").font(.callout).foregroundStyle(.quiet).lineLimit(1)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Text(move.folder.placeText(home: home)).lineLimit(1).truncationMode(.middle)
                            .help(move.folder)
                            .frame(width: 210, alignment: .leading)
                        Text(move.item.reason.text).foregroundStyle(.quiet).lineLimit(1)
                            .frame(width: 140, alignment: .leading)
                    }
                    .padding(.vertical, 4)
                    .accessibilityElement(children: .combine)
                    .contextMenu {
                        Button("Show in Finder", systemImage: "folder") {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: move.item.path)])
                        }
                        Button("Add to Exclusions", systemImage: "hand.raised") {
                            model.preferences.exclusions.append(move.item.path)
                        }
                        .disabled(sorting.isSorting)
                    }
                }
            } header: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(sorting.moves.count) files right in Downloads. Nothing is overwritten.")
                        .font(.callout).fontWeight(.regular)
                    HStack(spacing: 12) {
                        Text("File").frame(maxWidth: .infinity, alignment: .leading)
                        Text("To").frame(width: 210, alignment: .leading)
                        Text("Why").frame(width: 140, alignment: .leading)
                    }
                    .font(.callout).fontWeight(.regular)
                }
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
    }

    private var bar: some View {
        HStack(spacing: 12) {
            if sorting.isSorting {
                ProgressView().controlSize(.small)
                Text("Sorting…").foregroundStyle(.quiet)
                Spacer(minLength: 0)
            } else if let summary = sorting.summary {
                Label {
                    Text(text(of: summary)).lineLimit(2)
                } icon: {
                    if summary.problem != nil || summary.moved + summary.shown < summary.total {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(.blocked)
                    } else {
                        Image(systemName: summary.shown > 0 ? "testtube.2" : "checkmark.circle.fill")
                            .foregroundStyle(.symbol)
                    }
                }
                .monospacedDigit()
                Spacer(minLength: 0)
                if let last = history.undoable(summary.operation) {
                    Button("Put All Back", systemImage: "arrow.uturn.backward") {
                        Task { await history.restore(last.entries) }
                    }
                    .pointerStyle(.link)
                    .disabled(history.isWorking)
                }
                if !sorting.moves.isEmpty { action }
            } else {
                Text("You can undo the sorting in History.").foregroundStyle(.quiet)
                Spacer(minLength: 0)
                if !sorting.moves.isEmpty { action }
            }
        }
        .buttonBorderShape(.roundedRectangle(radius: 7))
        .controlSize(.large)
        .padding(.horizontal, 20)
        .frame(height: 52)
        .overlay(alignment: .top) { Divider() }
    }

    private var action: some View {
        Button("Sort \(sorting.moves.count) Files", systemImage: "folder.badge.gearshape") {
            sorting.sort(with: history)
        }
        .buttonStyle(.borderedProminent)
        .pointerStyle(.link)
        .disabled(sorting.isPlanning || history.isWorking || history.isUnavailable)
    }

    private func text(of summary: SortingModel.Summary) -> LocalizedStringResource {
        if summary.shown > 0 {
            return "Test mode: \(summary.shown) files would be moved. Nothing on the disk has changed."
        }
        if let problem = summary.problem {
            return "Sorted \(summary.moved) of \(summary.total) files. \(String(localized: problem.text))"
        }
        return "Sorted \(summary.moved) of \(summary.total) files."
    }

    // MARK: Rules

    private var rules: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("My rules").font(.headline)
                if !model.preferences.sortRules.isEmpty {
                    Panel {
                        ForEach(model.preferences.sortRules) { rule in
                            row(of: rule)
                            if rule.id != model.preferences.sortRules.last?.id { Divider() }
                        }
                    }
                }
                Button("New Rule…", systemImage: "plus") {
                    sorting.edited = SortRule(name: "", conditions: [.nameContains("")], folder: "")
                }
                .buttonBorderShape(.roundedRectangle(radius: 7))
                .pointerStyle(.link)
                Text("By type").font(.headline).padding(.top, 10)
                Text("For files that none of your rules fits. The folders are created in Downloads.")
                    .font(.callout).foregroundStyle(.quiet)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
        .disabled(sorting.isSorting)
    }

    private func row(of rule: SortRule) -> some View {
        HStack(alignment: .top) {
            Button {
                sorting.edited = rule
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(rule.name).fontWeight(.medium)
                    Text(rule.conditions.map(\.text).joined(separator: ", "))
                        .font(.callout).foregroundStyle(.quiet)
                    if sorting.accepts(rule.folder) {
                        Text(rule.folder.placeText(home: home)).font(.callout).foregroundStyle(.quiet)
                    } else {
                        Text("This folder can't be used").font(.callout).foregroundStyle(.blocked)
                    }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .accessibilityHint(Text("Edit"))
            Toggle(
                isOn: Binding {
                    rule.isEnabled
                } set: { isOn in
                    change(rule) { rules, index in rules[index].isEnabled = isOn }
                }
            ) { Text(rule.name) }
            .toggleStyle(.checkbox)
            .labelsHidden()
            .pointerStyle(.link)
        }
        .contextMenu {
            Button("Edit…", systemImage: "pencil") { sorting.edited = rule }
            // The first rule that fits wins, so the order matters (FR-324).
            Button("Move Up", systemImage: "arrow.up") {
                change(rule) { rules, index in rules.swapAt(index, index - 1) }
            }
            .disabled(rule.id == model.preferences.sortRules.first?.id)
            Button("Move Down", systemImage: "arrow.down") {
                change(rule) { rules, index in rules.swapAt(index, index + 1) }
            }
            .disabled(rule.id == model.preferences.sortRules.last?.id)
            Divider()
            Button("Delete Rule", systemImage: "trash", role: .destructive) {
                change(rule) { rules, index in rules.remove(at: index) }
            }
        }
    }

    private func change(_ rule: SortRule, _ body: (inout [SortRule], Int) -> Void) {
        guard let index = model.preferences.sortRules.firstIndex(where: { $0.id == rule.id }) else { return }
        body(&model.preferences.sortRules, index)
    }

    private func save(_ rule: SortRule) {
        if model.preferences.sortRules.contains(where: { $0.id == rule.id }) {
            change(rule) { rules, index in rules[index] = rule }
        } else {
            model.preferences.sortRules.append(rule)
        }
    }
}

extension SortRule.Condition {
    var text: String {
        switch self {
        case .nameContains(let text): String(localized: "name contains “\(text)”")
        case .fileExtension(let text): String(localized: "type \(text)")
        case .olderThan(let days): String(localized: "older than \(days) days")
        case .downloadedFrom(let text): String(localized: "downloaded from “\(text)”")
        }
    }

    /// Something the user has filled in.
    var isComplete: Bool {
        switch self {
        case .nameContains(let text), .fileExtension(let text), .downloadedFrom(let text):
            text.contains { $0.isLetter || $0.isNumber || $0.isPunctuation || $0.isSymbol }
        case .olderThan(let days): days > 0
        }
    }
}

/// A new rule, or a change of an old one.
private struct SortRuleEditor: View {
    /// A row keeps its text as typed and its place among the others.
    private struct Row: Identifiable {
        let id = UUID()
        var field = Field.name
        var text = ""

        var condition: SortRule.Condition {
            switch field {
            case .name: .nameContains(text)
            case .type: .fileExtension(text)
            case .age: .olderThan(days: Int(text.trimmingCharacters(in: .whitespaces)) ?? 0)
            case .source: .downloadedFrom(text)
            }
        }
    }

    private enum Field: CaseIterable {
        case name, type, age, source

        var title: LocalizedStringResource {
            switch self {
            case .name: "Name contains"
            case .type: "File type is"
            case .age: "Older than, days"
            case .source: "Downloaded from"
            }
        }

        var prompt: LocalizedStringResource {
            switch self {
            case .name: "invoice"
            case .type: "pdf, docx"
            case .age: "Days"
            case .source: "example.com"
            }
        }
    }

    let sorting: SortingModel
    let home: String
    let save: (SortRule) -> Void
    @State private var original: SortRule
    @State private var rows: [Row]
    @State private var isChoosing = false
    @State private var matches: Int?
    @Environment(\.dismiss) private var dismiss

    init(rule: SortRule, sorting: SortingModel, home: String, save: @escaping (SortRule) -> Void) {
        self.sorting = sorting
        self.home = home
        self.save = save
        _original = State(initialValue: rule)
        _rows = State(
            initialValue: rule.conditions.map { condition in
                switch condition {
                case .nameContains(let text): Row(field: .name, text: text)
                case .fileExtension(let text): Row(field: .type, text: text)
                case .olderThan(let days): Row(field: .age, text: String(days))
                case .downloadedFrom(let text): Row(field: .source, text: text)
                }
            }
        )
    }

    private var rule: SortRule {
        var rule = original
        rule.conditions = rows.map(\.condition)
        return rule
    }

    private var isFolderFine: Bool { !original.folder.isEmpty && sorting.accepts(original.folder) }
    private var isComplete: Bool {
        !original.name.trimmingCharacters(in: .whitespaces).isEmpty && !rows.isEmpty
            && rows.allSatisfy(\.condition.isComplete) && isFolderFine
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Sorting Rule").font(.headline)
            TextField("Rule name", text: $original.name).textFieldStyle(.roundedBorder)
            VStack(alignment: .leading, spacing: 8) {
                Text("All of these must be true").font(.callout).foregroundStyle(.quiet)
                ForEach(rows) { row in line(of: binding(to: row)) }
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    let folder = original.folder
                    Text("Move to")
                    Text(folder.isEmpty ? String(localized: "No folder yet") : folder.placeText(home: home))
                        .foregroundStyle(.quiet).lineLimit(1).truncationMode(.middle).help(folder)
                    Spacer()
                    Button("Choose…", systemImage: "folder") { isChoosing = true }.pointerStyle(.link)
                }
                if !original.folder.isEmpty, !isFolderFine {
                    Text("Files can't go there: the place is protected, on another disk, or it is Downloads itself.")
                        .font(.callout).foregroundStyle(.blocked)
                }
            }
            HStack {
                if isComplete, let matches { Text("Fits \(matches) files").foregroundStyle(.quiet) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.pointerStyle(.link)
                Button("Save") {
                    save(rule)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .pointerStyle(.link)
                .disabled(!isComplete)
            }
            .controlSize(.large)
        }
        .buttonBorderShape(.roundedRectangle(radius: 7))
        .fixedSize(horizontal: false, vertical: true)
        .padding(22)
        .frame(width: 480)
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.folder]) { result in
            if let url = try? result.get() { original.folder = url.path }
        }
        .task(id: rule) {
            matches = nil
            // While the user types, only the last version is worth a look at the disk.
            try? await Task.sleep(for: .seconds(0.3))
            guard isComplete, !Task.isCancelled else { return }
            var rule = rule
            rule.isEnabled = true
            let count = await sorting.count(for: rule)
            if !Task.isCancelled { matches = count }
        }
    }

    /// By ID: a text field may write its value once more after its row is gone.
    private func binding(to row: Row) -> Binding<Row> {
        Binding {
            rows.first { $0.id == row.id } ?? row
        } set: { new in
            if let index = rows.firstIndex(where: { $0.id == row.id }) { rows[index] = new }
        }
    }

    private func line(of row: Binding<Row>) -> some View {
        HStack {
            Picker("Condition", selection: row.field) {
                ForEach(Field.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .frame(width: 170)
            TextField(text: row.text, prompt: Text(row.wrappedValue.field.prompt)) {
                Text(row.wrappedValue.field.title)
            }
            .textFieldStyle(.roundedBorder)
            .labelsHidden()
            Group {
                Button("Remove Condition", systemImage: "minus.circle") {
                    rows.removeAll { $0.id == row.wrappedValue.id }
                }
                .disabled(rows.count == 1)
                Button("Add Condition", systemImage: "plus.circle") {
                    let index = rows.firstIndex { $0.id == row.wrappedValue.id } ?? rows.count - 1
                    rows.insert(Row(), at: index + 1)
                }
            }
            .buttonStyle(.borderless)
            .labelStyle(.iconOnly)
        }
        .pointerStyle(.link)
        .onChange(of: row.wrappedValue.field) { old, new in
            // "invoice" is no number of days, and 7 is no name.
            if new == .age { row.wrappedValue.text = "7" } else if old == .age { row.wrappedValue.text = "" }
        }
    }
}
