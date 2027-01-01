import DustpanModel
import SwiftUI

/// The same widths in the header and in every row.
struct Columns<First: View, Second: View, Third: View, Size: View>: View {
    /// The panel with details says the same.
    var hidesThird = false
    @ViewBuilder let first: First
    @ViewBuilder let second: Second
    @ViewBuilder let third: Third
    @ViewBuilder let size: Size

    var body: some View {
        HStack(spacing: 12) {
            first.frame(maxWidth: .infinity, alignment: .leading)
            second.frame(width: 190, alignment: .leading)
            if !hidesThird { third.frame(width: 200, alignment: .leading) }
            size.frame(width: 80, alignment: .trailing)
        }
    }
}

extension View {
    /// A list on the background of the window.
    func plainList() -> some View {
        listStyle(.inset).scrollContentBackground(.hidden)
    }

    /// The content of a row starts under the title of the section and ends under its controls.
    func tableRow(isSelected: Bool = false) -> some View {
        listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4))
            .listRowBackground(isSelected ? SelectedRow() : nil)
    }
}

/// The names of the columns. Above the list and not in it, so rows never go under them.
struct TableHeader<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .font(.callout)
            .foregroundStyle(.quiet)
            .padding(.horizontal, 20)
            .padding(.vertical, 6)
            .overlay(alignment: .bottom) { Divider().padding(.horizontal, 20) }
    }
}

/// The name of a group inside a list.
struct GroupTitle: View {
    let title: LocalizedStringResource
    var note: LocalizedStringResource?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            if let note { Text(note).font(.callout).foregroundStyle(.quiet) }
        }
        .padding(.top, 10)
        .padding(.bottom, 2)
        .tableRow()
        .listRowSeparator(.hidden)
        .selectionDisabled()
    }
}

/// Instead of an empty list.
struct NothingFound: View {
    let model: CleaningModel
    let section: AppSection
    let scan: () -> Void

    var body: some View {
        Group {
            if model.isScanning {
                ProgressView("Scanning…")
            } else {
                ContentUnavailableView {
                    Label(
                        model.scannedAt == nil ? "Nothing checked yet" : "Nothing to clean up here",
                        systemImage: section.symbol
                    )
                } actions: {
                    Button("Scan", systemImage: "arrow.clockwise", action: scan).pointerStyle(.link)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Name, icon and checkbox of one finding, with the reason when it could not be moved.
struct FindingName: View {
    let finding: Finding
    let model: CleaningModel
    var note: LocalizedStringResource?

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
                    } else if let note {
                        Text(note).foregroundStyle(.quiet)
                    }
                }
                .font(.callout).lineLimit(2)
            }
        }
    }
}

/// The icon the app itself has. Decorative: its name is next to it.
struct AppIcon: View {
    let path: String

    var body: some View {
        Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().accessibilityHidden(true)
    }
}
