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
}
