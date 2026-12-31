import DustpanSystem
import Foundation

/// A file open for reading. It stays the same file even when another one takes its path.
final class OpenFile {
    let status: FileStatus
    private let descriptor: Int32

    init(_ path: String) throws {
        // Without O_NONBLOCK a pipe would wait for a writer.
        descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw POSIXError.last }
        do {
            status = try FileStatus(descriptor: descriptor)
        } catch {
            close(descriptor)
            throw error
        }
    }

    deinit { close(descriptor) }

    /// The beginning of the file.
    func read(_ limit: Int) throws -> Data {
        var data = Data(count: Int(min(Int64(limit), status.identity.size)))
        var count = 0
        while count < data.count {
            try Task.checkCancellation()
            let size = data.count - count
            let part = data.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress! + count, size, off_t(count)) }
            guard part >= 0 else { throw POSIXError.last }
            if part == 0 { break }
            count += part
        }
        return data.prefix(count)
    }

    /// For another program, which then cannot open anything else instead. Only while this object lives.
    var handle: FileHandle { FileHandle(fileDescriptor: descriptor, closeOnDealloc: false) }

    /// - Returns: `nil` for a file that is not text.
    func text(limit: Int = 1 << 20) throws -> (text: String, isCut: Bool)? {
        let data = try read(limit)
        let isCut = status.identity.size > limit
        // The cut may go through the middle of a character.
        for extra in 0...(isCut ? 3 : 0) {
            if let text = Self.unicode(data.dropLast(extra)) { return (text, isCut) }
        }
        // Only now: a guess would accept a cut character as two or three wrong ones.
        return Self.guess(data).map { ($0, isCut) }
    }

    private static func unicode(_ data: Data) -> String? {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            return String(data: data, encoding: .utf16)
        }
        return data.contains(0) ? nil : String(data: data, encoding: .utf8)
    }

    private static func guess(_ data: Data) -> String? {
        guard !data.contains(0) else { return nil }
        var text: NSString?
        let options: [StringEncodingDetectionOptionsKey: Any] = [.allowLossyKey: false]
        NSString.stringEncoding(for: data, encodingOptions: options, convertedString: &text, usedLossyConversion: nil)
        return text as String?
    }

    /// Where a `.webloc`, `.inetloc` or `.url` file leads.
    func address() throws -> String? {
        let data = try read(64 << 10)
        if let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            return list["URL"] as? String
        }
        return (Self.unicode(data) ?? Self.guess(data))?.split(whereSeparator: \.isNewline)
            .first { $0.lowercased().hasPrefix("url=") }
            .map { String($0.dropFirst(4)) }
    }
}
