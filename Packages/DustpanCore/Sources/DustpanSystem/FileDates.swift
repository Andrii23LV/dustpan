import CoreServices
import Foundation

/// When a file was added, opened and changed. Any of them may be unknown.
package struct FileDates: Sendable {
    package var added: Date?
    package var opened: Date?
    package var changed: Date?

    package init(added: Date? = nil, opened: Date? = nil, changed: Date? = nil) {
        self.added = added
        self.opened = opened
        self.changed = changed
    }

    package init(of path: String) {
        self.init(
            added: Self.added(of: path),
            opened: Self.lastUse(of: path),
            changed: (try? FileStatus(path: path))?.identity.modifiedAt
        )
    }

    /// When the file appeared in its folder.
    package static func added(of path: String) -> Date? {
        try? URL(filePath: path).resourceValues(forKeys: [.addedToDirectoryDateKey]).addedToDirectoryDate
    }

    /// The last time the user opened the file or started the app, as Spotlight remembers it.
    package static func lastUse(of path: String) -> Date? {
        guard let item = MDItemCreateWithURL(nil, URL(filePath: path) as CFURL) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }

    /// Where a browser got the file from.
    package static func sources(of path: String) -> [String] {
        let name = "com.apple.metadata:kMDItemWhereFroms"
        let size = getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
        guard size > 0, size < 1 << 20 else { return [] }
        var data = Data(count: size)
        let read = data.withUnsafeMutableBytes { getxattr(path, name, $0.baseAddress, size, 0, XATTR_NOFOLLOW) }
        guard read == size else { return [] }
        return (try? PropertyListDecoder().decode([String].self, from: data)) ?? []
    }
}
