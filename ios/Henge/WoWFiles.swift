// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

/// World of Warcraft's files, for its own process (HengeWoWProcess, with Slashplayed's runtime): a folder in the app
/// group's container, which Henge X and its extensions share, laid out as Slashplayed lays out its app's container
/// (third_party/slashplayed): Library/spgames/wow-<flavor>, the arm64 slice of Blizzard's Mac client as it is, and
/// Documents/ like the Mac's install (.build.info, Data/, the game's _<flavor>_ folder with .flavor.info and
/// WTF/Config.wtf). The game streams the rest of its data from Blizzard into Documents/Data as it plays.
///
/// The Mac puts the first files in Henge X's Documents/WoW-seed (~/Downloads/copier-wow-henge.sh: devicectl writes
/// only an app's own container); the next start of the game moves them here, over what was here.
enum WoWFiles {
    static let flavor = "retail"
    static let seedName = "WoW-seed"

    private static func log(_ message: String) { HengeLog.log("wow", message) }

    /// The game's home in the app group's container (made with its Documents/, Library/ and tmp/), nil without one.
    static var home: URL? {
        guard let id = Bundle.main.bundleIdentifier,
              let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group." + id) else { return nil }
        let home = group.appendingPathComponent("WoW", isDirectory: true)
        for sub in ["Documents", "Library/spgames", "tmp"] {
            try? FileManager.default.createDirectory(at: home.appendingPathComponent(sub), withIntermediateDirectories: true)
        }
        return home
    }

    static func client(in home: URL) -> URL { home.appendingPathComponent("Library/spgames/wow-\(flavor)") }

    /// Moves what the Mac sent (Documents/WoW-seed) into the game's home, each file over the one there, and says how
    /// many. Off the main thread.
    @discardableResult
    static func takeSeed(into home: URL) -> Int {
        let fm = FileManager.default
        let seed = fm.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent(seedName, isDirectory: true)
        // Tidies what the version of 14/12/2026 19:37 moved to the wrong place (paths cut 8 characters short).
        try? fm.removeItem(at: home.appendingPathComponent("oW-seed"))
        guard let walker = fm.enumerator(at: seed, includingPropertiesForKeys: [.isDirectoryKey]) else { return 0 }
        // The walker can name files under /private/var while the folder is /var: compare resolved path components.
        let root = seed.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        var moved = 0, failed = 0
        for case let url as URL in walker {
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory != true else { continue }
            let parts = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
            guard parts.count > root.count, Array(parts.prefix(root.count)) == root else {
                failed += 1
                if failed <= 3 { log("not under the seed folder: \(url.path)") }
                continue
            }
            let relative = parts.dropFirst(root.count).joined(separator: "/")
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
