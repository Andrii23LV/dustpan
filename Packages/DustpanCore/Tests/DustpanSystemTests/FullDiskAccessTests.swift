import Darwin
import Testing

@testable import DustpanSystem

/// A missing file looks the same as denied access, so the check would always answer "not granted".
@Test
func `FR-603 the file used to detect Full Disk Access exists`() {
    var info = stat()
    #expect(lstat(FullDiskAccess.protectedFile, &info) == 0)
}
