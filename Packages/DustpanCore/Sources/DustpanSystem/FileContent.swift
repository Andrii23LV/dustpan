import Compression
import CryptoKit
import Foundation

package enum FileContent {
    /// - Parameter limit: only the beginning of the file.
    package static func digest(of path: String, limit: Int = .max) throws -> SHA256.Digest {
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw POSIXError.last }
        defer { close(descriptor) }
        // Big files must not push everything else out of the memory.
        _ = fcntl(descriptor, F_NOCACHE, 1)
        var hash = SHA256()
        var left = limit
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: min(limit, 1 << 20), alignment: 4096)
        defer { buffer.deallocate() }
        while left > 0 {
            try Task.checkCancellation()
            let count = read(descriptor, buffer.baseAddress, min(left, buffer.count))
            guard count >= 0 else { throw POSIXError.last }
            if count == 0 { break }
            hash.update(bufferPointer: UnsafeRawBufferPointer(rebasing: buffer[..<count]))
            left -= count
        }
        return hash.finalize()
    }

    /// Whether it starts like a zip archive.
    package static func isArchive(_ path: String) -> Bool {
        guard let file = try? FileHandle(forReadingFrom: URL(filePath: path)) else { return false }
        defer { try? file.close() }
        return (try? file.read(upToCount: 2)) == Data("PK".utf8)
    }
}

/// One package of an installer: a `.pkg` file may have several (FR-306).
package struct InstallerPackage: Hashable, Sendable {
    package var identifier: String
    package var version: String

    package init(identifier: String, version: String) {
        self.identifier = identifier
        self.version = version
    }

    /// Reads the file without unpacking it.
    /// A `.pkg` is a xar archive: a header, a compressed table of contents in XML, then the files.
    package static func contents(of path: String) throws -> [InstallerPackage] {
        let file = try FileHandle(forReadingFrom: URL(filePath: path))
        defer { try? file.close() }
        guard let header = try file.read(upToCount: 28), header.count == 28, header.prefix(4) == Data("xar!".utf8)
        else { return [] }
        let headerSize = UInt64(number(header[4..<6]))
        let tableSize = Int(clamping: number(header[8..<16]))
        // The file comes from the internet, so its numbers are not trusted.
        guard tableSize < 16 << 20, let table = try read(file, at: headerSize, count: tableSize),
            let xml = inflate(table)
        else { return [] }
        let contents = try XMLDocument(data: xml, options: .nodeLoadExternalEntitiesNever)
        var packages: [InstallerPackage] = []
        for case let node as XMLElement in try contents.nodes(forXPath: "//file[name='PackageInfo']") {
            func value(_ name: String) -> String? { try? node.nodes(forXPath: "data/\(name)").first?.stringValue }
            guard let offset = value("offset").flatMap(UInt64.init), let length = value("length").flatMap(Int.init),
                length < 1 << 20, offset < 1 << 40,
                var data = try read(file, at: headerSize + UInt64(tableSize) + offset, count: length)
            else { continue }
            let style = try node.nodes(forXPath: "data/encoding/@style").first?.stringValue ?? ""
            if style.contains("gzip") { data = inflate(data) ?? Data() }
            let info = try XMLDocument(data: data, options: .nodeLoadExternalEntitiesNever)
            if let root = info.rootElement(), let identifier = root.attribute(forName: "identifier")?.stringValue {
                let version = root.attribute(forName: "version")?.stringValue ?? ""
                packages.append(InstallerPackage(identifier: identifier, version: version))
            }
        }
        return packages
    }

    /// Whether this version or a newer one was installed and is still there.
    /// The record of macOS alone proves nothing: it stays after the app is deleted.
    package var isInstalled: Bool {
        let tool = Command("/usr/sbin/pkgutil")
        guard !identifier.hasPrefix("-"),
            let data = try? tool.run(["--pkg-info-plist", identifier]).output,
            let record = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
            let list = try? tool.run(["--files", identifier]).output
        else { return false }
        return isInstalled(record, files: String(decoding: list, as: UTF8.self).split(separator: "\n").map(String.init))
    }

    package func isInstalled(_ record: [String: Any], files: [String]) -> Bool {
        guard let installed = record["pkg-version"] as? String,
            installed.compare(version, options: .numeric) != .orderedAscending
        else { return false }
        let location = record["install-location"] as? String ?? ""
        let folder = URL(filePath: record["volume"] as? String ?? "/").appending(path: location)
        let apps = files.filter { $0.hasSuffix(".app") }
        // Without an app, a folder such as `usr/local` proves nothing, so a file has to be there.
        return (apps.isEmpty ? files : apps).contains { file in
            guard let status = try? FileStatus(path: folder.appending(path: file).path) else { return false }
            return !apps.isEmpty || !status.isFolder
        }
    }

    private static func number(_ bytes: Data) -> UInt64 { bytes.reduce(0) { $0 << 8 | UInt64($1) } }

    private static func read(_ file: FileHandle, at offset: UInt64, count: Int) throws -> Data? {
        try file.seek(toOffset: offset)
        let data = try file.read(upToCount: count)
        return data?.count == count ? data : nil
    }

    /// The system works with bare deflate, without the two bytes of the zlib header.
    /// A few bytes can unpack into gigabytes, so there is a limit.
    private static func inflate(_ data: Data, limit: Int = 8 << 20) -> Data? {
        guard data.count > 2 else { return nil }
        var rest = data.dropFirst(2)
        var result = Data()
        let filter = try? InputFilter(.decompress, using: .zlib) { (count: Int) -> Data? in
            defer { rest = rest.dropFirst(count) }
            return rest.isEmpty ? nil : Data(rest.prefix(count))
        }
        while let part = try? filter?.readData(ofLength: 1 << 16), !part.isEmpty {
            result.append(part)
            guard result.count <= limit else { return nil }
        }
        return result
    }
}
