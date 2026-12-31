import Darwin
import DustpanSystem
import Testing

@Test
func `SAFE-009 iCloud downloads are turned off for the process`() {
    #expect(CloudFiles.disableDownloads())
    let policy = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS)
    #expect(policy == IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
}

@Test func `PRV-SAFE-003 a download that does not come is not awaited forever`() {
    #expect(!CloudFiles.isLate(after: .seconds(1), hasError: true), "The error may be from the attempt before")
    #expect(CloudFiles.isLate(after: .seconds(4), hasError: true))
    #expect(!CloudFiles.isLate(after: .seconds(20), hasError: false))
    #expect(CloudFiles.isLate(after: .seconds(31), hasError: false))
}
