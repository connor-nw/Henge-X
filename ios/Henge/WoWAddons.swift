// SPDX-License-Identifier: GPL-2.0-or-later
import CryptoKit
import Foundation

/// The game's add-ons updated on the iPhone, from where their authors publish them freely: their GitHub releases, or
/// WoWInterface (the id each add-on names in its .toc). Only the add-ons' own folders change (Interface/AddOns): their
/// settings are in WTF, which is never touched, and the folders replaced are kept (Library/previous-addons). An add-on
/// published only on CurseForge or Wago, which ask for an account's key, is updated from the .zip the user downloads from
/// there with the desk's browser: any .zip of Downloads that holds a newer version of an add-on here is an update.
enum WoWAddons {
    struct Update: Equatable, Sendable {
        /// The folder whose .toc speaks for the add-on.
        let folder: String
        let title: String
        let from: String
        let to: String
        let url: URL
        let md5: String?
    }

    struct State: Equatable, Sendable {
        var updates: [Update] = []
        /// Up to date, and without a source Zereth can read.
        var current: [String] = []
        var elsewhere: [String] = []
        /// Couldn't be told this time.
        var unknown: [String] = []
    }

    struct Failure: LocalizedError {
        let what: String
        var errorDescription: String? { what }
        init(_ what: String) { self.what = what }
    }

    /// The add-ons published on GitHub with the folder that speaks for each.
    private static let github = [
        "totalRP3": "Total-RP/Total-RP-3", "totalRP3_Extended": "Total-RP/Total-RP-3-Extended", "BetterFriendlist": "Hayato2846/BetterFriendlist",
        "MogIt": "WoW-MogIt/MogIt", "DBM-Core": "DeadlyBossMods/DeadlyBossMods", "DBM-Party-Midnight": "DeadlyBossMods/DBM-Dungeons",
        "DBM-PvP": "DeadlyBossMods/DBM-PvP", "ConsolePort": "seblindfors/ConsolePort",
        "WIM": "Legacy-of-Sylvanaar/wow-instant-messenger", "WeakAuras": "WeakAuras/WeakAuras2", "BigWigs": "BigWigsMods/BigWigs",
        "LittleWigs": "BigWigsMods/LittleWigs",
    ]

    private static func log(_ s: String) { HengeLog.log("addons", s) }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 25
        c.httpAdditionalHeaders = ["User-Agent": "Zereth"]
        return URLSession(configuration: c)
    }()

    static var folder: URL? { WoWFiles.homeURL?.appendingPathComponent("Documents/_\(WoWFiles.flavor)_/Interface/AddOns", isDirectory: true) }

    // MARK: what is here

    private struct Here {
        let folder: String
        let title: String
        let version: String
        let wowi: String?
        /// The add-ons it needs: a part of a bigger one names that one.
        let needs: [String]
    }

    /// A .toc's "## Name: value" lines, names in lower case.
    private static func toc(_ addon: URL) -> [String: String]? {
        let name = addon.lastPathComponent
        for file in ["\(name)_Mainline.toc", "\(name)_Standard.toc", "\(name).toc"] {
            if let d = try? Data(contentsOf: addon.appendingPathComponent(file)) { return fields(d) }
        }
        return nil
    }

    private static func fields(_ toc: Data) -> [String: String] {
        var out: [String: String] = [:]
        for line in String(decoding: toc, as: UTF8.self).split(whereSeparator: \.isNewline) where line.hasPrefix("##") {
            guard let c = line.firstIndex(of: ":") else { continue }
            out[line[..<c].dropFirst(2).trimmingCharacters(in: .whitespaces).lowercased()] = line[line.index(after: c)...].trimmingCharacters(in: .whitespaces)
        }
        return out
    }

    private static func here() -> [Here] {
        guard let folder, let list = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return [] }
        return list.sorted().compactMap { name in
            guard let t = toc(folder.appendingPathComponent(name)) else { return nil }
            // Colours ("|cff00ff00…|r") and images in a title.
            let title = (t["title"] ?? name).replacingOccurrences(of: "\\|c[0-9a-fA-F]{8}|\\|cn[^:]*:|\\|r|\\|T[^|]*\\|t|\\|A[^|]*\\|a", with: "", options: .regularExpression)
            return Here(folder: name, title: title.trimmingCharacters(in: .whitespaces), version: t["version"] ?? "", wowi: t["x-wowi-id"],
                        needs: ["dependencies", "requireddeps", "requireddep", "dependancies"].flatMap { (t[$0] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } })
        }
    }

    /// The version an update brought, by folder: what the source called it, as the .toc can say it otherwise.
    private static var ledgerURL: URL? { WoWFiles.homeURL?.appendingPathComponent("Library/addons.json") }
    private static func ledger() -> [String: [String: String]] {
        guard let u = ledgerURL, let d = try? Data(contentsOf: u) else { return [:] }
        return (try? JSONDecoder().decode([String: [String: String]].self, from: d)) ?? [:]
    }

    /// "v4.2.20-release" and "4.2.20" are the same version.
    static func plain(_ v: String) -> String {
        var s = v.lowercased().trimmingCharacters(in: .whitespaces)
        for end in ["-release", "-retail", "-mainline"] where s.hasSuffix(end) { s.removeLast(end.count) }
        if let f = s.first, "vr".contains(f), s.dropFirst().first?.isNumber == true { s.removeFirst() }
        return s
    }

    /// Whether b comes after a, number by number; versions that aren't numbers only need to differ.
    static func newer(_ b: String, than a: String) -> Bool {
        let x = plain(a), y = plain(b)
        if x == y { return false }
        func numbers(_ s: String) -> [Int]? {
            let p = s.split(whereSeparator: { ".-_ ".contains($0) }).map { Int($0) }
            return p.isEmpty || p.contains(nil) ? nil : p.compactMap { $0 }
        }
        guard let m = numbers(x), let n = numbers(y) else { return true }
        for i in 0..<max(m.count, n.count) {
            let p = i < m.count ? m[i] : 0, q = i < n.count ? n[i] : 0
            if p != q { return q > p }
        }
        return false
    }

    // MARK: what there is

    private struct Asset: Decodable {
        let name: String
        let browser_download_url: URL
    }
    private struct Release: Decodable {
        let tag_name: String
        let assets: [Asset]
    }
    /// The packager's list of a release's files, by the game each is for.
    private struct Manifest: Decodable {
        struct Entry: Decodable {
            struct Flavor: Decodable { let flavor: String }
            let filename: String
            let version: String?
            let nolib: Bool?
            let metadata: [Flavor]?
        }
        let releases: [Entry]
    }

    private static func json<T: Decodable>(_ url: URL, _: T.Type) async throws -> T {
        let (d, r) = try await session.data(from: url)
        let code = (r as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw Failure("\(url.host ?? "") \(code)") }
        return try JSONDecoder().decode(T.self, from: d)
    }

    /// The file for the retail game in a repository's latest release, nil when it has none.
    private static func latest(github repo: String) async throws -> (version: String, url: URL)? {
        let r = try await json(URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!, Release.self)
        if let list = r.assets.first(where: { $0.name == "release.json" }), let m = try? await json(list.browser_download_url, Manifest.self),
           let e = m.releases.first(where: { $0.nolib != true && ($0.metadata ?? []).contains { $0.flavor == "mainline" } }),
           let a = r.assets.first(where: { $0.name == e.filename }) { return (e.version ?? r.tag_name, a.browser_download_url) }
        let zips = r.assets.filter { a in
            let n = a.name.lowercased()
            return n.hasSuffix(".zip") && !["nolib", "classic", "bcc", "wrath", "cata", "mists", "vanilla"].contains { n.contains($0) }
        }
        return zips.first.map { (r.tag_name, $0.browser_download_url) }
    }

    private struct Interface: Decodable {
        let UID: String
        let UIVersion: String
        let UIDownload: URL
        let UIMD5: String?
    }

    /// Asks each add-on's source for its latest version.
    static func check() async -> State {
        let all = here(), known = ledger()
        var state = State()
        var asked: [(Here, String?)] = []
        for a in all where github[a.folder] != nil || (a.wowi != nil && a.needs.isEmpty) { asked.append((a, github[a.folder])) }
        // One question for all of WoWInterface's.
        // A part of a bigger add-on can carry its id: only the one that speaks for it counts.
        let owned = Set(asked.filter { $0.1 != nil }.compactMap(\.0.wowi))
        asked.removeAll { $0.1 == nil && owned.contains($0.0.wowi ?? "") }
        let ids = Set(asked.compactMap { $0.0.wowi }).filter { !$0.isEmpty && $0.allSatisfy(\.isNumber) }.sorted()
        var interface: [String: Interface] = [:]
        if !ids.isEmpty {
            do {
                for i in try await json(URL(string: "https://api.mmoui.com/v3/game/WOW/filedetails/\(ids.joined(separator: ",")).json")!, [Interface].self) { interface[i.UID] = i }
            } catch { log("WoWInterface: \(error.localizedDescription)") }
        }
        for (a, repo) in asked {
            var found: (version: String, url: URL, md5: String?)?
            if let repo {
                do { found = try await latest(github: repo).map { ($0.version, $0.url, nil) } } catch { log("\(a.folder): \(repo): \(error.localizedDescription)") }
            }
            if found == nil, let i = a.wowi.flatMap({ interface[$0] }), i.UIDownload.scheme == "https" { found = (i.UIVersion, i.UIDownload, i.UIMD5) }
            guard let found else { state.unknown.append(a.title); continue }
            // What an update wrote down, while the .toc is still that update's.
            let mine = known[a.folder].flatMap { $0["toc"] == a.version ? $0["version"] : nil } ?? a.version
            if newer(found.version, than: mine) {
                state.updates.append(Update(folder: a.folder, title: a.title, from: mine, to: found.version, url: found.url, md5: found.md5))
            } else { state.current.append(a.title) }
            log("\(a.folder): \(mine) here, \(found.version) at \(found.url.host ?? "?")")
        }
        // What was downloaded by hand.
        let updating = Set(state.updates.map(\.folder))
        for (folder, found) in downloads(for: all) where !updating.contains(folder) {
            guard let a = all.first(where: { $0.folder == folder }) else { continue }
            state.updates.append(Update(folder: folder, title: a.title, from: a.version, to: found.version, url: found.url, md5: nil))
            log("\(folder): \(a.version) here, \(found.version) in Downloads")
        }
        // The rest: parts of the ones above (they need another add-on), or add-ons with no free source.
        let spoken = Set(asked.map(\.0.folder)), own = ["DuoRP", "SPKeyboard", "SPMovie"]
        state.elsewhere = all.filter { a in
            !spoken.contains(a.folder) && spoken.isDisjoint(with: a.needs) && !a.folder.hasPrefix("DBM-") && !a.folder.hasPrefix("!") && !own.contains(a.folder)
                && (a.wowi.map { !owned.contains($0) } ?? true)
        }.map(\.title)
        log("\(state.updates.count) to update, \(state.current.count) up to date, \(state.unknown.count) unknown; elsewhere: \(state.elsewhere.joined(separator: ", "))")
        return state
    }

    /// The newest .zip of Downloads for each add-on here that it has a newer version of.
    private static func downloads(for all: [Here]) -> [String: (version: String, url: URL)] {
        var out: [String: (version: String, url: URL)] = [:]
        guard let folder = BureauHub.home?.appendingPathComponent("Downloads") else { return out }
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension.lowercased() == "zip" {
            guard let zip = try? ZipFile(Data(contentsOf: file, options: .alwaysMapped)) else { continue }
            for a in all where a.needs.isEmpty || !zip.names.contains(where: { n in a.needs.contains { n.hasPrefix($0 + "/") } }) {
                guard let name = ["\(a.folder)/\(a.folder)_Mainline.toc", "\(a.folder)/\(a.folder)_Standard.toc", "\(a.folder)/\(a.folder).toc"].first(where: { zip.names.contains($0) }),
                      let d = try? zip.read(name), let v = fields(d)["version"], newer(v, than: out[a.folder]?.version ?? a.version) else { continue }
                out[a.folder] = (v, file)
            }
        }
        return out
    }

    // MARK: putting one in

    static func install(_ u: Update) async throws {
        let fm = FileManager.default
        guard let folder, let home = WoWFiles.homeURL else { throw Failure("the game isn't here") }
        let d: Data
        if u.url.isFileURL { d = try Data(contentsOf: u.url) } else {
            let (body, r) = try await session.data(from: u.url)
            guard (r as? HTTPURLResponse)?.statusCode == 200 else { throw Failure("\(u.url.host ?? "") \((r as? HTTPURLResponse)?.statusCode ?? 0)") }
            d = body
        }
        if let md5 = u.md5, md5.count == 32, Insecure.MD5.hash(data: d).map({ String(format: "%02x", $0) }).joined() != md5.lowercased() { throw Failure("the file is damaged") }
        let staging = home.appendingPathComponent("tmp/addon-\(u.folder)", isDirectory: true)
        try? fm.removeItem(at: staging)
        defer { try? fm.removeItem(at: staging) }
        try ZipFile(d).unpack(to: staging)
        let brought = try fm.contentsOfDirectory(atPath: staging.path).filter { toc(staging.appendingPathComponent($0)) != nil }
        guard brought.contains(u.folder) else { throw Failure("the file isn't this add-on") }
        // The folders replaced are kept until the next update of the same add-on.
        let kept = home.appendingPathComponent("Library/previous-addons", isDirectory: true)
        try fm.createDirectory(at: kept, withIntermediateDirectories: true)
        for name in brought {
            let place = folder.appendingPathComponent(name), old = kept.appendingPathComponent(name)
            try? fm.removeItem(at: old)
            if fm.fileExists(atPath: place.path) { try fm.moveItem(at: place, to: old) }
            do { try fm.moveItem(at: staging.appendingPathComponent(name), to: place) } catch {
                try? fm.moveItem(at: old, to: place)
                throw error
            }
        }
        var l = ledger()
        l[u.folder] = ["version": u.to, "toc": toc(folder.appendingPathComponent(u.folder))?["version"] ?? ""]
        if let url = ledgerURL { try? JSONEncoder().encode(l).write(to: url, options: .atomic) }
        log("\(u.folder): \(u.from) -> \(u.to), \(brought.count) folders")
    }
}

/// A .zip: stored and deflated files, which is all add-ons use.
struct ZipFile {
    struct Failure: LocalizedError {
        var errorDescription: String? { "the .zip can't be read" }
    }

    private struct Entry {
        let name: String
        let method: Int, packed: Int, size: Int, at: Int
    }

    private let data: Data
    private let entries: [Entry]
    let names: Set<String>

    private static func number(_ d: Data, _ at: Int, _ count: Int) throws -> Int {
        guard at >= 0, at + count <= d.count else { throw Failure() }
        return (0..<count).reduce(0) { $0 | Int(d[d.startIndex + at + $1]) << (8 * $1) }
    }

    init(_ d: Data) throws {
        // The end record, after which there is at most a comment.
        guard d.count >= 22, let end = try stride(from: d.count - 22, through: max(0, d.count - 22 - 65535), by: -1).first(where: {
            try Self.number(d, $0, 4) == 0x0605_4B50
        }) else { throw Failure() }
        var p = try Self.number(d, end + 16, 4), list: [Entry] = []
        for _ in 0..<(try Self.number(d, end + 10, 2)) {
            guard try Self.number(d, p, 4) == 0x0201_4B50 else { throw Failure() }
            let n = try Self.number(d, p + 28, 2)
            guard p + 46 + n <= d.count else { throw Failure() }
            let name = String(decoding: d[(d.startIndex + p + 46)..<(d.startIndex + p + 46 + n)], as: UTF8.self).replacingOccurrences(of: "\\", with: "/")
            list.append(Entry(name: name, method: try Self.number(d, p + 10, 2), packed: try Self.number(d, p + 20, 4), size: try Self.number(d, p + 24, 4),
                              at: try Self.number(d, p + 42, 4)))
            let more = try Self.number(d, p + 30, 2) + Self.number(d, p + 32, 2)
            p += 46 + n + more
        }
        data = d
        entries = list
        names = Set(list.map(\.name))
    }

    private func read(_ e: Entry) throws -> Data {
        guard try Self.number(data, e.at, 4) == 0x0403_4B50 else { throw Failure() }
        let start = try e.at + 30 + Self.number(data, e.at + 26, 2) + Self.number(data, e.at + 28, 2)
        guard start + e.packed <= data.count else { throw Failure() }
        let body = data.subdata(in: (data.startIndex + start)..<(data.startIndex + start + e.packed))
        let out: Data
        switch e.method {
        case 0: out = body
        case 8: out = e.size == 0 ? Data() : try (body as NSData).decompressed(using: .zlib) as Data
        default: throw Failure()
        }
        guard out.count == e.size else { throw Failure() }
        return out
    }

    func read(_ name: String) throws -> Data {
        guard let e = entries.first(where: { $0.name == name }) else { throw Failure() }
        return try read(e)
    }

    func unpack(to folder: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for e in entries {
            let parts = e.name.split(separator: "/")
            // Nothing may land outside the folder.
            guard !e.name.hasPrefix("/"), !parts.isEmpty, !parts.contains("..") else { throw Failure() }
            let to = parts.reduce(folder) { $0.appendingPathComponent(String($1)) }
            if e.name.hasSuffix("/") {
                try fm.createDirectory(at: to, withIntermediateDirectories: true)
                continue
            }
            try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try autoreleasepool { try read(e).write(to: to) }
        }
    }
}
