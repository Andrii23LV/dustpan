import DustpanExecution
import DustpanModel
import SwiftUI

struct AppsView: View {
    @Bindable var model: CleaningModel
    let history: HistoryModel
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    var body: some View {
        VStack(spacing: 0) {
            SectionHeader(section: .apps, note: model.stopNote) {
                TextField("Search", text: $model.search, prompt: Text("App name"))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 180)
                SectionScanControls(model) { model.scan() }
            }
            if model.rows.isEmpty, model.summary == nil {
                NothingFound(model: model, section: .apps) { model.scan() }
            } else {
                HStack(spacing: 0) {
                    list
                    if model.showsDetails {
                        Divider()
                        AppDetails(model: model).frame(width: DetailsHeader.width)
                    }
                }
            }
            CleaningBar(model: model, history: history)
        }
        .sheet(isPresented: $model.isConfirming) { ConfirmationSheet(model: model, history: history) }
    }

    private var list: some View {
        VStack(spacing: 0) {
            TableHeader {
                AppColumns {
                    Text("App")
                } launch: {
                    Text("Last launch")
                } size: {
                    Text("Size")
                } leftovers: {
                    Text("Leftovers")
                }
            }
            rows
        }
    }

    private var rows: some View {
        List(selection: $model.focused) {
            group(.apps, "Not launched for over \(model.preferences.thresholds.files) days")
            group(
                .unknownApps,
                "Last launch unknown",
                note: "macOS has no date for these. That doesn't mean you don't need them."
            )
            // Only those that could not be moved after their app.
            group(.leftovers, "Leftovers")
        }
        .plainList()
        .overlay {
            if !model.search.isEmpty, model.shownRows.isEmpty {
                ContentUnavailableView.search(text: model.search)
            }
        }
        .animation(reducesMotion ? nil : .standard, value: model.rows.map(\.id))
        .previewKeys(model)
    }

    @ViewBuilder private func group(
        _ group: CleaningModel.Group,
        _ title: LocalizedStringResource,
        note: LocalizedStringResource? = nil
    ) -> some View {
        let rows = model.rows(of: group)
        if !rows.isEmpty {
            GroupTitle(title: title, note: note)
            ForEach(rows) { finding in
                AppColumns {
                    FindingName(finding: finding, model: model)
                } launch: {
                    Text(finding.launchText)
                } size: {
                    Text(finding.size.sizeText)
                } leftovers: {
                    let size = model.leftovers(of: finding).totalSize
                    Text(size > 0 ? size.sizeText : "—")
                }
                .monospacedDigit()
                .padding(.vertical, 4)
                .tableRow(isSelected: model.focused == finding.id)
                .accessibilityElement(children: .combine)
                .accessibilityAction(named: Text("Select or Deselect")) { model.toggle(finding) }
                .contextMenu { FindingActions(finding: finding, model: model) }
            }
        }
    }
}

private struct AppColumns<Name: View, Launch: View, Size: View, Leftovers: View>: View {
    @ViewBuilder let name: Name
    @ViewBuilder let launch: Launch
    @ViewBuilder let size: Size
    @ViewBuilder let leftovers: Leftovers

    var body: some View {
        HStack(spacing: 12) {
            name.frame(maxWidth: .infinity, alignment: .leading)
            launch.frame(width: 130, alignment: .leading)
            size.frame(width: 80, alignment: .trailing)
            leftovers.frame(width: 80, alignment: .trailing)
        }
    }
}

extension Finding {
    fileprivate var launchText: LocalizedStringResource {
        switch reason {
        case .notLaunched(let days): "\(days) days ago"
        case .launchUnknown: "Unknown"
        default: "—"
        }
    }
}

private struct AppDetails: View {
    let model: CleaningModel

    var body: some View {
        ScrollView {
            if let finding = model.focusedFinding {
                VStack(alignment: .leading, spacing: 16) {
                    DetailsHeader(finding: finding, model: model) { model.scan() }
                    Divider()
                    fact("Where", "\(finding.id.shortened(home: model.workspace.home))")
                    if let failure = model.failures[finding.id] {
                        fact("What happened", failure.problem?.text ?? "Dustpan can't tell whether it was moved")
                        if failure.problem == .noPermission {
                            fact(
                                "What to do",
                                "Move it to the Trash in Finder: it will ask for an administrator password"
                            )
                        } else if let problem = failure.problem {
                            fact("What to do", problem.advice)
                        }
                    } else if !finding.canBeRemoved {
                        ForEach(finding.facts.prefix(2)) { fact in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(fact.title).font(.callout).foregroundStyle(.quiet)
                                Text(fact.value)
                            }
                        }
                    }
                    leftovers(of: finding)
                    if let cask = finding.app?.cask?.shellQuoted { homebrew(cask) }
                }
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

    private func fact(_ title: LocalizedStringResource, _ value: LocalizedStringResource) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.callout).foregroundStyle(.quiet)
            Text(value)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func leftovers(of app: Finding) -> some View {
        let leftovers = model.leftovers(of: app)
        if !leftovers.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Leftovers in ~/Library").fontWeight(.medium)
                Panel {
                    ForEach(leftovers) { leftover in
                        HStack {
                            Toggle(
                                isOn: Binding(
                                    get: { model.selected.contains(leftover.id) },
                                    set: { _ in model.toggle(leftover) }
                                )
                            ) { Text(leftover.name.escaped) }
                            .toggleStyle(.check)
                            .pointerStyle(.link)
                            .disabled(!app.canBeRemoved || model.isBusy)
                            .tip(leftover.id.shortened(home: model.workspace.home))
                            Spacer(minLength: 8)
                            Text(leftover.size.sizeText).monospacedDigit().foregroundStyle(.quiet)
                        }
                    }
                }
                Text("They may contain your settings, so they aren't selected")
                    .font(.callout).foregroundStyle(.quiet)
            }
        }
    }

    /// FR-405
    private func homebrew(_ cask: String) -> some View {
        let command = "brew uninstall --cask " + cask
        return VStack(alignment: .leading, spacing: 6) {
            Text("Installed with Homebrew").fontWeight(.medium)
            Text("Homebrew will still think it is installed. It is better to remove it with this command:")
                .font(.callout).foregroundStyle(.quiet)
            HStack(alignment: .top) {
                Text(verbatim: command).font(.callout.monospaced()).textSelection(.enabled)
                Spacer(minLength: 4)
                Button("Copy Command", systemImage: "document.on.document") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(command, forType: .string)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .pointerStyle(.link)
            }
            .padding(10)
            .background(.quinary, in: .rect(cornerRadius: 7))
        }
    }
}
