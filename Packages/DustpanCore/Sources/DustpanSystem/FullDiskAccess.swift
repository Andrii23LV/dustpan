import Foundation

public enum FullDiskAccess {
    /// macOS has no API for this. The privacy database opens only with Full Disk Access.
    public static var isGranted: Bool {
        let database = URL.homeDirectory.appending(path: "Library/Application Support/com.apple.TCC/TCC.db")
        let descriptor = open(database.path, O_RDONLY)
        guard descriptor >= 0 else { return false }
        close(descriptor)
        return true
    }
}
