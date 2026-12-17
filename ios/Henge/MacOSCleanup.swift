import Foundation

/// Henge X without macOS (2026-12-17): what the Macs left in the app's container goes, at launch, off the main thread.
/// Library/Application Support/Machines (each Mac's disk and the restore images it was installed from, about 86 GB on
/// the iPhone Duo that day) and BootROM, and the sample apps Henge X brought into Documents/Mac Apps. The desk, Helium,
/// World of Warcraft (the app group's container) and the JIT pairing file are not touched. Each removal is logged with
/// the storage it gave back, measured before it goes.
enum MacOSCleanup {
    static func run() {
        Task.detached(priority: .utility) {
            let fm = FileManager.default
            let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            let apps = fm.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Mac Apps", isDirectory: true)
            var targets = [support.appendingPathComponent("Machines", isDirectory: true),
                           support.appendingPathComponent("BootROM", isDirectory: true)]
            for name in ["Hello AppKit.app", "Framework sample.app", "Hello (C)", "Foundation sample", "Swift sample",
                         "C++ sample"] {
                targets.append(apps.appendingPathComponent(name, isDirectory: true))
                targets.append(apps.appendingPathComponent("\(name) output.txt"))
            }
            var freed: Int64 = 0
            for t in targets where fm.fileExists(atPath: t.path) {
                let size = allocated(t)
                do {
                    try fm.removeItem(at: t)
                    freed += size
                    HengeLog.log("cleanup", "removed \(t.lastPathComponent): \(size / 1_000_000) MB given back")
                } catch {
                    HengeLog.log("cleanup", "\(t.lastPathComponent) not removed: \(error.localizedDescription)")
                }
            }
            if freed > 0 { HengeLog.log("cleanup", "in all \(freed / 1_000_000) MB given back") }
        }
    }

    /// The storage a file or folder takes on disk (allocated, so a sparse disk image counts what it really holds).
    private static func allocated(_ url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isDirectoryKey]
        func size(_ u: URL) -> Int64 {
            let v = try? u.resourceValues(forKeys: keys)
            return Int64(v?.totalFileAllocatedSize ?? v?.fileAllocatedSize ?? 0)
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { return size(url) }
        var total: Int64 = 0
        if let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) {
            for case let u as URL in e { total += size(u) }
        }
        return total
    }
}
