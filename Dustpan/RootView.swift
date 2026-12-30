import SwiftUI

struct RootView: View {
    @Binding var selection: AppSection

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section { row(.overview) }
                Section { ForEach([AppSection.docker, .development, .apps, .files]) { row($0) } }
                Section { row(.history) }
            }
            .scrollContentBackground(.hidden)
            .background { SidebarGlass() }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 280)
        } detail: {
            ContentUnavailableView {
                Label {
                    Text(selection == .history ? "Your actions will appear here" : "Nothing checked yet")
                } icon: {
                    Image(systemName: selection.symbol)
                }
            }
            .navigationTitle(Text(selection.title))
        }
        .frame(minWidth: 900, minHeight: 560)
    }

    private func row(_ section: AppSection) -> some View {
        Label {
            // The system makes the selected row bold.
            Text(section.title).fontWeight(.regular)
        } icon: {
            Image(systemName: section.symbol)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .pointerStyle(.link)
        .tag(section)
    }
}
