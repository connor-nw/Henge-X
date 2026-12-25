// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

/// World of Warcraft's files, for its own process (HengeWoWProcess, with Slashplayed's runtime): a folder in the app
/// group's container, which Henge X and its extensions share, laid out as Slashplayed lays out its app's container
/// (third_party/slashplayed): Library/spgames/wow-<flavor>, the arm64 slice of Blizzard's Mac client as it is, and
/// Documents/ like the Mac's install (.build.info, Data/, the game's _<flavor>_ folder with .flavor.info and
/// WTF/Config.wtf). The game streams the rest of its data from Blizzard into Documents/Data as it plays.
///
/// The Mac puts the first files in Zereth's Documents/WoW-seed (~/Claude-atelier/copier-wow-henge.sh: devicectl writes
/// only an app's own container); the next start of the game moves them here, over what was here.
enum WoWFiles {
    static let flavor = "retail"
    static let seedName = "WoW-seed"

    private static func log(_ message: String) { HengeLog.log("wow", message) }

    /// The game's home in the app group's container (made with its Documents/, Library/ and tmp/), nil without one.
    static var home: URL? {
        guard let home = homeURL else { return nil }
        for sub in ["Documents", "Library/spgames", "tmp"] {
            try? FileManager.default.createDirectory(at: home.appendingPathComponent(sub), withIntermediateDirectories: true)
        }
        return home
    }

    static func client(in home: URL) -> URL { home.appendingPathComponent("Library/spgames/wow-\(flavor)") }

    /// The game's home without making it, nil without an app group.
    static var homeURL: URL? {
        guard let id = Bundle.main.bundleIdentifier,
              let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group." + id) else { return nil }
        return group.appendingPathComponent("WoW", isDirectory: true)
    }

    /// What the Mac sent that the game hasn't taken in yet.
    static var seedURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent(seedName, isDirectory: true)
    }

    /// The game is on this iPhone: its client, or what the Mac sent for it. As an app is installed or not, it decides
    /// whether the game is in the Dock and in Settings › Apps.
    static var installed: Bool {
        guard let home = homeURL else { return false }
        let fm = FileManager.default
        return fm.fileExists(atPath: client(in: home).path) || fm.fileExists(atPath: seedURL.path)
    }

    /// What the game takes on this iPhone (its home and what the Mac sent), in bytes. Off the main thread.
    static func size() -> Int64 {
        [homeURL, seedURL].compactMap { $0 }.reduce(0) { $0 + allocated($1) }
    }

    /// The game taken off this iPhone, as an app deleted: its client, the data it streamed, its settings and add-ons
    /// (WTF, Interface), and what the Mac sent. Copying it from the Mac puts it back. Off the main thread; says how
    /// many bytes went.
    @discardableResult
    static func delete() -> Int64 {
        let fm = FileManager.default
        var freed: Int64 = 0
        for url in [homeURL, seedURL].compactMap({ $0 }) where fm.fileExists(atPath: url.path) {
            let n = allocated(url)
            do { try fm.removeItem(at: url); freed += n } catch { log("could not delete \(url.lastPathComponent): \(error.localizedDescription)") }
        }
        log("deleted from this iPhone: \(freed / 1_000_000) MB")
        return freed
    }

    /// A folder's size on disk, everything in it.
    static func allocated(_ url: URL) -> Int64 {
        var total: Int64 = 0
        guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey]) else { return 0 }
        for case let f as URL in walker {
            total += Int64((try? f.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0)
        }
        return total
    }

    /// Moves what the Mac sent (Documents/WoW-seed) into the game's home, each file over the one there, and says how
    /// many. An update brings the game and its add-ons, never settings: once the game has its own WTF here (Config.wtf,
    /// key bindings, macros, the add-ons' SavedVariables) or Fonts, the Mac's are left out. Off the main thread.
    @discardableResult
    static func takeSeed(into home: URL) -> Int {
        let fm = FileManager.default
        let seed = seedURL
        // Tidies what the version of 14/12/2026 19:37 moved to the wrong place (paths cut 8 characters short).
        try? fm.removeItem(at: home.appendingPathComponent("oW-seed"))
        guard let walker = fm.enumerator(at: seed, includingPropertiesForKeys: [.isDirectoryKey]) else { return 0 }
        // The walker can name files under /private/var while the folder is /var: compare resolved path components.
        let root = seed.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        // Decided before anything moves, so a first copy brings all of its own.
        let own = ["WTF", "Fonts"].map { "Documents/_\(flavor)_/\($0)/" }
            .filter { fm.fileExists(atPath: home.appendingPathComponent($0).path) }
        var moved = 0, failed = 0, kept = 0
        for case let url as URL in walker {
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory != true else { continue }
            let parts = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
            guard parts.count > root.count, Array(parts.prefix(root.count)) == root else {
                failed += 1
                if failed <= 3 { log("not under the seed folder: \(url.path)") }
                continue
            }
            let relative = parts.dropFirst(root.count).joined(separator: "/")
            if own.contains(where: { relative.lowercased().hasPrefix($0.lowercased()) }) {
                kept += 1
                continue
            }
            let to = home.appendingPathComponent(relative)
            try? fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.removeItem(at: to)
            do { try fm.moveItem(at: url, to: to); moved += 1 } catch {
                failed += 1
                if failed <= 3 { log("could not move \(relative): \(error.localizedDescription)") }
            }
        }
        if failed == 0 { try? fm.removeItem(at: seed) }
        if moved + failed > 0 { log("took \(moved) files from the Mac into the game's folder\(failed > 0 ? ", \(failed) not" : "")") }
        if kept > 0 { log("this iPhone's settings kept: \(kept) files of the Mac's left out") }
        return moved
    }

    /// The game's home, with what the Mac sent moved in, and whether it has a client. Off the main thread.
    static func prepare() -> (home: URL?, hasClient: Bool) {
        guard let home else {
            log("no app group container: the game has nowhere to live")
            return (nil, false)
        }
        takeSeed(into: home)
        let has = FileManager.default.fileExists(atPath: client(in: home).path)
        log("home \(home.path), client \(has ? "present" : "missing")")
        return (home, has)
    }
}
