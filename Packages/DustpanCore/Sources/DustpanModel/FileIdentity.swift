import Foundation

/// Tells whether the object at a path is still the one the user approved (SAFE-004).
public struct FileIdentity: Hashable, Codable, Sendable {
    public var volumeID: Int32
    public var fileID: UInt64
    public var size: Int64
    public var modifiedAt: Date

    public init(volumeID: Int32, fileID: UInt64, size: Int64, modifiedAt: Date) {
        self.volumeID = volumeID
        self.fileID = fileID
        self.size = size
        self.modifiedAt = modifiedAt
    }
}
