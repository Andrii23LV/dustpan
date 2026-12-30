import DustpanExecution
import DustpanModel
import DustpanSystem
import SwiftUI

struct OverviewView: View {
    let model: CleaningModel
    let files: CleaningModel
    let apps: CleaningModel
    let docker: DockerModel
    let history: HistoryModel
    @Binding var selection: AppSection
    @State private var disk = DiskSpace.current
    @State private var hasFullAccess = FullDiskAccess.isGranted

    var body: some View {
        VStack(spacing: 0) {
            SectionHeader(section: .overview) {
                if isScanning {
                    Button("Stop", systemImage: "stop.fill") {
                        for model in models { model.stop() }
                        docker.stop()
                    }
                    .pointerStyle(.link)
                } else {
                    if let date = model.scannedAt {
                        Text("Scanned \(date.relativeText)").font(.callout).foregroundStyle(.secondary)
                    }
                    Button(model.scannedAt == nil ? "Scan" : "Scan Again", systemImage: "arrow.clockwise") {
                        model.scan()
                    }
                    .pointerStyle(.link)
                    .disabled(models.contains(where: \.isBusy) || docker.isBusy)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    headline
                    if model.scannedAt != nil {
                        VStack(alignment: .leading, spacing: 8) {
                            Panel { categories }
                            if isScanning {
                                Text("You can review results before the scan finishes.")
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if !notChecked.isEmpty || !hasFullAccess {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Not checked").font(.headline)
                            Panel { unchecked }
                        }
                    }
                    if !history.operations.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("Recent actions").font(.headline)
                                Spacer()
                                Button("All history") { selection = .history }
                                    .buttonStyle(.plain)
                                    .foregroundStyle(Color(.symbolTint))
                                    .pointerStyle(.link)
                            }
                            Panel { recent }
                        }
                    }
                }
                .frame(maxWidth: 700)
                .padding(.horizontal, 20)
                .padding(.vertical, 20)
                .frame(maxWidth: .infinity)
            }
        }
        .onChange(of: models.contains(where: \.isBusy) || docker.isBusy) { disk = .current }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            disk = .current
            hasFullAccess = FullDiskAccess.isGranted
        }
    }

    // MARK: Parts

    private var models: [CleaningModel] { [model, files, apps] }
    private var isScanning: Bool { models.contains(where: \.isScanning) }
    private var removableSize: Int64 { models.reduce(docker.removableSize) { $0 + $1.removableSize } }

    private var headline: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Group {
                    if model.scannedAt == nil {
                        Text("Nothing checked yet")
                    } else if isScanning {
                        if removableSize > 0 {
                            Text("\(removableSize.aboutText) found so far")
                        } else {
                            Text("Scanning…")
                        }
                    } else {
                        Text("\(removableSize.aboutText) can be cleaned up")
                    }
                }
                .font(.title.weight(.semibold))
                .monospacedDigit()
                Spacer()
                if let disk {
                    Text("\(disk.available.sizeText) of \(disk.total.sizeText) available")
                        .foregroundStyle(.secondary).monospacedDigit()
                }
            }
            if let disk {
                DiskBar(disk: disk, removable: removableSize)
                if isScanning {
                    Text(models.lazy.compactMap(\.checking).first?.shortened(home: model.workspace.home) ?? "")
                        .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                } else if model.scannedAt != nil {
                    HStack(spacing: 16) {
                        legend(Color.accentColor, "Can be cleaned up")
                        legend(Color.secondary, "Other files")
                    }
                }
            }
            if models.contains(where: { !$0.isComplete && $0.scannedAt != nil }), !isScanning {
                Label("Scan stopped. Showing what was found so far.", systemImage: "exclamationmark.circle")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func legend(_ color: Color, _ title: LocalizedStringKey) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(title).font(.callout).foregroundStyle(.secondary)
        }
    }

    /// Largest first.
    @ViewBuilder private var categories: some View {
        let docker = Category(
            section: .docker,
            size: docker.removableSize,
            details: dockerDetails,
            isScanning: docker.isScanning
        )
        let all = ([docker] + zip([.development, .files, .apps], models).map(category)).sorted { $0.size > $1.size }
        ForEach(all, id: \.section) { category in
            Button {
                selection = category.section
            } label: {
                HStack(spacing: 12) {
                    SymbolIcon(name: category.section.symbol)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(category.section.title).fontWeight(.medium)
                        Text(category.details).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if category.isScanning { ProgressView().controlSize(.small) }
                    Text(category.size > 0 ? category.size.sizeText : "—").monospacedDigit()
                    Image(systemName: "chevron.right").foregroundStyle(.secondary).accessibilityHidden(true)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            if category.section != all.last?.section { Divider() }
        }
    }

    private struct Category {
        var section: AppSection
        var size: Int64
        var details: String
        var isScanning: Bool
    }

    private var dockerDetails: String {
        switch docker.state {
        case _ where docker.isScanning: return String(localized: "Checking…")
        case nil where docker.content == nil: return String(localized: "Nothing checked yet")
        case .notInstalled: return String(localized: "Docker isn't installed on this Mac")
        case .notRunning: return String(localized: "Docker Desktop isn't running")
        case .remote: return String(localized: "Docker is connected to another computer")
        case .unavailable: return String(localized: "Docker doesn't answer")
        case nil, .ready: break
        }
        let items = (docker.rows + docker.volumes).flatMap(\.items)
        func count(_ kind: DockerItem.Kind, _ text: (Int) -> LocalizedStringResource) -> String? {
            let count = items.count { $0.kind == kind }
            return count == 0 ? nil : String(localized: text(count))
        }
        let parts = [
            count(.image) { "\($0) images" }, count(.container) { "\($0) containers" },
            count(.volume) { "\($0) volumes" }, count(.buildCache) { _ in "Build cache" },
        ].compactMap(\.self)
        return parts.isEmpty ? String(localized: "Nothing to clean up here") : parts.joined(separator: ", ")
    }

    private func category(_ section: AppSection, _ model: CleaningModel) -> Category {
        Category(
            section: section,
            size: model.removableSize,
            details: details(of: model),
            isScanning: model.isScanning
        )
    }

    private func details(of model: CleaningModel) -> String {
        guard model.scannedAt != nil else { return String(localized: "Nothing checked yet") }
        let removable = model.removable
        let counts = CleaningModel.Group.allCases.compactMap { group -> String? in
            let count = removable.count { CleaningModel.Group($0) == group }
            return count == 0 ? nil : String(localized: group.countText(count))
        }
        guard counts.isEmpty else { return counts.joined(separator: ", ") }
        return model.isScanning ? String(localized: "Checking…") : String(localized: "Nothing to clean up here")
    }

    private var unreadable: [String] { models.flatMap(\.unreadable) }
    private var notChecked: ArraySlice<String> { unreadable.prefix(5) }

    @ViewBuilder private var unchecked: some View {
        if !hasFullAccess {
            HStack(spacing: 12) {
                SymbolIcon(name: "lock")
                VStack(alignment: .leading, spacing: 1) {
                    Text("Part of ~/Library").fontWeight(.medium)
                    Text("Without Full Disk Access, some caches and app leftovers can't be seen")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                GrantAccessButton()
            }
            if !notChecked.isEmpty { Divider() }
        }
        ForEach(notChecked, id: \.self) { path in
            HStack(spacing: 12) {
                SymbolIcon(name: "folder.badge.questionmark")
                VStack(alignment: .leading, spacing: 1) {
                    Text(path.shortened(home: model.workspace.home)).lineLimit(1).truncationMode(.middle)
                    Text("The folder is missing or can't be read").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
            }
            if path != notChecked.last { Divider() }
        }
        if unreadable.count > notChecked.count {
            Divider()
            Text("and \(unreadable.count - notChecked.count) more").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var recent: some View {
        let operations = history.operations.prefix(3)
        ForEach(operations) { operation in
            HStack(spacing: 12) {
                OperationIcon(operation: operation)
                Text(operation.title).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 12)
                Text(operation.startedAt.relativeText).foregroundStyle(.secondary).monospacedDigit()
            }
            if operation.id != operations.last?.id { Divider() }
        }
    }
}

struct GrantAccessButton: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button("Open System Settings", systemImage: "gear") {
            openURL(
                URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles")!
            )
        }
        .pointerStyle(.link)
    }
}

/// Rows on a common quiet background.
struct Panel<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quinary, in: .rect(cornerRadius: 10))
            .buttonBorderShape(.roundedRectangle(radius: 7))
    }
}

struct DiskSpace: Equatable {
    var total: Int64
    var available: Int64

    /// The numbers Finder shows.
    static var current: DiskSpace? {
        let values = try? URL(filePath: NSHomeDirectory()).resourceValues(
            forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        )
        guard let total = values?.volumeTotalCapacity, let available = values?.volumeAvailableCapacityForImportantUsage
        else { return nil }
        return DiskSpace(total: Int64(total), available: available)
    }
}

private struct DiskBar: View {
    let disk: DiskSpace
    let removable: Int64

    var body: some View {
        GeometryReader { geometry in
            let used = max(0, disk.total - disk.available)
            let removable = min(removable, used)
            let scale = geometry.size.width / CGFloat(max(1, disk.total))
            HStack(spacing: 0) {
                Rectangle().fill(.secondary).frame(width: CGFloat(used - removable) * scale)
                // At least visible, however big the disk is.
                Rectangle().fill(Color.accentColor).frame(
                    width: removable == 0 ? 0 : max(3, CGFloat(removable) * scale)
                )
            }
        }
        .frame(height: 6)
        .background(.quaternary)
        .clipShape(.rect(cornerRadius: 3))
        .accessibilityHidden(true)
    }
}
