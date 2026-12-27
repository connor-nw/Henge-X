// SPDX-License-Identifier: GPL-2.0-or-later
import CryptoKit
import Foundation

/// World of Warcraft updated on the iPhone, from Blizzard itself: no computer, no Battle.net app, no account (Blizzard's
/// version service and its CDN are public; the game signs in by itself). An update is the client alone (the arm64 half of
/// the Mac's), the build's configs and .build.info: the game streams its data as it plays. The settings, the add-ons and
/// the data here aren't touched: what is downloaded goes through Documents/WoW-seed, which WoWFiles takes in when the
/// game next starts, keeping the client it replaces (WoWFiles.restorePrevious).
///
/// The formats are Blizzard's TACT (wowdev.wiki/TACT): version tables, "key = value" configs named by their MD5, BLTE
/// (blobs in chunks, each with its MD5), the install manifest (the files outside the game's storage, by tags) and the
/// encoding table (a file's content key to the key it is stored under). Everything is checked by those MD5s, from the
/// build's config, whose name came over TLS, down to the client.
enum BlizzardGame {
    static let product = "wow"

    /// The build Blizzard's servers want players of a region to have.
    struct Live: Equatable, Sendable {
        let region: String
        let version: String
        let buildConfig: String
        let cdnConfig: String
        let keyRing: String
        let path: String
        let hosts: [String]
    }

    struct Failure: LocalizedError {
        let what: String
        var errorDescription: String? { what }
        init(_ what: String) { self.what = what }
    }

    private static func log(_ s: String) { HengeLog.log("blizzard", s) }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 25
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: c)
    }()

    // MARK: tables and configs

    /// A "Name!TYPE:n|..." table, one dictionary a line.
    static func table(_ text: String) -> [[String: String]] {
        let lines = text.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.hasPrefix("#") }
        guard let head = lines.first?.split(separator: "|", omittingEmptySubsequences: false).map({ String($0.prefix { $0 != "!" }) }) else { return [] }
        return lines.dropFirst().map { line in
            Dictionary(zip(head, line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)), uniquingKeysWith: { a, _ in a })
        }
    }

    private static func config(_ data: Data) -> [String: [String]] {
        var out: [String: [String]] = [:]
        for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
            guard let r = line.range(of: " = ") else { continue }
            out[String(line[..<r.lowerBound])] = line[r.upperBound...].split(separator: " ").map(String.init)
        }
        return out
    }

    private static func md5(_ d: Data) -> Data { Data(Insecure.MD5.hash(data: d)) }
    private static func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }
    private static func isKey(_ s: String) -> Bool { s.count == 32 && s.allSatisfy(\.isHexDigit) }
    private static func bytes(_ s: String) -> Data {
        var out = Data(), i = s.startIndex
        while i < s.endIndex, let j = s.index(i, offsetBy: 2, limitedBy: s.endIndex) {
            out.append(UInt8(s[i..<j], radix: 16) ?? 0)
            i = j
        }
        return out
    }
    private static func big(_ d: Data, _ at: Int, _ n: Int) -> Int {
        d[(d.startIndex + at)..<(d.startIndex + at + n)].reduce(0) { $0 << 8 | Int($1) }
    }

    // MARK: the servers

    static func live(region: String) async throws -> Live {
        let base = "https://\(region).version.battle.net/v2/products/\(product)/"
        func rows(_ what: String) async throws -> [[String: String]] {
            let (d, r) = try await session.data(from: URL(string: base + what)!)
            guard (r as? HTTPURLResponse)?.statusCode == 200 else { throw Failure("version service: \((r as? HTTPURLResponse)?.statusCode ?? 0)") }
            return table(String(decoding: d, as: UTF8.self))
        }
        async let a = rows("versions")
        async let b = rows("cdns")
        let (versions, cdns) = try await (a, b)
        guard let v = versions.first(where: { $0["Region"] == region }), let c = cdns.first(where: { $0["Name"] == region }),
              let version = v["VersionsName"], let build = v["BuildConfig"], let cdn = v["CDNConfig"], let path = c["Path"],
              isKey(build), isKey(cdn), !version.isEmpty,
              path.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "/_-".contains($0)) }) else { throw Failure("version service: no build for \(region)") }
        // Over TLS only, as iOS wants it.
        var hosts = (c["Servers"] ?? "").split(separator: " ").compactMap { URL(string: String($0)) }.filter { $0.scheme == "https" }.compactMap(\.host)
        for h in ["level3.ssl.blizzard.com", "blzddist1-a.akamaihd.net"] where !hosts.contains(h) { hosts.append(h) }
        return Live(region: region, version: version, buildConfig: build, cdnConfig: cdn, keyRing: v["KeyRing"] ?? "", path: path, hosts: hosts)
    }

    private static func request(_ live: Live, _ host: String, _ kind: String, _ key: String, _ range: Range<Int>?) -> URLRequest {
        var r = URLRequest(url: URL(string: "https://\(host)/\(live.path)/\(kind)/\(key.prefix(2))/\(key.dropFirst(2).prefix(2))/\(key)")!)
        if let range { r.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range") }
        return r
    }

    /// A file of the CDN, or a part of it, from the first server that has it.
    private static func fetch(_ live: Live, _ kind: String, _ key: String, range: Range<Int>? = nil) async throws -> Data {
        var last: Error = Failure("no server")
        for host in live.hosts + live.hosts {
            try Task.checkCancellation()
            do {
                let (d, r) = try await session.data(for: request(live, host, kind, key, range))
                let code = (r as? HTTPURLResponse)?.statusCode ?? 0
                guard code == (range == nil ? 200 : 206), range == nil || d.count == range!.count else { throw Failure("\(kind) \(key.prefix(8)): \(code)") }
                return d
            } catch {
                last = error
            }
        }
        throw last
    }

    private static func config(_ live: Live, _ key: String) async throws -> Data {
        let d = try await fetch(live, "config", key)
        guard hex(md5(d)) == key.lowercased() else { throw Failure("config \(key.prefix(8)): damaged") }
        return d
    }

    /// The client, as big as it is, on disk: its bytes so far are told as it comes.
    private static func download(_ live: Live, _ key: String, to file: URL, size: Int, _ progress: @escaping @Sendable (Int64) -> Void) async throws {
        var last: Error = Failure("no server")
        for host in live.hosts {
            try Task.checkCancellation()
            do {
                let box = DownloadBox()
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                        let task = session.downloadTask(with: request(live, host, "data", key, nil)) { url, r, error in
                            box.watch?.cancel()
                            do {
                                if let error { throw error }
                                let code = (r as? HTTPURLResponse)?.statusCode ?? 0
                                guard code == 200, let url else { throw Failure("client: \(code)") }
                                try? FileManager.default.removeItem(at: file)
                                try FileManager.default.moveItem(at: url, to: file)
                                c.resume()
                            } catch { c.resume(throwing: error) }
                        }
                        box.start(task) { progress($0) }
                    }
                } onCancel: { box.task?.cancel() }
                return
            } catch {
                if Task.isCancelled { throw CancellationError() }
                last = error
            }
        }
        throw last
    }

    private final class DownloadBox: @unchecked Sendable {
        var task: URLSessionDownloadTask?
        var watch: Task<Void, Never>?
        func start(_ t: URLSessionDownloadTask, _ tell: @escaping @Sendable (Int64) -> Void) {
            task = t
            watch = Task.detached {
                while !Task.isCancelled {
                    tell(t.countOfBytesReceived)
                    try? await Task.sleep(nanoseconds: 200_000_000)
                }
            }
            t.resume()
        }
    }

    // MARK: BLTE

    private struct Chunk {
        /// Where it starts in the blob, its length there (with its mode's letter), its length decoded and its MD5.
        let at: Int, stored: Int, decoded: Int
        let sum: Data?
    }

    /// The chunks of a blob, from its beginning (its whole header at least); the blob's key is the header's MD5.
    private static func chunks(_ d: Data, key: Data, whole: Int) throws -> [Chunk] {
        guard d.count >= 12, d.prefix(4) == Data("BLTE".utf8) else { throw Failure("not a BLTE blob") }
        let head = big(d, 4, 4)
        if head == 0 {
            guard d.count == whole, md5(d) == key else { throw Failure("a blob is damaged") }
            return [Chunk(at: 8, stored: whole - 8, decoded: -1, sum: nil)]
        }
        let n = big(d, 9, 3)
        guard head <= d.count, 12 + 24 * n <= head, md5(Data(d.prefix(head))) == key else { throw Failure("a blob's header is damaged") }
        var at = head
        return try (0..<n).map { i in
            let e = 12 + 24 * i, stored = big(d, e, 4)
            defer { at += stored }
            guard stored > 0, at + stored <= whole else { throw Failure("a blob is cut short") }
            return Chunk(at: at, stored: stored, decoded: big(d, e + 4, 4), sum: Data(d[(d.startIndex + e + 8)..<(d.startIndex + e + 24)]))
        }
    }

    private static func decode(_ c: Data, sum: Data?) throws -> Data {
        if let sum, md5(c) != sum { throw Failure("a chunk is damaged") }
        switch c.first {
        case UInt8(ascii: "N"): return Data(c.dropFirst())
        // zlib: a 2-byte header, then the deflate stream Foundation reads.
        case UInt8(ascii: "Z"): return try (Data(c.dropFirst(3)) as NSData).decompressed(using: .zlib) as Data
        default: throw Failure("a chunk of a kind Zereth can't read")
        }
    }

    private static func decode(_ blob: Data, key: Data) throws -> Data {
        var out = Data()
        for c in try chunks(blob, key: key, whole: blob.count) {
            try autoreleasepool { out.append(try decode(blob.subdata(in: (blob.startIndex + c.at)..<(blob.startIndex + c.at + c.stored)), sum: c.sum)) }
        }
        return out
    }

    // MARK: the client's keys

    /// The client's content key and size in the install manifest: the Mac's, for this region.
    private static func client(in d: Data, region: String) throws -> (key: Data, size: Int) {
        guard d.count > 10, d.prefix(2) == Data("IN".utf8), big(d, 3, 1) == 16 else { throw Failure("the install manifest can't be read") }
        let tagCount = big(d, 4, 2), count = big(d, 6, 4), mask = (count + 7) / 8
        var p = d.startIndex + 10
        func word() throws -> String {
            guard let e = d[p...].firstIndex(of: 0) else { throw Failure("the install manifest is cut short") }
            defer { p = e + 1 }
            return String(decoding: d[p..<e], as: UTF8.self)
        }
        var tags: [String: Data] = [:]
        for _ in 0..<tagCount {
            let name = try word()
            guard p + 2 + mask <= d.endIndex else { throw Failure("the install manifest is cut short") }
            tags[name.lowercased()] = Data(d[(p + 2)..<(p + 2 + mask)])
            p += 2 + mask
        }
        func has(_ tag: String, _ i: Int) -> Bool { tags[tag].map { $0[i / 8] & (0x80 >> (i % 8)) != 0 } ?? false }
        for i in 0..<count {
            let name = try word()
            guard p + 20 <= d.endIndex else { throw Failure("the install manifest is cut short") }
            let key = Data(d[p..<(p + 16)]), size = big(Data(d[(p + 16)..<(p + 20)]), 0, 4)
            p += 20
            if name.replacingOccurrences(of: "\\", with: "/").lowercased() == "world of warcraft.app/contents/macos/world of warcraft",
               has("osx", i), has("arm64", i), has(region, i), !has("alternate", i) { return (key, size) }
        }
        throw Failure("this build has no Mac client")
    }

    /// The key the client is stored under, from the encoding table: 200 MB, of which a megabyte is read (its header, the
    /// index of its pages, then the page the key is in, which the index's MD5 checks).
    private static func stored(_ content: Data, live: Live, encoding key: String, size: Int) async throws -> Data {
        let start = try await fetch(live, "data", key, range: 0..<min(size, 65536))
        let parts = try chunks(start, key: bytes(key), whole: size)
        func read(_ from: Int, _ n: Int) async throws -> Data {
            var out = Data(), at = 0
            for c in parts {
                guard c.decoded >= 0 else { throw Failure("the encoding table is in one piece") }
                let a = max(from, at), b = min(from + n, at + c.decoded)
                if a < b {
                    let mode = try await fetch(live, "data", key, range: c.at..<(c.at + 1))
                    if mode.first == UInt8(ascii: "N") {
                        out.append(try await fetch(live, "data", key, range: (c.at + 1 + a - at)..<(c.at + 1 + b - at)))
                    } else {
                        out.append(try decode(try await fetch(live, "data", key, range: c.at..<(c.at + c.stored)), sum: c.sum)[(a - at)..<(b - at)])
                    }
                }
                at += c.decoded
            }
            guard out.count == n else { throw Failure("the encoding table is cut short") }
            return out
        }
        let head = try await read(0, 22)
        guard head.prefix(2) == Data("EN".utf8), big(head, 3, 1) == 16, big(head, 4, 1) == 16 else { throw Failure("the encoding table can't be read") }
        let page = big(head, 5, 2) * 1024, pages = big(head, 9, 4), index = 22 + big(head, 18, 4)
        guard page > 0, pages > 0, pages < 1 << 20 else { throw Failure("the encoding table can't be read") }
        let list = try await read(index, pages * 32)
        // The last page whose first key isn't after ours.
        var low = 0, high = pages
        while low + 1 < high {
            let mid = (low + high) / 2
            if list[(mid * 32)..<(mid * 32 + 16)].lexicographicallyPrecedes(content) || list[(mid * 32)..<(mid * 32 + 16)].elementsEqual(content) { low = mid } else { high = mid }
        }
        let d = try await read(index + pages * 32 + low * page, page)
        guard md5(d).elementsEqual(list[(low * 32 + 16)..<(low * 32 + 32)]) else { throw Failure("the encoding table is damaged") }
        var p = 0
        while p + 38 <= d.count {
            let n = big(d, p, 1)
            if n == 0 { break }
            if d[(p + 6)..<(p + 22)].elementsEqual(content) { return Data(d[(p + 22)..<(p + 38)]) }
            p += 22 + 16 * n
        }
        throw Failure("the client isn't in the encoding table")
    }

    /// The arm64 half of a universal program, as it is in the file (all of it when it is only that).
    private static func arm64(_ d: Data) throws -> Data {
        let magic = big(d, 0, 4)
        if magic == 0xCFFA_EDFE { return d }
        guard magic == 0xCAFE_BABE else { throw Failure("the client isn't a Mac program") }
        for i in 0..<min(big(d, 4, 4), 8) where big(d, 8 + 20 * i, 4) == 0x0100_000C {
            let at = big(d, 16 + 20 * i, 4), n = big(d, 20 + 20 * i, 4)
            guard at + n <= d.count else { break }
            return d.subdata(in: (d.startIndex + at)..<(d.startIndex + at + n))
        }
        throw Failure("the client has no arm64 half")
    }

    // MARK: an update

    /// .build.info with the new build in its active line, its other columns as they are.
    static func buildInfo(_ old: String, for live: Live) -> String? {
        var lines = old.components(separatedBy: "\n")
        guard let head = lines.first?.split(separator: "|", omittingEmptySubsequences: false).map({ String($0.prefix { $0 != "!" }) }),
              let active = head.firstIndex(of: "Active") else { return nil }
        let new = ["Build Key": live.buildConfig, "CDN Key": live.cdnConfig, "Version": live.version, "KeyRing": live.keyRing, "CDN Path": live.path]
        for i in lines.indices.dropFirst() {
            var cells = lines[i].split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard cells.count == head.count, cells[active] == "1" else { continue }
            if let p = head.firstIndex(of: "Product"), cells[p] != product { continue }
            for (name, value) in new { if let c = head.firstIndex(of: name) { cells[c] = value } }
            lines[i] = cells.joined(separator: "|")
            return lines.joined(separator: "\n")
        }
        return nil
    }

    /// Downloads a build into `folder`, laid out as WoWFiles' home. `info` is the .build.info here; `progress` has the
    /// bytes that came and all there are.
    static func download(_ live: Live, info: String, into folder: URL, progress: @escaping @Sendable (Int64, Int64) -> Void) async throws {
        let fm = FileManager.default
        try? fm.removeItem(at: folder)
        guard let newInfo = buildInfo(info, for: live) else { throw Failure(".build.info here can't be read") }
        let documents = folder.appendingPathComponent("Documents")
        var keys = [live.buildConfig, live.cdnConfig]
        if isKey(live.keyRing) { keys.append(live.keyRing) }
        var build: [String: [String]] = [:]
        for (i, key) in keys.enumerated() {
            let d = try await config(live, key)
            if i == 0 { build = config(d) }
            let to = documents.appendingPathComponent("Data/config/\(key.prefix(2))/\(key.dropFirst(2).prefix(2))/\(key)")
            try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try d.write(to: to)
        }
        guard let install = build["install"], install.count == 2, let encoding = build["encoding"], encoding.count == 2,
              let encodingSize = build["encoding-size"]?.last.flatMap({ Int($0) }), isKey(install[1]), isKey(encoding[1]) else { throw Failure("the build's config can't be read") }
        let manifest = try decode(try await fetch(live, "data", install[1]), key: bytes(install[1]))
        guard hex(md5(manifest)) == install[0] else { throw Failure("the install manifest is damaged") }
        let client = try client(in: manifest, region: live.region)
        let key = try await stored(client.key, live: live, encoding: encoding[1], size: encodingSize)
        log("\(live.version): client \(hex(client.key).prefix(8)), stored as \(hex(key).prefix(8)), \(client.size) bytes")

        let blob = folder.appendingPathComponent("client.blte")
        let total = Int64(client.size)
        try await download(live, hex(key), to: blob, size: client.size) { progress(min($0, total), total) }
        try Task.checkCancellation()
        let whole = try decode(try Data(contentsOf: blob, options: .alwaysMapped), key: key)
        guard whole.count == client.size, md5(whole) == client.key else { throw Failure("the client is damaged") }
        let to = folder.appendingPathComponent("Library/spgames/wow-\(WoWFiles.flavor)")
        try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        try arm64(whole).write(to: to)
        try fm.removeItem(at: blob)
        try Data(newInfo.utf8).write(to: documents.appendingPathComponent(".build.info"))
        progress(total, total)
        log("\(live.version): downloaded and whole")
    }

    /// The region and .build.info of the game here: what waits in the seed, else its home's.
    static func here() -> (region: String, info: String, version: String)? {
        for url in [WoWFiles.seedURL, WoWFiles.homeURL].compactMap({ $0 }) {
            guard let text = try? String(contentsOf: url.appendingPathComponent("Documents/.build.info"), encoding: .utf8),
                  let row = table(text).first(where: { $0["Active"] == "1" && ($0["Product"] ?? product) == product }) else { continue }
            return (row["Branch"] ?? "eu", text, row["Version"] ?? "")
        }
        return nil
    }

    /// For tests (BureauRemote): the live build downloaded apart, and compared with the game here when it is the same build.
    static func verify() async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("wow-verify", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            guard let here = here(), let home = WoWFiles.homeURL else { throw Failure("the game isn't here") }
            let live = try await live(region: here.region)
            log("live \(live.version), here \(here.version)")
            try await download(live, info: here.info, into: folder) { _, _ in }
            guard live.version == here.version else { return log("another build than the game's here: nothing to compare") }
            for path in ["Library/spgames/wow-\(WoWFiles.flavor)", "Documents/.build.info", "Documents/Data/config/\(live.buildConfig.prefix(2))/\(live.buildConfig.dropFirst(2).prefix(2))/\(live.buildConfig)"] {
                let a = try? Data(contentsOf: folder.appendingPathComponent(path), options: .alwaysMapped)
                let b = [WoWFiles.seedURL, home].lazy.compactMap { try? Data(contentsOf: $0.appendingPathComponent(path), options: .alwaysMapped) }.first
                log("\(path): \(a != nil && a == b ? "the same as the game's here" : "differs (\(a?.count ?? -1) and \(b?.count ?? -1) bytes)")")
            }
        } catch { log("verification stopped: \(error.localizedDescription)") }
    }
}
