// SPDX-License-Identifier: GPL-2.0-or-later
import AppleArchive
import Foundation
import System
import UIKit

/// The Store's side of the files: a folder of the user's own in iCloud Drive (or any place the Files app reaches, such
/// as Google Drive), chosen once on the iPhone and kept as a bookmark. A Mac publishes into it (tools/store,
/// publier-boutique.py): catalogue.json, an Apple Archive per app (apps/<id>.aar) and its icon (icons/<id>.png).
/// Zereth reads the catalogue, has iOS bring an archive down when it is asked for (a coordinated read: iCloud downloads
/// what isn't on the iPhone yet), unpacks it out of sight (Caches/Store), then moves it whole into Mac Apps (the game:
/// into Documents/WoW-seed, which the game takes in when it starts). No server: it works wherever the iPhone reaches
/// the folder's cloud, and the Mac can be off.
@MainActor
final class StoreClient {
    static let shared = StoreClient()
    private static let bookmarkKey = "store.folder"

    struct Item {
        let id: String
        let kind: String
        let name: String
        let version: String
        /// Bytes once unpacked, and of the archive to download.
        let size: Int64
        let archive: String
        let archiveSize: Int64
        let icon: String?
        var isGame: Bool { kind == "game" }
    }

    enum Source {
        case noFolder
        case reading(folder: String)
        case found(folder: String)
        case failed(folder: String, missing: Bool)
    }

    enum Phase {
        case downloading, unpacking
    }

    private(set) var source: Source = .noFolder
    private(set) var items: [Item] = []
    private(set) var icons: [String: UIImage] = [:]
    /// Copies under way: what they are doing, the bytes unpacked so far and the whole.
    private(set) var copying: [String: (phase: Phase, done: Int64, total: Int64)] = [:]
    private(set) var failed: Set<String> = []
    /// The read of each download under way, to stop it; downloads stopped while they unpack.
    private var coordinators: [String: NSFileCoordinator] = [:]
    private var cancelled: Set<String> = []
    /// Redraws the Store smoothly while a download has no measure (its bar goes along the track).
    private var ticker: Task<Void, Never>?
    /// Apps whose two versions are in the log already.
    private var told: Set<String> = []
    var onChange: (() -> Void)?

    private var folder: URL?
    private var reading = false
    /// When the catalogue was last read: iCloud can bring a newer one minutes after the Mac published it.
    private var lastRead = Date.distantPast

    private func log(_ message: String) { HengeLog.log("store", message) }
    private func changed() { onChange?() }

    /// Where an app is put together before it takes its place in Mac Apps (out of Files' sight).
    private static var staging: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Store", isDirectory: true)
    }

    // MARK: the folder

    /// The Store window opened: read the catalogue (again).
    func start() { refresh() }

    /// Asks the iPhone for the folder (the Files app's folder picker, shown by BureauScreen).
    func chooseFolder() {
        log("choosing the Store's folder on the iPhone")
        NotificationCenter.default.post(name: BureauHub.phoneAction, object: "storeFolder")
    }

    /// The folder chosen on the iPhone: kept as a bookmark, then read.
    func use(folder url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        do {
            let data = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            UserDefaults.standard.set(data, forKey: Self.bookmarkKey)
            log("folder chosen: \(url.path) (access \(scoped ? "granted" : "already open"))")
        } catch {
            log("folder chosen, but it couldn't be kept for later: \(error.localizedDescription)")
        }
        if let old = folder, old != url { old.stopAccessingSecurityScopedResource() }
        folder = url
        items = []
        icons = [:]
        failed = []
        refresh()
    }

    /// The folder kept from last time, opened for reading.
    private func resolve() -> URL? {
        if let folder { return folder }
        guard let data = UserDefaults.standard.data(forKey: Self.bookmarkKey) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else {
            log("the Store's folder can no longer be found: it must be chosen again")
            return nil
        }
        _ = url.startAccessingSecurityScopedResource()
        if stale, let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(fresh, forKey: Self.bookmarkKey)
        }
        folder = url
        return url
    }

    /// The folder's name as the Files app shows it.
    private static func displayName(_ url: URL) -> String {
        (try? url.resourceValues(forKeys: [.localizedNameKey]))?.localizedName ?? url.lastPathComponent
    }

    /// The catalogue, read where it lives (iOS brings down a newer one first).
    func refresh() {
        guard !reading else { return }
        guard let folder = resolve() else {
            source = .noFolder
            changed()
            return
        }
        let name = Self.displayName(folder)
        if case .found = source {} else { source = .reading(folder: name) }
        reading = true
        lastRead = Date()
        changed()
        let file = folder.appendingPathComponent("catalogue.json")
        try? FileManager.default.startDownloadingUbiquitousItem(at: file)
        Task {
            do {
                // The folder listed first, under coordination: the Files app's way to have iCloud check it for changes
                // (a catalogue replaced on the Mac can otherwise wait minutes before the iPhone sees it).
                _ = try? await Self.coordinated(folder) { try FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) }
                let data = try await Self.coordinated(file) { try Data(contentsOf: $0) }
                guard let c = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw StoreError.catalogue }
                use(c, folder: name)
            } catch {
                let code = (error as NSError).code
                let missing = (error as NSError).domain == NSCocoaErrorDomain && (code == NSFileReadNoSuchFileError || code == NSFileNoSuchFileError)
                log("\(name): catalogue unreadable: \(error.localizedDescription)")
                source = .failed(folder: name, missing: missing)
                changed()
            }
            reading = false
        }
    }

    /// While the Store is open, the catalogue is read again every 30 seconds (the desk asks each second).
    func refreshIfStale() {
        guard folder != nil, copying.isEmpty, Date().timeIntervalSince(lastRead) > 30 else { return }
        refresh()
    }

    private func use(_ c: [String: Any], folder: String) {
        let by = c["by"] as? String ?? "?"
        items = (c["apps"] as? [[String: Any]] ?? []).compactMap { a in
            guard let id = a["id"] as? String, Self.safeName(id), let name = a["name"] as? String,
                  let archive = a["archive"] as? String, Self.safePath(archive) else { return nil }
            let icon = (a["icon"] as? String).flatMap { Self.safePath($0) ? $0 : nil }
            return Item(id: id, kind: a["kind"] as? String ?? "app", name: name, version: a["version"] as? String ?? "",
                        size: (a["size"] as? NSNumber)?.int64Value ?? 0, archive: archive,
                        archiveSize: (a["archiveSize"] as? NSNumber)?.int64Value ?? 0, icon: icon)
        }
        source = .found(folder: folder)
        log("catalogue of \(folder) (published by \(by), \(c["updated"] as? String ?? "?")): \(items.map(\.name).joined(separator: ", "))")
        changed()
        for item in items where icons[item.id] == nil { fetchIcon(item) }
    }

    private static func safeName(_ s: String) -> Bool {
        !s.isEmpty && s != "." && s != ".." && !s.contains("/")
    }

    private static func safePath(_ s: String) -> Bool {
        !s.isEmpty && !s.hasPrefix("/") && !s.split(separator: "/").contains("..")
    }

    private func fetchIcon(_ item: Item) {
        guard let folder, let icon = item.icon else {
            if item.isGame, let image = BureauUIView.gameIcon() { icons[item.id] = image }
            return
        }
        let file = folder.appendingPathComponent(icon)
        Task {
            if let data = try? await Self.coordinated(file, { try Data(contentsOf: $0) }), let image = UIImage(data: data) {
                icons[item.id] = image
            } else if item.isGame, let image = BureauUIView.gameIcon() {
                icons[item.id] = image
            }
            changed()
        }
    }

    /// Reads a file of the folder under coordination: iOS brings it down first if it is only in the cloud, and nobody
    /// changes it while it is read.
    nonisolated private static func coordinated<T>(_ url: URL, using coordinator: NSFileCoordinator = NSFileCoordinator(),
                                                   _ body: @escaping (URL) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let intent = NSFileAccessIntent.readingIntent(with: url, options: [])
            coordinator.coordinate(with: [intent], queue: OperationQueue()) { error in
                _ = coordinator
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                do { continuation.resume(returning: try body(intent.url)) } catch { continuation.resume(throwing: error) }
            }
        }
    }

    // MARK: what is on the iPhone

    /// An app brought in under the same name, or the game.
    func installed(_ item: Item) -> Bool {
        item.isGame ? WoWFiles.installed : FileManager.default.fileExists(atPath: MacAppsStore.folder.appendingPathComponent(item.id).path)
    }

    /// The folder has another version than the iPhone (an app's CFBundleShortVersionString, the game's build).
    func outdated(_ item: Item) -> Bool {
        guard let here = installedVersion(item), !item.version.isEmpty else { return false }
        if here != item.version, !told.contains(item.id) {
            told.insert(item.id)
            log("\(item.name): \(here) on the iPhone, \(item.version) in the Store")
        }
        return here != item.version
    }

    /// The version of what is installed: an app's CFBundleShortVersionString, the game's active build.
    func installedVersion(_ item: Item) -> String? {
        guard installed(item) else { return nil }
        if item.isGame {
            // Files waiting in the seed are what the game has from its next start on (it takes them in then).
            return Self.buildVersion(WoWFiles.seedURL.appendingPathComponent("Documents/.build.info"))
                ?? WoWFiles.homeURL.flatMap { Self.buildVersion($0.appendingPathComponent("Documents/.build.info")) }
        }
        let plist = MacAppsStore.folder.appendingPathComponent(item.id).appendingPathComponent("Contents/Info.plist")
        return NSDictionary(contentsOf: plist)?["CFBundleShortVersionString"] as? String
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

    func progress(_ id: String) -> (phase: Phase, done: Int64, total: Int64)? { copying[id] }

    // MARK: getting an app

    func get(_ item: Item) {
        guard let folder = resolve(), copying[item.id] == nil else { return }
        failed.remove(item.id)
        cancelled.remove(item.id)
        copying[item.id] = (.downloading, 0, max(item.size, 1))
        let coordinator = NSFileCoordinator()
        coordinators[item.id] = coordinator
        tick()
        log("\(item.name): download starts (\(ByteText.string(item.archiveSize)), \(ByteText.string(item.size)) once unpacked)")
        changed()
        let archive = folder.appendingPathComponent(item.archive)
        let target = Self.staging.appendingPathComponent(item.id, isDirectory: true)
        try? FileManager.default.removeItem(at: target)
        try? FileManager.default.startDownloadingUbiquitousItem(at: archive)
        let began = Date()
        // What is unpacked so far, measured while it goes: the download has no measure of its own here.
        let watcher = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 700_000_000)
                let bytes = await Task.detached { Self.bytes(in: target) }.value
                guard bytes > 0, var p = copying[item.id] else { continue }
                if p.phase == .downloading { log("\(item.name): downloaded in \(Int(Date().timeIntervalSince(began))) s, unpacking") }
                p.phase = .unpacking
                p.done = min(bytes, p.total)
                copying[item.id] = p
                changed()
            }
        }
        Task {
            do {
                try await Self.coordinated(archive, using: coordinator) { try Self.unpack($0, to: target) }
                watcher.cancel()
                if cancelled.contains(item.id) { throw CocoaError(.userCancelled) }
                try place(item, from: target)
                log("\(item.name): installed in \(Int(Date().timeIntervalSince(began))) s")
                // The archive's copy on the iPhone isn't needed any more: iCloud keeps it.
                try? FileManager.default.evictUbiquitousItem(at: archive)
            } catch {
                watcher.cancel()
                try? FileManager.default.removeItem(at: target)
                if cancelled.contains(item.id) {
                    // Stopped on purpose: iCloud stops bringing the archive down too.
                    try? FileManager.default.evictUbiquitousItem(at: archive)
                    log("\(item.name): download stopped by the user")
                } else {
                    failed.insert(item.id)
                    log("\(item.name): stopped: \(error.localizedDescription)")
                }
            }
            coordinators[item.id] = nil
            cancelled.remove(item.id)
            copying[item.id] = nil
            MacAppsStore.shared.reload()
            BureauHub.shared.tick()
            changed()
        }
    }

    /// Stops a download: at once while iCloud brings the archive down, after unpacking (a few seconds) otherwise.
    func cancel(_ item: Item) {
        guard copying[item.id] != nil else { return }
        cancelled.insert(item.id)
        coordinators[item.id]?.cancel()
        log("\(item.name): stopping the download")
        changed()
    }

    /// While a download has no measure, the Store is drawn 30 times a second, so its bar moves smoothly.
    private func tick() {
        guard ticker == nil else { return }
        ticker = Task {
            while copying.values.contains(where: { $0.phase == .downloading }) {
                changed()
                try? await Task.sleep(nanoseconds: 33_000_000)
            }
            ticker = nil
        }
    }

    /// An archive of the folder unpacked into target, links and permissions included (Apple Archive, as `aa` makes it).
    nonisolated private static func unpack(_ archive: URL, to target: URL) throws {
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        guard let file = ArchiveByteStream.fileStream(path: FilePath(archive.path), mode: .readOnly, options: [],
                                                       permissions: FilePermissions(rawValue: 0o644)) else { throw StoreError.archive }
        defer { try? file.close() }
        guard let decompress = ArchiveByteStream.decompressionStream(readingFrom: file) else { throw StoreError.archive }
        defer { try? decompress.close() }
        guard let decode = ArchiveStream.decodeStream(readingFrom: decompress) else { throw StoreError.archive }
        defer { try? decode.close() }
        guard let extract = ArchiveStream.extractStream(extractingTo: FilePath(target.path), flags: [.ignoreOperationNotPermitted]) else {
            throw StoreError.archive
        }
        defer { try? extract.close() }
        _ = try ArchiveStream.process(readingFrom: decode, writingTo: extract)
    }

    /// The bytes of the files under a folder.
    nonisolated private static func bytes(in folder: URL) -> Int64 {
        guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in walk {
            guard let v = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), v.isRegularFile == true else { continue }
            total += Int64(v.fileSize ?? 0)
        }
        return total
    }

    /// It takes its place whole once all of it is here: the game's files where the Mac's copy puts them (the game takes
    /// them in when it starts), an app in Mac Apps over the one there (quit first: it runs from those files).
    private func place(_ item: Item, from target: URL) throws {
        let fm = FileManager.default
        let place = item.isGame ? WoWFiles.seedURL : MacAppsStore.folder.appendingPathComponent(item.id)
        if !item.isGame { BureauHub.shared.quitApp(at: place) }
        try fm.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: place.path) { try fm.removeItem(at: place) }
        try fm.moveItem(at: target, to: place)
    }

    /// Opens what the Store installed: its icon in the Dock.
    func open(_ item: Item) {
        BureauHub.shared.openDock { dock in
            item.isGame ? dock.key == "wow" : dock.app?.url.lastPathComponent == item.id
        }
    }
}

enum StoreError: LocalizedError {
    case catalogue, archive

    var errorDescription: String? {
        switch self {
        case .catalogue: return "the catalogue couldn't be read"
        case .archive: return "the archive couldn't be opened"
        }
    }
}
