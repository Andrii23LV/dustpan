import DustpanModel
import DustpanSystem
import Foundation

/// Decides what may be shown before anything is given to the system: a secret or a file in iCloud never gets that far.
public struct FilePreview: PreviewProvider {
    public let path: String
    /// The file as the scanner saw it.
    public let identity: FileIdentity
    var status: @Sendable (String) throws -> FileStatus = { try FileStatus(path: $0) }

    public init(path: String, identity: FileIdentity) {
        self.path = path
        self.identity = identity
    }

    public func preview(isRevealed: Bool) async -> Preview {
        do {
            let status = try status(path)
            guard status.isFile else { return .unavailable(.noPreview) }
            // Even opening it could download it.
            guard !status.isCloudOnly else { return .unavailable(.cloudOnly) }
            let file = try OpenFile(path)
            // Checked on the open file, so nothing can take its place before the reading (PRV-SAFE-010).
            guard file.identity == identity else { return .unavailable(.changed) }
            return try preview(of: file, isRevealed: isRevealed)
        } catch let error as POSIXError {
            switch error.code {
            case .ENOENT, .ENOTDIR: return .unavailable(.missing)
            // The path became a symlink after the check.
            case .ELOOP: return .unavailable(.changed)
            // macOS moved the content to iCloud after the check. This app never downloads by reading.
            case .EDEADLK: return .unavailable(.cloudOnly)
            case .EACCES, .EPERM: return .unavailable(.noAccess)
            default: return .unavailable(.damaged)
            }
        } catch {
            return .unavailable(.damaged)
        }
    }

    private func preview(of file: OpenFile, isRevealed: Bool) throws -> Preview {
        let name = (path as NSString).lastPathComponent
        if try isSecret(name, file) {
            let content = try file.text()
            if isRevealed {
                return content.map { .text($0.text, isCut: $0.isCut, isWeb: false) } ?? .unavailable(.noPreview)
            }
            let isEnvironment = name.lowercased().hasPrefix(".env")
            return .secret(variables: isEnvironment ? EnvironmentFile.names(in: content?.text ?? "") : [])
        }
        switch FileType(name) {
        case .system(let limit): return identity.size > limit ? .unavailable(.tooLarge) : .quickLook
        case .archive: return .archive
        case .link: return try file.address().map(Preview.address) ?? .unavailable(.damaged)
        case .text(let isWeb):
            guard let content = try file.text() else { return .unavailable(.noPreview) }
            let hasKey = content.text.range(of: "-----BEGIN [A-Z ]*PRIVATE KEY", options: .regularExpression) != nil
            if hasKey, !isRevealed { return .secret(variables: []) }
            return .text(content.text, isCut: content.isCut, isWeb: isWeb)
        case .other: return .unavailable(.noPreview)
        }
    }

    private func isSecret(_ name: String, _ file: OpenFile) throws -> Bool {
        guard SecretFile.hidesContent(name) else { return false }
        // A Keynote presentation is a zip archive. The rest of its name may still say that it is a secret.
        guard name.lowercased().hasSuffix(".key"), try file.read(2) == Data("PK".utf8) else { return true }
        return SecretFile.hidesContent((name as NSString).deletingPathExtension)
    }
}
