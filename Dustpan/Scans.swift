import SwiftUI

/// Starts the scans: everything at once (`Cmd+R`), or one section, which leaves the others alone.
struct Scans {
    let development: CleaningModel
    let files: CleaningModel
    let apps: CleaningModel
    let docker: DockerModel
    let sorting: SortingModel

    func all() {
        for section in [AppSection.development, .docker, .files, .apps] { only(section) }
    }

    func only(_ section: AppSection) {
        switch section {
        case .development: development.scan()
        case .docker: docker.scan()
        case .apps: apps.scan()
        case .files:
            files.scan()
            sorting.plan()
        case .overview, .history: all()
        }
    }

    /// The list that Edit › Find searches. Without one it opens the history.
    func searched(in section: AppSection) -> (any Searchable)? {
        switch section {
        case .development: development
        case .files: sorting.isShown ? nil : files
        case .apps: apps
        case .docker: docker.hasList ? docker : nil
        case .overview, .history: nil
        }
    }

    /// When each section was scanned. Docker that is off shows nothing, so it has no date either.
    private var dates: [AppSection: Date] {
        [
            .development: development.scannedAt, .files: files.scannedAt, .apps: apps.scannedAt,
            .docker: docker.content == nil ? nil : docker.scannedAt,
        ].compactMapValues(\.self)
    }

    var oldest: Date? { dates.values.min() }

    /// Empty after one scan of everything: one date is enough then.
    var differentDates: [AppSection: Date] {
        guard let first = dates.values.min(), let last = dates.values.max(), last.timeIntervalSince(first) > 60
        else { return [:] }
        return dates
    }
}

/// In the header of a section: when it was scanned, and a scan of only this section.
struct SectionScanControls: View {
    /// Also without a date: Docker may have been off.
    let wasScanned: Bool
    let scannedAt: Date?
    let isScanning: Bool
    let isBusy: Bool
    let scan: () -> Void
    let stop: () -> Void

    var body: some View {
        if isScanning {
            ProgressView().controlSize(.small)
            Button("Stop", systemImage: "stop.fill", action: stop).pointerStyle(.link)
        } else if let scannedAt {
            let date = scannedAt.relativeText
            let text = Text("Scanned \(date)").font(.callout).foregroundStyle(.quiet)
            // In a small window the words of the button go first: the date says how far to trust the list.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    text
                    button.labelStyle(.titleAndIcon)
                }
                HStack(spacing: 10) {
                    text
                    button.labelStyle(.iconOnly).tip(String(localized: "Scan This Section"))
                }
                button.labelStyle(.iconOnly).tip(String(localized: "Scanned \(date)"))
            }
            .lineLimit(1)
        } else if wasScanned {
            button
        }
    }

    private var button: some View {
        Button("Scan This Section", systemImage: "arrow.clockwise", action: scan)
            .pointerStyle(.link)
            .disabled(isBusy)
    }
}

extension SectionScanControls {
    init(_ model: CleaningModel, scan: @escaping () -> Void) {
        self.init(
            wasScanned: model.scannedAt != nil,
            scannedAt: model.scannedAt,
            isScanning: model.isScanning,
            isBusy: model.isBusy,
            scan: scan,
            stop: model.stop
        )
    }
}
