import Foundation

public enum CloudFiles {
    /// Reading a file that exists only in iCloud fails instead of downloading it (SAFE-009). Call once at launch.
    @discardableResult
    public static func disableDownloads() -> Bool {
        setiopolicy_np(
            IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES,
            IOPOL_SCOPE_PROCESS,
            IOPOL_MATERIALIZE_DATALESS_FILES_OFF
        ) == 0
    }

    /// Asks macOS to bring the content of one file back. Only a button of the user does it (PRV-SAFE-003).
    /// The system downloads in its own process, so the ban above stays.
    public static func download(_ path: String) throws {
        try FileManager.default.startDownloadingUbiquitousItem(at: URL(filePath: path))
    }

    /// macOS keeps the error of an earlier attempt for a while.
    public static func hasDownloadError(_ path: String) -> Bool {
        // A new URL every time: the old one remembers its answers.
        let values = try? URL(filePath: path).resourceValues(forKeys: [.ubiquitousItemDownloadingErrorKey])
        return values?.ubiquitousItemDownloadingError != nil
    }

    /// Whether to tell the user that the file is still not here. Without a connection there may be no error at all.
    public static func isLate(after time: Duration, hasError: Bool) -> Bool { time > .seconds(hasError ? 3 : 30) }
}
