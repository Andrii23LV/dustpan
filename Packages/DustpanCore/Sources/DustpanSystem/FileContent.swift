import Compression
import CryptoKit
import Foundation

package enum FileContent {
    /// Only a real file: opening a pipe would wait for somebody to write into it (SAFE-022).
    package static func open(_ path: String) throws -> FileHandle {
        let descriptor = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw POSIXError.last }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw POSIXError(.EFTYPE) }
        return file
    }

    /// - Parameter limit: only the beginning of the file.
    package static func digest(of path: String, limit: Int = .max) throws -> SHA256.Digest {
        let file = try open(path)
        defer { try? file.close() }
        let descriptor = file.fileDescriptor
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
        guard let file = try? open(path) else { return false }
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
        let file = try FileContent.open(path)
        defer { try? file.close() }
        guard let header = try file.read(upToCount: 28), header.count == 28, header.prefix(4) == Data("xar!".utf8)
        else { return [] }
        let headerSize = UInt64(number(header[4..<6]))
        let tableSize = Int(clamping: number(header[8..<16]))
        // The file comes from the internet, so its numbers are not trusted.
        guard tableSize < 16 << 20, let table = try read(file, at: headerSize, count: tableSize),
            let xml = inflate(table)
        else { return [] }
        let contents = Table()
        // Too many packages, or not XML to the end.
        guard contents.read(xml) else { return [] }
        var packages: [InstallerPackage] = []
        for entry in contents.packages {
            guard let offset = UInt64(entry.offset), let length = Int(entry.length), (1..<1 << 20).contains(length),
                offset < 1 << 40,
                var data = try read(file, at: headerSize + UInt64(tableSize) + offset, count: length)
            else { return [] }
            if entry.style.contains("gzip") { data = inflate(data) ?? Data() }
            let description = Description()
            _ = description.read(data)
            // One unknown part, and nobody can say that everything is installed.
            guard let package = description.package else { return [] }
            packages.append(package)
        }
        return packages
    }

    /// Goes through the XML and keeps only what is needed. A tree of a hostile file would take
    /// hundreds of megabytes, and a deep one ends the program (SAFE-022).
    private class Reader: NSObject, XMLParserDelegate {
        final func read(_ xml: Data) -> Bool {
            let parser = XMLParser(data: xml)
            parser.delegate = self
            return parser.parse()
        }
    }

    /// The `PackageInfo` files in the table of contents.
    private final class Table: Reader {
        struct Entry {
            var name = "", offset = "", length = "", style = ""
        }
        private(set) var packages: [Entry] = []
        private var files: [Entry] = []
        private var path: [String] = []
        private var text = ""

        /// Inside a `file`, at this place.
        private func isIn(_ place: String...) -> Bool {
            guard path.count > place.count, path[path.count - place.count - 1] == "file" else { return false }
            return place.indices.allSatisfy { path[path.count - place.count + $0] == place[$0] }
        }

        func parser(
            _ parser: XMLParser,
            didStartElement name: String,
            namespaceURI: String?,
            qualifiedName: String?,
            attributes: [String: String]
        ) {
            path.append(name)
            text = ""
            if name == "file" { files.append(Entry()) }
            if isIn("data", "encoding") {
                files[files.count - 1].style = attributes["style"] ?? ""
            }
        }

        func parser(_ parser: XMLParser, foundCharacters part: String) { text += part }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            if isIn("name") { files[files.count - 1].name = text }
            if isIn("data", "offset") { files[files.count - 1].offset = text }
            if isIn("data", "length") { files[files.count - 1].length = text }
            path.removeLast()
            guard name == "file", let file = files.popLast(), file.name == "PackageInfo" else { return }
            packages.append(file)
            // The largest suites have a few dozen. For each one the system is asked twice.
            if packages.count > 200 { parser.abortParsing() }
        }
    }

    /// The first element of a `PackageInfo`.
    private final class Description: Reader {
        private(set) var package: InstallerPackage?

        func parser(
            _ parser: XMLParser,
            didStartElement name: String,
            namespaceURI: String?,
            qualifiedName: String?,
            attributes: [String: String]
        ) {
            package = attributes["identifier"].map {
                InstallerPackage(identifier: $0, version: attributes["version"] ?? "")
            }
            parser.abortParsing()
        }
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
