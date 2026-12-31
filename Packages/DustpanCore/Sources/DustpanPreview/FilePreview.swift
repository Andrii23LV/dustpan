import DustpanModel
import DustpanSystem
import Foundation

/// Decides what may be shown before anything is given to the system: a secret or a file in iCloud never gets that far.
public struct FilePreview: PreviewSource {
    public let path: String
    /// The file as the scanner saw it.
    public let identity: FileIdentity
    /// Its own name and those of its copies. One of them may say that the content is a secret.
    let names: [String]
    var status: @Sendable (String) throws -> FileStatus = { try FileStatus(path: $0) }
    var isCloudOnly: @Sendable (FileStatus) -> Bool = { $0.isCloudOnly }

    public init(path: String, identity: FileIdentity, copies: [String] = []) {
        self.path = path
        self.identity = identity
        names = [(path as NSString).lastPathComponent] + copies
    }

    public func preview(isRevealed: Bool) async -> PreviewContent {
        do {
            return try preview(of: opened(), isRevealed: isRevealed)
        } catch {
            return .unavailable(PreviewContent.Obstacle(error))
        }
    }

    /// What is in an archive, for the large view only: it takes longer than the rest.
    public func entries() async -> PreviewContent {
        do {
            return .entries(try ArchiveContents(of: opened(), name: names[0]))
        } catch {
            return .unavailable(PreviewContent.Obstacle(error))
        }
    }

    private func opened() throws -> OpenFile {
        let status = try status(path)
        guard status.identity == identity else { throw PreviewContent.Obstacle.changed }
        guard status.isFile else { throw PreviewContent.Obstacle.noPreview }
        // Even opening it could download it.
        guard !isCloudOnly(status) else { throw PreviewContent.Obstacle.cloudOnly }
        let file = try OpenFile(path)
        // The same questions about the open file: its path may lead to another one by now, or macOS moved the content.
        guard file.status.identity == identity else { throw PreviewContent.Obstacle.changed }
        guard !isCloudOnly(file.status) else { throw PreviewContent.Obstacle.cloudOnly }
        return file
    }

    private func preview(of file: OpenFile, isRevealed: Bool) throws -> PreviewContent {
        if try names.contains(where: { try isSecret($0, file) }) {
            let isEnvironment = names.contains { $0.lowercased().hasPrefix(".env") }
            guard isRevealed || isEnvironment else { return .secret(variables: []) }
            let content = try file.text()
            if isRevealed {
                return content.map { .text($0.text, isCut: $0.isCut, isWeb: false) } ?? .unavailable(.noPreview)
            }
            return .secret(variables: EnvironmentFile.names(in: content?.text ?? ""))
        }
        let name = names[0]
        switch FileType(name) {
        case .system(let limit):
            guard identity.size <= limit else { return .unavailable(.tooLarge) }
            guard FileType.isDocument(name), try !FileType.hasDocumentFormat(file.read(8)) else { return .quickLook }
            // Often a web page from some service, named like a table. The system would load what it links to.
            let page = try text(of: file, isWeb: true, isRevealed: isRevealed)
            return page == .unavailable(.noPreview) || page == .text("", isCut: false, isWeb: true)
                ? .unavailable(.damaged) : page
        case .archive: return .archive
        case .link: return try file.address().map(PreviewContent.address) ?? .unavailable(.damaged)
        case .text(let isWeb): return try text(of: file, isWeb: isWeb, isRevealed: isRevealed)
        case .other: return .unavailable(.noPreview)
        }
    }

    private func text(of file: OpenFile, isWeb: Bool, isRevealed: Bool) throws -> PreviewContent {
        guard let content = try file.text() else { return .unavailable(.noPreview) }
        let hasKey = content.text.range(of: "-----BEGIN [A-Z ]*PRIVATE KEY", options: .regularExpression) != nil
        if hasKey, !isRevealed { return .secret(variables: []) }
        return .text(content.text, isCut: content.isCut, isWeb: isWeb)
    }

    private func isSecret(_ name: String, _ file: OpenFile) throws -> Bool {
        guard SecretFile.hidesContent(name) else { return false }
        // A Keynote presentation is a zip archive. The rest of its name may still say that it is a secret.
        guard name.lowercased().hasSuffix(".key"), try file.read(4) == Data("PK\u{3}\u{4}".utf8) else { return true }
        return SecretFile.hidesContent((name as NSString).deletingPathExtension)
    }
}
