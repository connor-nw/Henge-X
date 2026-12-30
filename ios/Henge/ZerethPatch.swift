// SPDX-License-Identifier: GPL-2.0-or-later
import CryptoKit
import Foundation

/// A change taken while Zereth runs, without closing anything. A patch is a small library built from Swift files that
/// replace functions of this very build (ios/Patches, ios/scripts/build_patch.sh: @_dynamicReplacement); opened, its
/// functions take the place of the app's. iOS only opens code signed as Zereth is, so each one is signed on the iPhone
/// with the user's own certificate, after Face ID (ZerethIdentity). Patches belong to one build: the next full version
/// has their changes in it and leaves them behind.
@MainActor
final class ZerethPatch {
    static let shared = ZerethPatch()

    private(set) var loaded: [String] = []
    private var started = false

    private static func log(_ s: String) { HengeLog.log("patch", s) }
    private static let opening = "zereth.patch.opening"

    /// This build's own folder.
    private static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Patches", isDirectory: true).appendingPathComponent(build, isDirectory: true)
    }
    private static let build: String = {
        let day = ZerethUpdate.built.map { String(Int($0.timeIntervalSince1970)) } ?? "0"
        return (ZerethUpdate.commit.isEmpty ? "unknown" : ZerethUpdate.commit) + "-" + day
    }()

    /// At launch: those already signed for this build, in their order; other builds' go. One that stopped Zereth while
    /// it opened, or just after, isn't opened again.
    func start() {
        guard !started else { return }
        started = true
        let t = Timer(timeInterval: 120, repeats: true) { _ in MainActor.assumeIsolated { ZerethPatch.shared.check() } }
        t.tolerance = 20
        RunLoop.main.add(t, forMode: .common)
        timer = t
        check()
        let fm = FileManager.default, all = Self.folder.deletingLastPathComponent()
        for other in (try? fm.contentsOfDirectory(at: all, includingPropertiesForKeys: nil)) ?? [] where other.lastPathComponent != Self.build {
            try? fm.removeItem(at: other)
        }
        let list = ((try? fm.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "patch" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !list.isEmpty else { return }
        if UserDefaults.standard.bool(forKey: Self.opening) {
            Self.log("the last launch with patches didn't hold: started without them")
            try? fm.removeItem(at: Self.folder)
            UserDefaults.standard.removeObject(forKey: Self.opening)
            return
        }
        for f in list { _ = open(f) }
    }

    // MARK: those published for this build

    /// patches.json, in the release patches-<commit> of the repository.
    private struct Listing: Decodable {
        struct Item: Decodable {
            let name: String
            let sha256: String
        }
        let patches: [Item]
    }

    private var published: [Listing.Item] = []
    private var checked = Date.distantPast
    private var timer: Timer?
    /// How many are ready to be taken.
    var waiting: Int { published.filter { !loaded.contains($0.name) }.count }
    private(set) var failure: String?

    private static var source: URL? {
        ZerethUpdate.commit.isEmpty ? nil : URL(string: "https://github.com/connor-nw/Henge-X/releases/download/patches-\(ZerethUpdate.commit)/")
    }

    func check() {
        guard !busy, checked.timeIntervalSinceNow < -20, let source = Self.source else { return }
        checked = Date()
        Task {
            let r = URLRequest(url: source.appendingPathComponent("patches.json"), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            // Most of the time there is none: the address answers 404.
            guard let (data, response) = try? await URLSession.shared.data(for: r), (response as? HTTPURLResponse)?.statusCode == 200,
                  let list = try? JSONDecoder().decode(Listing.self, from: data) else { return }
            let before = waiting
            published = list.patches.filter { !$0.name.isEmpty && $0.name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" } }
            guard waiting != before else { return }
            Self.log("\(waiting) to take")
            failure = nil
            told()
            if waiting > before { BureauHub.shared.view?.bounceOnce("settings") }
        }
    }

    private func told() { NotificationCenter.default.post(name: ZerethUpdate.changed, object: nil) }

    /// Takes those that wait, in their order: downloaded, signed after one Face ID, opened. The app goes on whatever comes of it.
    func apply() {
        guard !busy, waiting > 0, let source = Self.source else { return }
        busy = true
        failure = nil
        told()
        let list = published.filter { !loaded.contains($0.name) }
        Task {
            defer { busy = false; told() }
            var got: [(String, Data)] = []
            for p in list {
                guard let (data, response) = try? await URLSession.shared.data(from: source.appendingPathComponent(p.name + ".patch")),
                      (response as? HTTPURLResponse)?.statusCode == 200 else { return failed("\(p.name): no download") }
                guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == p.sha256.lowercased() else {
                    return failed("\(p.name): \(DeskText.t("update.damaged"))")
                }
                got.append((p.name, data))
            }
            await take(got)
        }
    }

    private(set) var busy = false

    func take(_ patches: [(name: String, data: Data)]) async {
        guard let profile = ZerethUpdate.profile, let identity = await ZerethIdentity.open() else { return failed(DeskText.t("update.noFaceID")) }
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        for p in patches {
            let file = Self.folder.appendingPathComponent(p.name + ".patch")
            do { try p.data.write(to: file, options: .atomic) } catch { return failed(error.localizedDescription) }
            let e = await ZerethUpdate.off { UpdateLibrary.signLibrary(file, id: "zereth.patch." + p.name, identity: identity, profile: profile) }
            if let e = e ?? open(file) {
                try? FileManager.default.removeItem(at: file)
                return failed("\(p.name): \(e)")
            }
        }
    }

    private func failed(_ why: String) {
        Self.log("failed: \(why)")
        failure = String(why.prefix(160))
    }

    private func open(_ file: URL) -> String? {
        UserDefaults.standard.set(true, forKey: Self.opening)
        let t = Date()
        guard dlopen(file.path, RTLD_NOW | RTLD_GLOBAL) != nil else {
            UserDefaults.standard.removeObject(forKey: Self.opening)
            return dlerror().map { String(cString: $0) } ?? "dlopen"
        }
        let name = file.deletingPathExtension().lastPathComponent
        loaded.append(name)
        Self.log("\(name) opened in \(Int(Date().timeIntervalSince(t) * 1000)) ms")
        // It held: trusted at the next launch.
        Task {
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            UserDefaults.standard.removeObject(forKey: Self.opening)
        }
        return nil
    }
}
