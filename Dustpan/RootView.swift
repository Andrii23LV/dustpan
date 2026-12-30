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
            Text(section.title)
        } icon: {
            Image(systemName: section.symbol)
        }
        .tag(section)
    }
}
