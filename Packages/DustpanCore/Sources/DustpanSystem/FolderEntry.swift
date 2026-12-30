import DustpanModel
import Foundation

/// One object as `getattrlistbulk` and `getattrlist` report it.
public struct FolderEntry: Sendable {
    public enum Kind: Sendable { case file, folder, symlink, other }

    public var name = ""
    public var kind = Kind.other
    public var modifiedAt: Date?
    public var fileID: UInt64 = 0
    public var linkCount = 1
    public var size: Int64 = 0
    /// Bytes that no other file shares.
    public var privateSize: Int64 = 0
    public var isCloudOnly = false
    public var isUnreadable = false

    static var attributes: attrlist {
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.commonattr =
            attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_ERROR) | attrgroup_t(ATTR_CMN_NAME)
            | attrgroup_t(ATTR_CMN_OBJTYPE) | attrgroup_t(ATTR_CMN_MODTIME) | attrgroup_t(ATTR_CMN_FLAGS)
            | attrgroup_t(ATTR_CMN_FILEID)
        list.fileattr = attrgroup_t(ATTR_FILE_LINKCOUNT) | attrgroup_t(ATTR_FILE_ALLOCSIZE)
        list.forkattr = attrgroup_t(ATTR_CMNEXT_PRIVATESIZE)
        return list
    }

    init() {}

    /// Reads one record. Attributes come in a fixed order, and only those listed in the returned set are present.
    init(record: UnsafeRawPointer) {
        var cursor = record + MemoryLayout<UInt32>.size
        func next<T: BitwiseCopyable>(_ type: T.Type) -> T {
            defer { cursor += MemoryLayout<T>.size }
            return cursor.loadUnaligned(as: type)
        }
        let returned = next(attribute_set_t.self)
        func has(_ attribute: Int32) -> Bool { returned.commonattr & attrgroup_t(attribute) != 0 }

        if has(ATTR_CMN_ERROR) { isUnreadable = next(UInt32.self) != 0 }
        if has(ATTR_CMN_NAME) {
            let start = cursor
            let reference = next(attrreference_t.self)
            name = String(cString: (start + Int(reference.attr_dataoffset)).assumingMemoryBound(to: CChar.self))
        }
        if has(ATTR_CMN_OBJTYPE) {
            switch next(fsobj_type_t.self) {
            case VREG.rawValue: kind = .file
            case VDIR.rawValue: kind = .folder
            case VLNK.rawValue: kind = .symlink
            default: kind = .other
            }
        }
        if has(ATTR_CMN_MODTIME) { modifiedAt = Date(next(timespec.self)) }
        if has(ATTR_CMN_FLAGS) { isCloudOnly = next(UInt32.self) & UInt32(SF_DATALESS) != 0 }
        if has(ATTR_CMN_FILEID) { fileID = next(UInt64.self) }
        if returned.fileattr & attrgroup_t(ATTR_FILE_LINKCOUNT) != 0 { linkCount = Int(next(UInt32.self)) }
        if returned.fileattr & attrgroup_t(ATTR_FILE_ALLOCSIZE) != 0 { size = next(Int64.self) }
        if returned.forkattr & attrgroup_t(ATTR_CMNEXT_PRIVATESIZE) != 0 { privateSize = next(Int64.self) }
    }

    /// The object at `path` itself. A symlink is not followed.
    public init(path: String) throws(POSIXError) {
        var list = Self.attributes
        // getattrlist has no per-object error attribute: it fails as a whole.
        list.commonattr &= ~attrgroup_t(ATTR_CMN_ERROR)
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 8)
        defer { buffer.deallocate() }
        let options = UInt32(FSOPT_NOFOLLOW) | UInt32(FSOPT_ATTR_CMN_EXTENDED)
        guard getattrlist(path, &list, buffer, 4096, options) == 0 else { throw .last }
        self.init(record: buffer)
    }

    /// Calls `body` for everything directly inside the folder.
    /// - Returns: `false` when the folder is on another volume and was skipped (SAFE-007).
    package static func forEach(
        in folder: String,
        volume: dev_t,
        body: (FolderEntry) throws -> Void
    ) throws -> Bool {
        let descriptor = open(folder, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw POSIXError.last }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw POSIXError.last }
        guard info.st_dev == volume else { return false }

        let size = 64 * 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
        defer { buffer.deallocate() }
        var list = attributes
        while true {
            let count = getattrlistbulk(descriptor, &list, buffer, size, UInt64(FSOPT_ATTR_CMN_EXTENDED))
            guard count >= 0 else { throw POSIXError.last }
            guard count > 0 else { return true }
            var record = UnsafeRawPointer(buffer)
            for _ in 0..<count {
                try body(FolderEntry(record: record))
                record += Int(record.loadUnaligned(as: UInt32.self))
            }
        }
    }

    /// Whether something anywhere inside the folder matches. Symlinks are not entered.
    /// Throws when a part of the folder cannot be read: then the answer is not known.
    public static func contains(in folder: String, where matches: (FolderEntry) -> Bool) throws -> Bool {
        let volume = try FileStatus(path: folder).identity.volumeID
        var pending = [folder]
        while let folder = pending.popLast() {
            var isFound = false
            let isSameVolume = try forEach(in: folder, volume: volume) { entry in
                if matches(entry) { isFound = true }
                if entry.isUnreadable { throw Problem.noPermission }
                guard entry.kind == .folder else { return }
                // Listing it would download it.
                if entry.isCloudOnly { throw Problem.cloudOnly }
                pending.append(folder + "/" + entry.name)
            }
            if isFound { return true }
            if !isSameVolume { throw Problem.protectedPlace }
        }
        return false
    }

    /// Direct content of a folder. A package is one item: the caller does not look inside (SAFE-008).
    public static func list(_ folder: String) throws -> [(entry: FolderEntry, isPackage: Bool)] {
        let volume = try FileStatus(path: folder).identity.volumeID
        var result: [(FolderEntry, Bool)] = []
        _ = try forEach(in: folder, volume: volume) { entry in
            result.append((entry, entry.kind == .folder && isPackage(folder + "/" + entry.name)))
        }
        return result
    }

    /// Whether Finder shows this folder as one item: an app, a bundle, a library.
    public static func isPackage(_ folder: String) -> Bool {
        let url = URL(filePath: folder, directoryHint: .notDirectory)
        return !url.pathExtension.isEmpty && (try? url.resourceValues(forKeys: [.isPackageKey]).isPackage) == true
    }
}
