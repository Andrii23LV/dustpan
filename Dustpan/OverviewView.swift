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
    let space: SpaceModel
    let scans: Scans
    @Binding var selection: AppSection
    @State private var disk = DiskSpace.current
    @State private var hasFullAccess = FullDiskAccess.isGranted
    /// The first moment is the start of the movement.
    @State private var isShown = false
    /// What the bar and the lanes show. Waits for the section to be on the screen, so a cleanup elsewhere is seen here.
    @State private var drawn = Drawn()
    @Environment(\.isSectionShown) private var isSectionShown
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    private struct Drawn: Equatable {
        var sizes: [AppSection: Int64] = [:]
        var specks: [AppSection: [Speck]] = [:]
    }

    var body: some View {
        Group {
            if space.isShown { SpaceView(model: space, home: model.workspace.home) } else { overview }
        }
        // Here and not in the overview: both may change while the map is open.
        .onChange(of: isBusy) { disk = .current }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            disk = .current
            hasFullAccess = FullDiskAccess.isGranted
        }
    }

    private var overview: some View {
        VStack(spacing: 0) {
            SectionHeader(section: .overview) {
                if isScanning {
                    Text("You can review results before the scan finishes").font(.callout).foregroundStyle(.quiet)
                    Button("Stop", systemImage: "stop.fill") {
                        for model in models { model.stop() }
                        docker.stop()
                    }
                    .pointerStyle(.link)
                } else if let date = scans.oldest {
                    Group {
                        if scans.differentDates.isEmpty {
                            Text("Scanned \(date.relativeText)")
                        } else {
                            Text("Oldest results: \(date.relativeText)")
                        }
                    }
                    .font(.callout).foregroundStyle(.quiet)
                    Button("Scan Again", systemImage: "arrow.clockwise") { scans.all() }
                        .pointerStyle(.link)
                        .disabled(isBusy)
                }
            }
            // Reaches the bottom of the window when it fits, scrolls when it does not.
            ViewThatFits(in: .vertical) {
                content.frame(maxHeight: .infinity, alignment: .top)
                ScrollView { content }
            }
        }
        .animation(reducesMotion ? nil : .slow, value: isShown)
        .animation(reducesMotion ? nil : .slow, value: shares)
        .animation(reducesMotion ? nil : .slow, value: isScanning)
        .animation(reducesMotion ? nil : .slow.delay(0.15), value: drawn)
        .onAppear { isShown = true }
        .onChange(of: current, initial: true) { if isSectionShown { drawn = current } }
        .onChange(of: isSectionShown) { if isSectionShown { drawn = current } }
    }

    // MARK: Parts

    private var content: some View {
        VStack(alignment: .leading, spacing: 20) {
            if !hasResults { start } else { headline.entrance(0, isShown) }
            HStack(alignment: .top, spacing: 20) {
                if hasResults {
                    column(
                        "What can be cleaned up",
                        note: drawn.specks.isEmpty ? nil : "Farther right: there for longer"
                    ) { Panel(fills: true, spacing: 4) { categories } }
                    .entrance(1, isShown)
                }
                if hasSide { side.frame(width: hasResults ? 300 : 420).entrance(2, isShown) }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(20)
    }

    private var models: [CleaningModel] { [model, files, apps] }
    private var hasResults: Bool { scans.oldest != nil }
    private var isScanning: Bool { models.contains(where: \.isScanning) }
    private var isBusy: Bool { models.contains(where: \.isBusy) || docker.isWorking }
    private var removableSize: Int64 { models.reduce(docker.removableSize) { $0 + $1.removableSize } }

    /// What the bar, the rows and the number move by.
    private var shares: [Int64] { [docker.removableSize] + models.map(\.removableSize) }
    private var current: Drawn {
        var drawn = Drawn(sizes: [.docker: docker.removableSize])
        for (section, model) in zip([AppSection.development, .files, .apps], models) {
            drawn.sizes[section] = model.removableSize
        }
        // While things are still coming, every new one would move all the others.
        guard !isScanning, !docker.isScanning else { return drawn }
        drawn.specks[.docker] = docker.specks()
        for (section, model) in zip([AppSection.development, .files, .apps], models) {
            drawn.specks[section] = model.specks
        }
        return drawn
    }
    /// The order of the tabs: next to each other these colors are told apart best.
    private var parts: [(section: AppSection, size: Int64)] {
        [.docker, .development, .apps, .files].map { ($0, drawn.sizes[$0] ?? 0) }
    }
    private var hasSide: Bool { !notChecked.isEmpty || !hasFullAccess || !history.operations.isEmpty }

    private func column(
        _ title: LocalizedStringKey,
        note: LocalizedStringKey? = nil,
        @ViewBuilder content: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 12)
                if let note { Text(note).font(.callout).foregroundStyle(.quiet).accessibilityHidden(true) }
            }
            content()
        }
    }

    private var side: some View {
        VStack(alignment: .leading, spacing: 20) {
            if !notChecked.isEmpty || !hasFullAccess { column("Not checked") { Panel { unchecked } } }
            if !history.operations.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Recent actions").font(.headline).accessibilityAddTraits(.isHeader)
                        Spacer()
                        Button("All history") { selection = .history }
                            .buttonStyle(.plain)
                            .foregroundStyle(.symbol)
                            .pointerStyle(.link)
                    }
                    Panel(fills: hasResults) { recent }
                }
            }
        }
    }

    /// Before the first scan there is one thing to do.
    private var start: some View {
        VStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96).accessibilityHidden(
                true
            )
            Text("Nothing checked yet").font(.title.weight(.semibold))
            Text(
                "Dustpan finds what you no longer need and explains why. Nothing is removed without your confirmation."
            )
            .foregroundStyle(.quiet).multilineTextAlignment(.center).frame(maxWidth: 380)
            Button {
                scans.all()
            } label: {
                Label("Scan", systemImage: "magnifyingglass").padding(.horizontal, 12)
            }
            .buttonStyle(.borderedProminent)
            .disabled(isBusy)
            .controlSize(.extraLarge)
            .buttonBorderShape(.roundedRectangle(radius: 9))
            .pointerStyle(.link)
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
        .entrance(0, isShown)
    }

    private var headline: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .lastTextBaseline) {
                HStack(spacing: 12) {
                    AppLogo(size: 72)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(isScanning ? "Found so far" : "Can be cleaned up").font(.title3).foregroundStyle(.quiet)
                        Text(removableSize.aboutText)
                            .font(.system(size: 40, weight: .bold))
                            .monospacedDigit()
                            .contentTransition(.identity)
                    }
                }
                .accessibilityElement(children: .combine)
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    FreedText(history: history)
                    if let disk { Text("\(disk.available.sizeText) of \(disk.total.sizeText) available") }
                }
                .foregroundStyle(.quiet).monospacedDigit()
            }
            if let disk {
                DiskBar(disk: disk, parts: parts.map { ($0.section, isShown ? $0.size : 0) })
                if isScanning {
                    ScanningBar(models: models, home: model.workspace.home)
                } else {
                    HStack(spacing: 16) {
                        ForEach(parts.filter { $0.size > 0 }, id: \.section) {
                            legend($0.section.color, $0.section.title)
                        }
                        legend(.secondary, "Other files")
                        Spacer(minLength: 0)
                        Button("Where the space goes", systemImage: "chart.bar.xaxis") { space.isShown = true }
                            .buttonBorderShape(.roundedRectangle(radius: 7))
                            .foregroundStyle(.primary)
                            .pointerStyle(.link)
                    }
                    .font(.callout)
                    .foregroundStyle(.quiet)
                }
            }
            if !isScanning, models.contains(where: \.isEarlierResult) {
                Label("Scan stopped. Showing the earlier results.", systemImage: "exclamationmark.circle")
                    .foregroundStyle(.quiet)
            }
            if !isScanning, models.contains(where: { !$0.isComplete && $0.scannedAt != nil }) {
                Label("Scan stopped. Showing what was found so far.", systemImage: "exclamationmark.circle")
                    .foregroundStyle(.quiet)
            }
        }
    }

    private func legend(_ color: Color, _ title: LocalizedStringResource) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(title)
        }
    }

    /// Largest first.
    private var all: [Category] {
        let docker = Category(
            section: .docker,
            size: docker.removableSize,
            details: dockerDetails,
            isScanning: docker.isScanning
        )
        return ([docker] + zip([.development, .files, .apps], models).map(category)).sorted { $0.size > $1.size }
    }

    @ViewBuilder private var categories: some View {
        let all = all
        let dates = scans.differentDates
        let largest = max(1, all[0].size)
        ForEach(all, id: \.section) { category in
            CategoryRow(
                category: category,
                share: isShown ? Double(category.size) / Double(largest) : 0,
                specks: isShown ? drawn.specks[category.section] : nil,
                date: dates[category.section]
            ) { selection = category.section }
            if category.section != all.last?.section { Divider() }
        }
        if !drawn.specks.isEmpty {
            DustAxis().padding(.leading, CategoryRow.leading).padding(.trailing, CategoryRow.trailing)
        }
    }

    fileprivate struct Category {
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
            HStack(alignment: .top, spacing: 12) {
                SymbolIcon(name: "lock")
                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Part of ~/Library").fontWeight(.medium)
                        Text("Without Full Disk Access, some caches and app leftovers can't be seen")
                            .font(.callout).foregroundStyle(.quiet)
                    }
                    GrantAccessButton()
                }
            }
            if !notChecked.isEmpty { Divider() }
        }
        ForEach(notChecked, id: \.self) { path in
            HStack(spacing: 12) {
                SymbolIcon(name: "folder.badge.questionmark")
                VStack(alignment: .leading, spacing: 2) {
                    Text(path.shortened(home: model.workspace.home)).lineLimit(1).truncationMode(.middle)
                    Text("The folder is missing or can't be read").font(.callout).foregroundStyle(.quiet)
                }
                Spacer()
            }
            if path != notChecked.last { Divider() }
        }
        if unreadable.count > notChecked.count {
            Divider()
            Text("and \(unreadable.count - notChecked.count) more").foregroundStyle(.quiet)
        }
    }

    @ViewBuilder private var recent: some View {
        let operations = history.operations.prefix(5)
        ForEach(operations) { operation in
            HStack(spacing: 12) {
                OperationIcon(operation: operation)
                VStack(alignment: .leading, spacing: 2) {
                    Text(operation.title).lineLimit(1).truncationMode(.middle)
                    Text(operation.startedAt.relativeText).font(.callout).foregroundStyle(.quiet).monospacedDigit()
                }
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
    /// Takes all the height it is offered.
    var fills = false
    var spacing: CGFloat = 10
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) { content }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: fills ? .infinity : nil, alignment: .topLeading)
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
    let parts: [(section: AppSection, size: Int64)]

    var body: some View {
        GeometryReader { geometry in
            let used = max(0, disk.total - disk.available)
            let removable = parts.reduce(0) { $0 + $1.size }
            let scale =
                geometry.size.width / CGFloat(max(1, disk.total)) * min(1, CGFloat(used) / CGFloat(max(1, removable)))
            HStack(spacing: 1) {
                Rectangle().fill(.secondary)
                    .frame(width: CGFloat(max(0, used - removable)) * geometry.size.width / CGFloat(max(1, disk.total)))
                ForEach(parts, id: \.section) { part in
                    // At least visible, however big the disk is.
                    Rectangle().fill(part.section.color.gradient)
                        .frame(width: part.size == 0 ? 0 : max(3, CGFloat(part.size) * scale))
                }
            }
        }
        .frame(height: 14)
        .background(.quaternary)
        .clipShape(.rect(cornerRadius: 7))
        .accessibilityHidden(true)
    }
}

/// How far the scan is. Its own view, so that a new path does not draw the whole section again.
struct ScanningBar: View {
    let models: [CleaningModel]
    let home: String
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    var body: some View {
        let fraction = Self.fraction(of: models[0])
        VStack(alignment: .leading, spacing: 6) {
            Group {
                if let fraction { ProgressView(value: fraction) } else { ProgressView().progressViewStyle(.linear) }
            }
            .animation(reducesMotion ? nil : .slow, value: fraction)
            .accessibilityLabel("Scanning…")
            HStack(spacing: 16) {
                Text(models.lazy.compactMap(\.checking).first?.shortened(home: home) ?? "")
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 12)
                if let fraction {
                    Text(fraction.formatted(.percent.precision(.fractionLength(0)))).fontWeight(.semibold)
                }
            }
            .font(.callout).foregroundStyle(.quiet).monospacedDigit()
        }
    }

    /// - Returns: `nil` when only the other sections are still busy: nobody knows how much they have left.
    static func fraction(of development: CleaningModel) -> Double? {
        development.isScanning ? development.scanProgress : nil
    }
}

private struct CategoryRow: View {
    let category: OverviewView.Category
    let share: Double
    /// `nil` during a scan: then the bar shows the share.
    let specks: [Speck]?
    /// Only when the sections were scanned at different times.
    let date: Date?
    let open: () -> Void
    /// From the edges of the row to its lane.
    static let leading: CGFloat = 8 + 38 + 12
    static let trailing: CGFloat = 12 + 10 + 8
    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    var body: some View {
        let color = category.section.color
        Button(action: open) {
            HStack(spacing: 12) {
                Image(systemName: category.section.symbol)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(category.section.tint)
                    .frame(width: 38, height: 38)
                    .background(color.opacity(0.2), in: .rect(cornerRadius: 10))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: specks == nil ? 6 : 2) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(category.section.title).font(.title3.weight(.medium))
                        Spacer(minLength: 12)
                        if category.isScanning { ProgressView().controlSize(.mini) }
                        Text(category.size > 0 ? category.size.sizeText : "—")
                            .font(.title3.weight(.medium))
                            .monospacedDigit()
                            .contentTransition(.identity)
                    }
                    if let specks {
                        DustLane(specks: specks, color: color)
                    } else {
                        ShareBar(share: share, color: color)
                    }
                    HStack(spacing: 12) {
                        Text(category.details).truncationMode(.tail)
                        Spacer(minLength: 0)
                        if let date { Text(date.relativeText).fixedSize() }
                    }
                    .font(.callout).foregroundStyle(.quiet).lineLimit(1)
                    .transaction { $0.animation = nil }
                }
                Image(systemName: "chevron.right")
                    .foregroundStyle(.quiet)
                    .frame(width: 10)
                    .offset(x: isHovered && !reducesMotion ? 3 : 0)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 8)
            .frame(maxHeight: .infinity)
            .frame(minHeight: specks == nil ? 60 : 78)
            .background(isHovered ? AnyShapeStyle(.quinary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 8))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .onHover { isHovered = $0 }
        .animation(reducesMotion ? nil : .quick, value: isHovered)
        // Moves as one piece when the order changes.
        .geometryGroup()
    }
}

/// What was really freed (FR-513). Its own view, so that a scan does not add the history up again.
private struct FreedText: View {
    let history: HistoryModel
    @AppStorage(HistoryRetention.key) private var keepingDays = HistoryRetention.standard

    var body: some View {
        if let freed = history.freed(keepingDays: keepingDays) {
            let size = freed.size.sizeText
            Group {
                if freed.days == 30 {
                    Text("\(size) freed in the last 30 days")
                } else {
                    Text("\(size) freed in the last 3 months")
                }
            }
            .tip(
                String(
                    localized:
                        "Only what was deleted for good. What is in the Trash doesn't count, and an unknown size isn't added."
                )
            )
        }
    }
}

extension View {
    /// Parts of the screen come one after another. Without the movement they are just there.
    fileprivate func entrance(_ index: Int, _ isShown: Bool) -> some View {
        modifier(Entrance(index: index, isShown: isShown))
    }
}

private struct Entrance: ViewModifier {
    let index: Int
    let isShown: Bool
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    func body(content: Content) -> some View {
        content
            .opacity(isShown || reducesMotion ? 1 : 0)
            .offset(y: isShown || reducesMotion ? 0 : 12)
            .animation(reducesMotion ? nil : .slow.delay(Double(index) * 0.08), value: isShown)
    }
}
