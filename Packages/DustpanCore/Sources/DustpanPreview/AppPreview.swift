import DustpanModel
import DustpanSystem
import Foundation
import Security

/// Where an app comes from (PRV-033).
public struct AppFacts: Hashable, Sendable {
    public enum Developer: Hashable, Sendable {
        case named(String)
        /// Apple signs these apps itself and does not say who made them.
        case appStore
        case apple
        /// No signature, one without a name, or one that does not fit the app.
        case unknown
    }

    public var version: String?
    public var developer: Developer
    /// When this copy appeared in its folder. An update may count as a new copy.
    public var installedAt: Date?

    public init(version: String?, developer: Developer, installedAt: Date?) {
        self.version = version
        self.developer = developer
        self.installedAt = installedAt
    }
}

public struct AppPreview: FolderSource {
    public let path: String
    public let identity: FileIdentity

    public init(path: String, identity: FileIdentity) {
        self.path = path
        self.identity = identity
    }

    public func preview(isRevealed: Bool) async -> PreviewContent {
        if let obstacle { return .unavailable(obstacle) }
        let url = URL(filePath: path)
        // `Bundle` would remember the version from before an update.
        let info = CFBundleCopyInfoDictionaryInDirectory(url as CFURL) as? [String: Any]
        return .app(
            AppFacts(
                version: info?["CFBundleShortVersionString"] as? String,
                developer: Self.developer(of: url),
                installedAt: FileDates.added(of: path)
            )
        )
    }

    /// A name counts only when Apple vouches for it and the program is the one that was signed.
    private static func developer(of url: URL) -> AppFacts.Developer {
        var code: SecStaticCode?
        var apple: SecRequirement?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
            SecRequirementCreateWithString("anchor apple generic" as CFString, [], &apple) == errSecSuccess
        else { return .unknown }
        // Without the resources: hashing gigabytes takes too long for one line of text. And never over the network.
        let flags = SecCSFlags(rawValue: kSecCSDoNotValidateResources | SecCSFlags.noNetworkAccess.rawValue)
        var info: CFDictionary?
        guard SecStaticCodeCheckValidity(code, flags, apple) == errSecSuccess,
            SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
            let certificates = (info as? [String: Any])?[kSecCodeInfoCertificates as String] as? [SecCertificate],
            let name = certificates.first.flatMap(SecCertificateCopySubjectSummary) as String?
        else { return .unknown }
        return AppFacts.Developer(certificate: name)
    }
}

extension AppFacts.Developer {
    /// - Parameter certificate: "Developer ID Application: Example Inc. (AB12CD34EF)"
    init(certificate: String) {
        switch certificate {
        case "Apple Mac OS Application Signing": self = .appStore
        case "Software Signing", "macOS Software Signing": self = .apple
        default:
            let parts = certificate.split(separator: ": ", maxSplits: 1)
            self = parts.count == 2 ? .named(String(parts[1].replacing(/\ \([A-Z0-9]{10}\)$/, with: ""))) : .unknown
        }
    }
}
