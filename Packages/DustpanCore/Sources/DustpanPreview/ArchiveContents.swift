import DustpanSystem
import Foundation

/// The list of an archive, in its own order (PRV-032). Nothing is unpacked.
public struct ArchiveContents: Hashable, Sendable {
    public struct Entry: Hashable, Sendable {
        /// As `bsdtar` writes it: a line break in the name is "\\n".
        public var path: String
        public var isFolder: Bool
        /// `nil` for a folder and for a device.
        public var size: Int64?

        public init(path: String, isFolder: Bool, size: Int64?) {
            self.path = path
            self.isFolder = isFolder
            self.size = size
        }
    }

    public var entries: [Entry]
    /// Only the beginning is here: the list is longer than the limit.
    public var isCut: Bool
    /// `false` when the archive is damaged or takes too long, and this is what came before that.
    public var isComplete: Bool

    public init(entries: [Entry], isCut: Bool = false, isComplete: Bool = true) {
        self.entries = entries
        self.isCut = isCut
        self.isComplete = isComplete
    }

    init(
        of file: OpenFile,
        name: String,
        limit: Int = 1000,
        // With the usual "C" every letter but the Latin ones would be a number.
        command: Command = Command("/usr/bin/bsdtar", environment: ["LC_ALL": "en_US.UTF-8"]),
        timeout: TimeInterval = 5
    ) throws {
        // Numbers for the owner: a name may contain anything, also something that looks like the next columns.
        // The file is open already, so its name cannot be taken for an option or for another file.
        let answer = try command.part(
            ["-t", "-v", "--numeric-owner", "-f", "-"],
            input: file.handle,
            timeout: timeout,
            limit: 1 << 20
        )
        var lines = answer.output.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
        // Empty after a full list, half a line when the program was stopped.
        lines.removeLast()
        let shown = lines.prefix(limit)
        entries = shown.compactMap { Entry(line: String(decoding: $0, as: UTF8.self)) }
        isCut = answer.stop == .limit || lines.count > limit
        // A line that was not understood is still something in the archive.
        isComplete = (answer.stop == .done || isCut) && entries.count == shown.count
        // Lines of a plain text look like a list of files to `bsdtar`: without any rights, and with an error in the end.
        let isText = answer.stop == .failure && shown.allSatisfy { $0.starts(with: Data("----------".utf8)) }
        guard isText || (entries.isEmpty && !isComplete) else { return }
        guard answer.stop != .timeout else { throw PreviewContent.Obstacle.tooLarge }
        // One compressed file has no list. Nobody can tell it from a damaged archive.
        let isPlain = ["gz", "bz2", "xz"].contains((name as NSString).pathExtension.lowercased())
        throw isPlain ? PreviewContent.Obstacle.noPreview : .damaged
    }
}

extension ArchiveContents.Entry {
    /// `-rw-r--r--  0 501    0         300 Dec 31 15:39 folder/file.txt`
    fileprivate init?(line: String) {
        // Mode, links, owner, group, size or device, month, day, time or year. The rest is the name.
        // By scalars: a name may start with a mark that would join the space before it into one character.
        let columns = /(\S)\S* +\d+ +\d+ +\d+ +([\d,]+) \S+ +\d+ +[\d:]+ (.+)/
            .matchingSemantics(.unicodeScalar).dotMatchesNewlines()
        guard let match = line.wholeMatch(of: columns) else { return nil }
        isFolder = match.1 == "d"
        path = String(match.3)
        size = isFolder ? nil : Int64(match.2)
    }
}
