import SwiftUI

struct RootView: View {
    @Binding var selection: AppSection
    @Bindable var history: HistoryModel
    @AppStorage(HistoryRetention.key) private var keepingDays = HistoryRetention.standard
    @Environment(\.undoManager) private var undoManager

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
            VStack(spacing: 0) {
                StatusBanners(history: history)
                if selection == .history {
                    HistoryView(model: history)
                } else {
                    ContentUnavailableView("Nothing checked yet", systemImage: selection.symbol)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background { Backdrop() }
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            .navigationTitle(Text(selection.title))
        }
        .frame(minWidth: 900, minHeight: 560)
        .sheet(item: $history.conflict) { ConflictSheet(conflict: $0, model: history) }
        .task {
            await history.load(keepingDays: keepingDays)
            #if DEBUG
                if AppMode.isDemo { await history.fillWithDemo() }
            #endif
        }
        // The user may have emptied the Trash meanwhile.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await history.load() }
        }
        .onChange(of: undoManager, initial: true) { history.undoManager = undoManager }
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
