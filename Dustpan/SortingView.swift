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
                                        .font(.callout).foregroundStyle(Color(.blockedReason)).lineLimit(2)
                                } else if move.name != move.item.name {
                                    Text("Becomes \(move.name)").font(.callout).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Text(move.folder.placeText(home: home)).lineLimit(1).truncationMode(.middle)
                            .help(move.folder)
                            .frame(width: 210, alignment: .leading)
                        Text(move.item.reason.text).foregroundStyle(.secondary).lineLimit(1)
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
                Text("Sorting…").foregroundStyle(.secondary)
                Spacer(minLength: 0)
            } else if let summary = sorting.summary {
                Label {
                    Text(text(of: summary)).lineLimit(2)
                } icon: {
                    if summary.problem != nil || summary.moved + summary.shown < summary.total {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(Color(.blockedReason))
                    } else {
                        Image(systemName: summary.shown > 0 ? "testtube.2" : "checkmark.circle.fill")
                            .foregroundStyle(Color(.symbolTint))
                    }
                }
                .monospacedDigit()
                Spacer(minLength: 0)
                if let last = history.lastUndoable, last.kind == .sort {
                    Button("Put All Back", systemImage: "arrow.uturn.backward") {
                        Task { await history.restore(last.entries) }
                    }
                    .pointerStyle(.link)
                    .disabled(history.isWorking)
                }
                if !sorting.moves.isEmpty { action }
            } else {
                Text("You can undo the sorting in History.").foregroundStyle(.secondary)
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
                    .font(.callout).foregroundStyle(.secondary)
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
                        .font(.callout).foregroundStyle(.secondary)
                    if sorting.accepts(rule.folder) {
                        Text(rule.folder.placeText(home: home)).font(.callout).foregroundStyle(.secondary)
                    } else {
                        Text("This folder can't be used").font(.callout).foregroundStyle(Color(.blockedReason))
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
    @State var rule: SortRule
    let sorting: SortingModel
    let home: String
    let save: (SortRule) -> Void
    @State private var isChoosing = false
    @State private var matches: Int?
    @Environment(\.dismiss) private var dismiss

    private enum Field: CaseIterable {
        case name, type, age, source

        init(_ condition: SortRule.Condition) {
            self =
                switch condition {
                case .nameContains: .name
                case .fileExtension: .type
                case .olderThan: .age
                case .downloadedFrom: .source
                }
        }

        var title: LocalizedStringResource {
            switch self {
            case .name: "Name contains"
            case .type: "File type is"
            case .age: "Older than, days"
            case .source: "Downloaded from"
            }
        }

        func condition(_ text: String) -> SortRule.Condition {
            switch self {
            case .name: .nameContains(text)
            case .type: .fileExtension(text)
            case .age: .olderThan(days: 7)
            case .source: .downloadedFrom(text)
            }
        }
    }

    private var isFolderFine: Bool { !rule.folder.isEmpty && sorting.accepts(rule.folder) }
    private var isComplete: Bool {
        !rule.name.trimmingCharacters(in: .whitespaces).isEmpty && !rule.conditions.isEmpty
            && rule.conditions.allSatisfy(\.isComplete) && isFolderFine
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Sorting Rule").font(.headline)
            TextField("Rule name", text: $rule.name).textFieldStyle(.roundedBorder)
            VStack(alignment: .leading, spacing: 8) {
                Text("All of these must be true").font(.callout).foregroundStyle(.secondary)
                ForEach(rule.conditions.indices, id: \.self) { index in row(at: index) }
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Move to")
                    Text(rule.folder.isEmpty ? String(localized: "No folder yet") : rule.folder.placeText(home: home))
                        .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(rule.folder)
                    Spacer()
                    Button("Choose…", systemImage: "folder") { isChoosing = true }.pointerStyle(.link)
                }
                if !rule.folder.isEmpty, !isFolderFine {
                    Text("Files can't go there: the place is protected, on another disk, or it is Downloads itself.")
                        .font(.callout).foregroundStyle(Color(.blockedReason))
                }
            }
            HStack {
                if isComplete, let matches { Text("Fits \(matches) files").foregroundStyle(.secondary) }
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
            if let url = try? result.get() { rule.folder = url.path }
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

    private func row(at index: Int) -> some View {
        HStack {
            Picker(
                "Condition",
                selection: Binding {
                    Field(rule.conditions[index])
                } set: { field in
                    rule.conditions[index] = field.condition(text(at: index).wrappedValue)
                }
            ) { ForEach(Field.allCases, id: \.self) { Text($0.title).tag($0) } }
            .labelsHidden()
            .frame(width: 170)
            if case .olderThan(let days) = rule.conditions[index] {
                TextField(
                    "Days",
                    value: Binding {
                        days
                    } set: {
                        rule.conditions[index] = .olderThan(days: max(0, $0))
                    },
                    format: .number
                )
                .textFieldStyle(.roundedBorder)
            } else {
                TextField(prompt(at: index), text: text(at: index)).textFieldStyle(.roundedBorder)
            }
            Group {
                Button("Remove Condition", systemImage: "minus.circle") { rule.conditions.remove(at: index) }
                    .disabled(rule.conditions.count == 1)
                Button("Add Condition", systemImage: "plus.circle") {
                    rule.conditions.insert(.nameContains(""), at: index + 1)
                }
            }
            .buttonStyle(.borderless)
            .labelStyle(.iconOnly)
        }
        .pointerStyle(.link)
    }

    private func prompt(at index: Int) -> LocalizedStringKey {
        switch Field(rule.conditions[index]) {
        case .type: "pdf, docx"
        case .source: "example.com"
        case .name, .age: "invoice"
        }
    }

    private func text(at index: Int) -> Binding<String> {
        Binding {
            // The row may be drawn once more after its condition is gone.
            guard rule.conditions.indices.contains(index) else { return "" }
            return switch rule.conditions[index] {
            case .nameContains(let text), .fileExtension(let text), .downloadedFrom(let text): text
            case .olderThan: ""
            }
        } set: { text in
            rule.conditions[index] = Field(rule.conditions[index]).condition(text)
        }
    }
}
