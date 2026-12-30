import Darwin
import Foundation

/// Folders and files the user's processes use right now. Processes of other users are not visible.
package struct RunningProcesses: Sendable {
    private var uses: [(path: String, name: String)] = []
    private var written: Set<String> = []

    package init() {
        var ids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let count = proc_listallpids(&ids, Int32(ids.count * MemoryLayout<pid_t>.size))
        for id in ids.prefix(Int(max(count, 0))) where id > 0 && id != getpid() {
            var paths: Set<String> = []
            var folders = proc_vnodepathinfo()
            let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
            if proc_pidinfo(id, PROC_PIDVNODEPATHINFO, 0, &folders, size) == size {
                paths.insert(Self.text(&folders.pvi_cdir.vip_path))
            }
            for file in Self.openFiles(of: id) {
                paths.insert(file.path)
                if file.isWritten { written.insert(file.path) }
            }
            // An app that runs may have none of its own files open.
            var executable = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
            if proc_pidpath(id, &executable, UInt32(executable.count)) > 0 {
                paths.insert(executable.withUnsafeBufferPointer { String(cString: $0.baseAddress!) })
            }
            paths = paths.filter { $0.count > 1 }
            guard !paths.isEmpty else { continue }
            var name = [CChar](repeating: 0, count: 256)
            proc_name(id, &name, UInt32(name.count))
            let text = name.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
            uses += paths.map { ($0, text) }
        }
    }

    init(uses: [(path: String, name: String)]) { self.uses = uses }

    /// - Parameter folder: resolved path, as the kernel reports it.
    package func user(of folder: String) -> String? {
        uses.first { $0.path == folder || $0.path.hasPrefix(folder + "/") }?.name
    }

    /// Whether some program has the file open for writing (FR-328).
    package func isWritten(_ path: String) -> Bool { written.contains(path) }

    private static func openFiles(of id: pid_t) -> [(path: String, isWritten: Bool)] {
        let stride = MemoryLayout<proc_fdinfo>.stride
        let bytes = proc_pidinfo(id, PROC_PIDLISTFDS, 0, nil, 0)
        guard bytes > 0 else { return [] }
        var files = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bytes) / stride + 16)
        let used = proc_pidinfo(id, PROC_PIDLISTFDS, 0, &files, Int32(files.count * stride))
        return files.prefix(Int(max(used, 0)) / stride).compactMap { file in
            guard file.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) else { return nil }
            var info = vnode_fdinfowithpath()
            let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
            guard proc_pidfdinfo(id, file.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, size) == size else { return nil }
            return (text(&info.pvip.vip_path), info.pfi.fi_openflags & UInt32(FWRITE) != 0)
        }
    }

    private static func text<T>(_ buffer: inout T) -> String {
        withUnsafeBytes(of: &buffer) { String(cString: $0.baseAddress!.assumingMemoryBound(to: CChar.self)) }
    }
}
