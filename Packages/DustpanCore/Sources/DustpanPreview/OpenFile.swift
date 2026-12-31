import DustpanModel
import DustpanSystem
import Foundation

/// A file open for reading. It stays the same file even when another one takes its path.
final class OpenFile {
    let identity: FileIdentity
    private let descriptor: Int32

    init(_ path: String) throws {
        // Without O_NONBLOCK a pipe would wait for a writer.
        descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw POSIXError.last }
        do {
            identity = try FileStatus(descriptor: descriptor).identity
        } catch {
            close(descriptor)
            throw error
        }
    }

    deinit { close(descriptor) }

    /// The beginning of the file.
    func read(_ limit: Int) throws -> Data {
        var data = Data(count: Int(min(Int64(limit), identity.size)))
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

    /// - Returns: `nil` for a file that is not text.
    func text(limit: Int = 1 << 20) throws -> (text: String, isCut: Bool)? {
        let data = try read(limit)
        let isCut = identity.size > limit
        // The cut may go through the middle of a character.
        for extra in 0...(isCut ? 3 : 0) {
            if let text = Self.decode(data.dropLast(extra)) { return (text, isCut) }
        }
        return nil
    }

    private static func decode(_ data: Data) -> String? {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            return String(data: data, encoding: .utf16)
        }
        guard !data.contains(0) else { return nil }
        if let text = String(data: data, encoding: .utf8) { return text }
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
        return Self.decode(data)?.split(whereSeparator: \.isNewline)
            .first { $0.lowercased().hasPrefix("url=") }
            .map { String($0.dropFirst(4)) }
    }
}
