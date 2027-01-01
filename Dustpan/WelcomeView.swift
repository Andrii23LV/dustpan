import DustpanSystem
import SwiftUI

/// The first launch: what will be checked and what never is (FR-603, FR-606).
struct WelcomeView: View {
    let model: CleaningModel
    let scan: () -> Void
    @State private var folders: [String]

    init(model: CleaningModel, scan: @escaping () -> Void) {
        self.model = model
        self.scan = scan
        _folders = State(initialValue: Preferences.suggestedFolders(home: model.workspace.home))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable().frame(width: 72, height: 72).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text("What Dustpan can check").font(.largeTitle.weight(.semibold))
                    Text("Dustpan only finds and suggests. Nothing is deleted or moved until you confirm.")
                        .foregroundStyle(.quiet)
                }
                Panel {
                    FolderList(title: "Project folders", symbol: "folder", paths: $folders, home: model.workspace.home)
                    Divider()
                    HStack(spacing: 12) {
                        SymbolIcon(name: "externaldrive")
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Full Disk Access").fontWeight(.medium)
                            Text("Optional. Needed to see all caches and app leftovers.")
                                .font(.callout).foregroundStyle(.quiet)
                        }
                        Spacer()
                        if FullDiskAccess.isGranted {
                            Label("Granted", systemImage: "checkmark.circle").foregroundStyle(.quiet)
                        } else {
                            GrantAccessButton()
                        }
                    }
                    Divider()
                    HStack(spacing: 12) {
                        SymbolIcon(name: "hand.raised")
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Never checked").fontWeight(.medium)
                            Text("Passwords, SSH keys, mail, messages, Photos and Music libraries")
                                .font(.callout).foregroundStyle(.quiet)
                        }
                    }
                }
                HStack {
                    Spacer()
                    Button("Start Scan", systemImage: "magnifyingglass") {
                        model.preferences.projectFolders = folders
                        scan()
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.roundedRectangle(radius: 7))
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .pointerStyle(.link)
                }
            }
            .frame(maxWidth: 520)
            .padding(32)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center)
    }
}

/// Folders with buttons to add and to remove them. For the first screen and the settings.
struct FolderList: View {
    let title: LocalizedStringKey
    let symbol: String
    @Binding var paths: [String]
    let home: String
    @State private var isAdding = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                SymbolIcon(name: symbol)
                Text(title).fontWeight(.medium)
                Spacer()
                Button("Add…", systemImage: "plus") { isAdding = true }.pointerStyle(.link)
            }
            if paths.isEmpty { Text("None").foregroundStyle(.quiet).padding(.leading, 36) }
            ForEach(paths, id: \.self) { path in
                HStack {
                    Text(path.shortened(home: home)).lineLimit(1).truncationMode(.middle).help(path.escaped)
                    Spacer()
                    Button("Remove \(path.shortened(home: home))", systemImage: "minus.circle") {
                        paths.removeAll { $0 == path }
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .pointerStyle(.link)
                }
                .padding(.leading, 36)
            }
        }
        .fileImporter(isPresented: $isAdding, allowedContentTypes: [.folder], allowsMultipleSelection: true) { result in
            guard let urls = try? result.get() else { return }
            paths += urls.map(\.path).filter { !paths.contains($0) }
        }
    }
}
