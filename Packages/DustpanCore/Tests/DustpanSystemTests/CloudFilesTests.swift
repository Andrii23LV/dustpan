import Darwin
import DustpanSystem
import Testing

@Test("SAFE-009 iCloud downloads are turned off for the process")
func cloudDownloadsAreOff() {
    #expect(CloudFiles.disableDownloads())
    let policy = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS)
    #expect(policy == IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
}
