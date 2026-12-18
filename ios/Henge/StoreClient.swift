// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import Network
import UIKit

/// The Store's side of the network: a Mac at home shares apps on the local network (boutique-zereth.py: the apps in
/// its ~/Claude-atelier/Boutique folder, and what World of Warcraft needs to start, prepared as copier-wow-henge.sh
/// prepares it). Zereth finds it by Bonjour (_zereth-boutique._tcp: its .local name, address and port are in the TXT
/// record), reads its catalogue and copies an app file by file, links included, out of sight (Caches/Store), then
/// moves it whole into Mac Apps (the game: into Documents/WoW-seed, which the game takes in when it starts). A copy cut
/// short resumes where it stopped: whole files are kept, a file begun goes on from its last byte (Range).
/// Nothing is sent to the Mac; only what it lists can be fetched.
@MainActor
final class StoreClient {
    static let shared = StoreClient()
    static let serviceType = "_zereth-boutique._tcp"

    struct Item {
        let id: String
        let kind: String
        let name: String
        let version: String
        let size: Int64
        let files: Int
        var isGame: Bool { kind == "game" }
    }

    enum Source {
        case searching
        case found(host: String)
        case none
    }

    private(set) var source: Source = .searching
    private(set) var items: [Item] = []
    private(set) var icons: [String: UIImage] = [:]
    /// Copies under way: what is already on the iPhone, and the whole.
    private(set) var copying: [String: (done: Int64, total: Int64)] = [:]
    /// The file being fetched for each copy, for its bytes received so far.
    private var current: [String: URLSessionTask] = [:]
    private(set) var failed: Set<String> = []
    var onChange: (() -> Void)?

    private var browser: NWBrowser?
    private var bases: [URL] = []
    private var base: URL?
    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 30
        c.timeoutIntervalForResource = 6 * 3600
        c.httpMaximumConnectionsPerHost = 4
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.urlCache = nil
        return URLSession(configuration: c)
    }()

    private func log(_ message: String) { HengeLog.log("store", message) }
    private func changed() { onChange?() }

    /// Where an app is put together before it takes its place in Mac Apps (out of Files' sight).
    private static var staging: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Store", isDirectory: true)
    }

    // MARK: finding the Mac

    /// The Store window opened: look for the Mac (again), or read its catalogue again.
    func start() {
        if browser != nil {
            refresh()
            return
        }
        source = .searching
        changed()
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: Self.serviceType, domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            var found: [URL] = []
            for r in results {
                guard case .bonjour(let txt) = r.metadata else { continue }
                let port = txt["port"] ?? "8790"
                for key in ["host", "ip"] {
                    if let h = txt[key], !h.isEmpty, let u = URL(string: "http://\(h):\(port)") { found.append(u) }
                }
            }
            MainActor.assumeIsolated { self?.found(found) }
        }
        b.stateUpdateHandler = { [weak self] state in
            guard case .failed(let error) = state else { return }
            MainActor.assumeIsolated {
                self?.log("Bonjour: \(error)")
                self?.browser?.cancel()
                self?.browser = nil
                self?.source = .none
                self?.changed()
            }
        }
        b.start(queue: .main)
        browser = b
        log("looking for a Mac sharing apps (\(Self.serviceType))")
        Task {
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            if case .searching = source {
                source = .none
                log("no Mac found yet")
                changed()
            }
        }
    }

    private func found(_ urls: [URL]) {
        guard !urls.isEmpty, urls != bases else { return }
        bases = urls
        log("a Mac shares apps: \(urls.map(\.absoluteString).joined(separator: ", "))")
        refresh()
    }

    /// The catalogue, from the first address of the Mac that answers.
    func refresh() {
        let tries = bases
        guard !tries.isEmpty else { return }
        Task {
            for url in tries {
                guard let c = try? await json(url.appendingPathComponent("catalogue")) else { continue }
                base = url
                use(c)
                return
            }
            log("the Mac didn't answer (\(tries.map(\.absoluteString).joined(separator: ", ")))")
            if items.isEmpty {
                source = .none
                changed()
            }
        }
    }

    private func use(_ c: [String: Any]) {
        let host = c["host"] as? String ?? "Mac"
        items = (c["apps"] as? [[String: Any]] ?? []).compactMap { a in
            guard let id = a["id"] as? String, let name = a["name"] as? String else { return nil }
            return Item(id: id, kind: a["kind"] as? String ?? "app", name: name, version: a["version"] as? String ?? "",
                        size: (a["size"] as? NSNumber)?.int64Value ?? 0, files: (a["files"] as? NSNumber)?.intValue ?? 0)
        }
        source = .found(host: host)
        log("catalogue of \(host): \(items.map(\.name).joined(separator: ", "))")
        changed()
        for item in items where icons[item.id] == nil { fetchIcon(item) }
    }

    private func fetchIcon(_ item: Item) {
        guard let base else { return }
        let url = base.appendingPathComponent("icon").appendingPathComponent(item.id)
        Task {
            if let answer = try? await session.data(from: url), (answer.1 as? HTTPURLResponse)?.statusCode == 200,
               let image = UIImage(data: answer.0) {
                icons[item.id] = image
            } else if item.isGame, let image = BureauUIView.gameIcon() {
                icons[item.id] = image
            }
            changed()
        }
    }

    private func json(_ url: URL) async throws -> [String: Any] {
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw StoreError.answer }
        return object
    }

    // MARK: what is on the iPhone

    /// An app brought in under the same name, or the game.
    func installed(_ item: Item) -> Bool {
        item.isGame ? WoWFiles.installed : FileManager.default.fileExists(atPath: MacAppsStore.folder.appendingPathComponent(item.id).path)
    }

    /// The Mac has another version than the iPhone (an app's CFBundleShortVersionString, the game's build).
    func outdated(_ item: Item) -> Bool {
        guard installed(item), !item.version.isEmpty else { return false }
        let here: String?
        if item.isGame {
            here = WoWFiles.homeURL.flatMap { Self.buildVersion($0.appendingPathComponent("Documents/.build.info")) }
                ?? Self.buildVersion(WoWFiles.seedURL.appendingPathComponent("Documents/.build.info"))
        } else {
            let plist = MacAppsStore.folder.appendingPathComponent(item.id).appendingPathComponent("Contents/Info.plist")
            here = NSDictionary(contentsOf: plist)?["CFBundleShortVersionString"] as? String
        }
        return here.map { $0 != item.version } ?? false
    }

    /// The active build's version in a .build.info (Blizzard's table: a header line, then a line per region).
    private static func buildVersion(_ url: URL) -> String? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        guard let head = lines.first?.split(separator: "|", omittingEmptySubsequences: false).map({ String($0.split(separator: "!").first ?? "") }) else { return nil }
        for line in lines.dropFirst() {
            let cells = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            let row = Dictionary(zip(head, cells), uniquingKeysWith: { a, _ in a })
            if row["Active"] == "1", let v = row["Version"], !v.isEmpty { return v }
        }
        return nil
    }

    /// Bytes on the iPhone so far for a copy under way, the file being fetched included.
    func progress(_ id: String) -> (done: Int64, total: Int64)? {
        guard let p = copying[id] else { return nil }
        return (min(p.done + (current[id]?.countOfBytesReceived ?? 0), p.total), p.total)
    }

    // MARK: copying

    func get(_ item: Item) {
        guard let base, copying[item.id] == nil else { return }
        failed.remove(item.id)
        copying[item.id] = (0, max(item.size, 1))
        log("\(item.name): copy from the Mac starts (\(ByteText.string(item.size)), \(item.files) files)")
        changed()
        Task {
            do {
                try await install(item, from: base)
                log("\(item.name): installed")
            } catch {
                failed.insert(item.id)
                log("\(item.name): copy stopped: \(error.localizedDescription)")
            }
            copying[item.id] = nil
            current[item.id] = nil
            MacAppsStore.shared.reload()
            BureauHub.shared.tick()
            changed()
        }
    }

    private func install(_ item: Item, from base: URL) async throws {
        let manifest = try await json(base.appendingPathComponent("manifest").appendingPathComponent(item.id))
        guard let entries = manifest["files"] as? [[String: Any]] else { throw StoreError.answer }
        let fm = FileManager.default
        let target = Self.staging.appendingPathComponent(item.id, isDirectory: true)
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        func safe(_ rel: String) -> Bool {
            !rel.isEmpty && !rel.hasPrefix("/") && !rel.split(separator: "/").contains("..")
        }
        let files = entries.filter { $0["l"] == nil }
        let links = entries.filter { $0["l"] != nil }
        let total = files.reduce(Int64(0)) { $0 + (($1["s"] as? NSNumber)?.int64Value ?? 0) }
        copying[item.id] = (0, max(total, 1))
        for f in files {
            guard let rel = f["p"] as? String, safe(rel) else { throw StoreError.answer }
            let size = (f["s"] as? NSNumber)?.int64Value ?? 0
            let url = base.appendingPathComponent("file").appendingPathComponent(item.id).appendingPathComponent(rel)
            try await fetch(url, item.id, size: size, executable: f["x"] as? Bool ?? false, to: target.appendingPathComponent(rel))
            if let p = copying[item.id] { copying[item.id] = (p.done + size, p.total) }
        }
        for l in links {
            guard let rel = l["p"] as? String, safe(rel), let to = l["l"] as? String else { throw StoreError.answer }
            let at = target.appendingPathComponent(rel)
            try fm.createDirectory(at: at.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.removeItem(at: at)
            try fm.createSymbolicLink(atPath: at.path, withDestinationPath: to)
        }
        // It takes its place whole once all of it is here: the game's files where the Mac's copy puts them (the game
        // takes them in when it starts), an app in Mac Apps over the one there (quit first: it runs from those files).
        let place = item.isGame ? WoWFiles.seedURL : MacAppsStore.folder.appendingPathComponent(item.id)
        if !item.isGame { BureauHub.shared.quitApp(at: place) }
        try fm.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: place.path) { try fm.removeItem(at: place) }
        try fm.moveItem(at: target, to: place)
    }

    /// One file: kept if it is already here whole, else fetched, from where a cut-short copy stopped.
    private func fetch(_ url: URL, _ id: String, size: Int64, executable: Bool, to dest: URL) async throws {
        let fm = FileManager.default
        func length(_ u: URL) -> Int64? { (try? fm.attributesOfItem(atPath: u.path)[.size] as? NSNumber)?.int64Value }
        if length(dest) == size, (try? fm.destinationOfSymbolicLink(atPath: dest.path)) == nil { return }
        try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        let part = dest.deletingLastPathComponent().appendingPathComponent(dest.lastPathComponent + ".part")
        var have = length(part) ?? 0
        if have > size {
            try? fm.removeItem(at: part)
            have = 0
        }
        if have < size || size == 0 {
            var request = URLRequest(url: url)
            if have > 0 { request.setValue("bytes=\(have)-", forHTTPHeaderField: "Range") }
            let catcher = TaskCatcher { [weak self] task in
                Task { @MainActor in self?.current[id] = task }
            }
            let (tmp, response) = try await session.download(for: request, delegate: catcher)
            current[id] = nil
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if code == 206, have > 0 {
                let out = try FileHandle(forWritingTo: part)
                defer { try? out.close() }
                try out.seekToEnd()
                let input = try FileHandle(forReadingFrom: tmp)
                defer { try? input.close() }
                while let chunk = try input.read(upToCount: 4 << 20), !chunk.isEmpty { try out.write(contentsOf: chunk) }
                try? fm.removeItem(at: tmp)
            } else if code == 200 {
                try? fm.removeItem(at: part)
                try fm.moveItem(at: tmp, to: part)
            } else {
                throw StoreError.status(code)
            }
        }
        guard length(part) == size else { throw StoreError.truncated(dest.lastPathComponent) }
        try? fm.removeItem(at: dest)
        try fm.moveItem(at: part, to: dest)
        if executable { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dest.path) }
    }

    /// Opens what the Store installed: its icon in the Dock.
    func open(_ item: Item) {
        BureauHub.shared.openDock { dock in
            item.isGame ? dock.key == "wow" : dock.app?.url.lastPathComponent == item.id
        }
    }
}

enum StoreError: LocalizedError {
    case answer, status(Int), truncated(String)

    var errorDescription: String? {
        switch self {
        case .answer: return "the Mac's answer couldn't be read"
        case .status(let code): return "the Mac answered \(code)"
        case .truncated(let name): return "\(name) came incomplete"
        }
    }
}

/// Hands over the task a download runs in, so its bytes received can be shown while it goes.
private final class TaskCatcher: NSObject, URLSessionTaskDelegate {
    private let made: (URLSessionTask) -> Void
    init(_ made: @escaping (URLSessionTask) -> Void) { self.made = made }
    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) { made(task) }
}
