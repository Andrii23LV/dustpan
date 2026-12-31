import DustpanModel
import Foundation

/// What to show for an object. Data only: the app turns it into views and text.
public enum PreviewContent: Hashable, Sendable {
    /// The system shows the file. Only for the types that were checked (decision 0013).
    case quickLook
    /// - Parameter isWeb: a page or an SVG, shown as text so that it cannot reach the network.
    case text(String, isCut: Bool, isWeb: Bool)
    /// Where a link file leads. Never opened.
    case address(String)
    case archive
    case folder(FolderContents)
    /// Hidden until the user asks.
    /// - Parameter variables: the names from a `.env` file, never the values.
    case secret(variables: [String])
    case unavailable(Obstacle)

    /// Why there is nothing to show but the icon.
    public enum Obstacle: Hashable, Sendable {
        case noPreview, tooLarge, cloudOnly, changed, missing, noAccess
        /// The type is known, but the content is not what the type promises.
        case damaged

        init(_ error: any Error) {
            self =
                switch (error as? POSIXError)?.code {
                case .ENOENT, .ENOTDIR: .missing
                // The path became a symlink after the check.
                case .ELOOP: .changed
                // The content left for iCloud during the reading. This app never downloads by reading.
                case .EDEADLK: .cloudOnly
                case .EACCES, .EPERM: .noAccess
                default: .damaged
                }
        }
    }
}

/// Describes one kind of object. Only reads.
public protocol PreviewSource: Sendable {
    /// - Parameter isRevealed: the user agreed to see the content of a secret file.
    func preview(isRevealed: Bool) async -> PreviewContent
}
