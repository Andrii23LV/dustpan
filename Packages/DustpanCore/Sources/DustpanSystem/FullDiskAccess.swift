import Foundation

public enum FullDiskAccess {
    /// The system database: the one in the home folder is missing on macOS 27.
    static let protectedFile = "/Library/Application Support/com.apple.TCC/TCC.db"

    /// macOS has no API for this. The privacy database opens only with Full Disk Access.
    public static var isGranted: Bool {
        let descriptor = open(protectedFile, O_RDONLY)
        guard descriptor >= 0 else { return false }
        close(descriptor)
        return true
    }
}
