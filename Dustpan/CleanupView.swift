import DustpanModel
import SwiftUI

/// At the bottom of the overview, where every section has its own action.
struct CleanupBar: View {
    @Bindable var cleanup: Cleanup
    let history: HistoryModel
    /// The summary whose bar has been swept.
    @State private var swept: UUID?

    var body: some View {
        HStack(spacing: 12) {
            if cleanup.isCleaning {
                CleaningProgress(
                    progress: cleanup.progress,
                    title: cleanup.models.lazy.flatMap(\.findings).first { $0.id == cleanup.progress?.current }?.title
                )
                Button("Stop", systemImage: "stop.fill") { cleanup.stop() }.pointerStyle(.link)
            } else if let summary = cleanup.result(in: history) {
                VStack(alignment: .leading, spacing: 8) {
                    SummaryText(summary: summary, failures: cleanup.failures)
                    if !summary.moved.isEmpty {
                        SweepBar(
                            before: summary.before,
                            removed: summary.size,
                            color: AppSection.overview.color,
                            isSwept: swept == summary.id
                        ) { swept = summary.id }
                    }
                }
                Spacer(minLength: 0).layoutPriority(-2)
                if !summary.moved.isEmpty { OpenTrashButton().layoutPriority(-1) }
                if let last = history.undoable(summary.operation) {
                    Button("Put All Back", systemImage: "arrow.uturn.backward") {
                        Task { await history.restore(last.entries) }
                    }
                    .pointerStyle(.link)
                    .disabled(history.isWorking)
                }
                if cleanup.hasOffers {
                    ViewThatFits(in: .horizontal) {
                        action
                        action.labelStyle(.iconOnly).tip(String(localized: "Clean Up Suggested…"))
                    }
                    .layoutPriority(-1)
                }
            } else {
                Text("One list from all sections except Docker. You choose what goes.").foregroundStyle(.quiet)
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

    private var action: some View {
        Button("Clean Up Suggested…", systemImage: "sparkles") { cleanup.isConfirming = true }
            .mainButton()
            .pointerStyle(.link)
            .disabled(!cleanup.canStart(with: history))
    }
}

/// Everything that is suggested. What is marked goes after one click, so this is the confirmation too (FR-005).
struct CleanupSheet: View {
    let cleanup: Cleanup
    let history: HistoryModel

    var body: some View {
        let picked = cleanup.picked.flatMap(\.rows)
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Clean Up Suggested").font(.headline)
                Group {
                    if picked.isEmpty {
                        Text("Nothing selected")
                    } else {
                        ConfirmationText(chosen: picked)
                    }
                }
                .foregroundStyle(.quiet)
                .fixedSize(horizontal: false, vertical: true)
            }
            List {
                ForEach(cleanup.models, id: \.section) { model in
                    let groups = Dictionary(grouping: model.offered, by: CleaningModel.Group.init)
                    ForEach(CleaningModel.Group.allCases.filter { groups[$0] != nil }, id: \.self) { group in
                        GroupTitle(title: group.title)
                        ForEach(groups[group] ?? []) { row(of: $0, in: model) }
                            .environment(\.sectionTint, model.section.tab.tint)
                    }
                }
            }
            .sheetList()
            .frame(height: 340)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { cleanup.isConfirming = false }.pointerStyle(.link)
                // Not the default button: Return must not remove anything by accident.
                Button {
                    cleanup.isConfirming = false
                    cleanup.clean(with: history)
                } label: {
                    Label {
                        Text(picked.actionTitle)
                    } icon: {
                        Image(systemName: "trash")
                    }
                }
                .mainButton()
                .pointerStyle(.link)
                .disabled(picked.isEmpty || !cleanup.canStart(with: history))
            }
            .buttonBorderShape(.roundedRectangle(radius: 7))
            .controlSize(.large)
        }
        .padding(24)
        .frame(width: 600)
    }

    private func row(of finding: Finding, in model: CleaningModel) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle(
                isOn: Binding(get: { model.selected.contains(finding.id) }, set: { _ in model.toggle(finding) })
            ) { Text("Select \(finding.title)") }
            .toggleStyle(.check)
            .labelsHidden()
            .frame(height: 28)
            ConfirmationRow(
                finding: finding,
                note: finding.statusText,
                paths: (model.section == .development ? [] : finding.items.map(\.path))
                    + cleanup.leftovers(of: finding, in: model).flatMap(\.items).map(\.path),
                home: model.workspace.home
            )
        }
        .contentShape(.rect)
        .onTapGesture { model.toggle(finding) }
        .pointerStyle(.link)
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: Text("Select or Deselect")) { model.toggle(finding) }
    }
}
