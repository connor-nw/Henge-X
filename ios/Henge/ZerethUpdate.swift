// SPDX-License-Identifier: GPL-2.0-or-later
import CryptoKit
import Foundation
import LocalAuthentication
import Security
import UIKit
import UserNotifications

/// Zereth updating itself on the iPhone, without a computer (Settings › General › Software Update). GitHub builds the
/// app at each change and publishes it (.github/workflows/build-ipa.yml: Henge-X.ipa and zereth.json); Zereth downloads
/// it, signs it with the user's own certificate and the profile it is itself installed with, and hands it to iOS's
/// installer through the pairing Built-in StikJIT uses (LocalDevVPN). The app's data and settings stay as they are:
/// iOS replaces the app only. ios/update-rs does the signing and the installing.
@MainActor
final class ZerethUpdate {
    static let shared = ZerethUpdate()
    nonisolated static let changed = Notification.Name("ZerethUpdateChanged")

    /// zereth.json, beside the IPA.
    struct Release: Decodable, Equatable {
        let commit: String
        let date: Date
        let size: Int64
        let sha256: String
    }

    enum Step: Equatable { case connecting, downloading, signing, sending, installing }

    enum Phase: Equatable {
        case idle, checking, upToDate, unreachable
        case available(Release)
        case working(Step, Double)
        /// What went wrong, in the desk's language when it is known, and whether LocalDevVPN is what is missing.
        case failed(String, vpn: Bool)
    }

    private(set) var phase: Phase = .idle {
        didSet {
            guard phase != oldValue else { return }
            if case .working(let step, _) = phase {
                if case .working(let before, _) = oldValue, before == step {} else { Self.log("\(step)") }
            }
            NotificationCenter.default.post(name: Self.changed, object: nil)
        }
    }
    private(set) var release: Release?
    private var checked: Date?
    private var download: Task<Void, Never>?
    /// The update waits for LocalDevVPN, opened for it: it goes on when Zereth is back in front.
    private var resumeUntil: Date?

    private static let source = URL(string: "https://github.com/connor-nw/Henge-X/releases/latest/download/")!
    nonisolated private static var folder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Update", isDirectory: true)
    }
    private static func log(_ s: String) { HengeLog.log("update", s) }

    /// When this Zereth was built, and from what.
    static let built: Date? = (Bundle.main.object(forInfoDictionaryKey: "HengeBuildDate") as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
    static let commit = (Bundle.main.object(forInfoDictionaryKey: "HengeBuildCommit") as? String) ?? ""

    /// The profile this Zereth is installed with: the update gets the same one.
    nonisolated static var profile: Data? {
        Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision").flatMap { try? Data(contentsOf: $0) }
    }
    /// The day the profile ends (a plist inside a signed message, found by its text).
    static let profileEnd: Date? = {
        guard let d = profile, let a = d.range(of: Data("<?xml".utf8)), let b = d.range(of: Data("</plist>".utf8)), a.lowerBound < b.upperBound,
              let p = try? PropertyListSerialization.propertyList(from: d[a.lowerBound..<b.upperBound], options: [], format: nil) as? [String: Any]
        else { return nil }
        return p["ExpirationDate"] as? Date
    }()

    private init() {
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { ZerethUpdate.shared.active() }
        }
    }

    /// At launch: the observer above, a certificate just brought in, what an update left, and whether there is a newer one.
    func start() {
        try? FileManager.default.removeItem(at: Self.folder)
        active()
    }

    private func active() {
        ZerethIdentity.takeIn()
        if let until = resumeUntil {
            resumeUntil = nil
            if until > Date() { return begin() }
        }
        if checked.map({ $0.timeIntervalSinceNow < -6 * 3600 }) ?? true { check() }
    }

    // MARK: is there a newer one

    /// The pane opened: the answer it shows isn't an old one.
    func shown() {
        ZerethIdentity.takeIn()
        ZerethPatch.shared.check()
        switch phase {
        case .idle, .upToDate, .unreachable: check()
        default: break
        }
    }

    func check() {
        if case .working = phase { return }
        if phase == .checking { return }
        phase = .checking
        checked = Date()
        Task {
            var r = URLRequest(url: Self.source.appendingPathComponent("zereth.json"), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            r.setValue("application/json", forHTTPHeaderField: "Accept")
            do {
                let (data, response) = try await URLSession.shared.data(for: r)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                let found = try decoder.decode(Release.self, from: data)
                release = found
                let newer = !found.commit.hasPrefix(Self.commit.isEmpty ? "-" : Self.commit) && found.date > (Self.built ?? .distantPast)
                Self.log("latest \(found.commit.prefix(12)) of \(found.date), this one \(Self.commit): \(newer ? "newer" : "up to date")")
                phase = newer ? .available(found) : .upToDate
            } catch {
                Self.log("can't tell the latest: \(error.localizedDescription)")
                phase = .unreachable
            }
        }
    }

    // MARK: the update

    /// What the pane's button does.
    func press() {
        if ZerethPatch.shared.waiting > 0 { return ZerethPatch.shared.apply() }
        switch phase {
        case .available: begin()
        case .failed(_, let vpn):
            if vpn { connectVPN() } else if release != nil { begin() } else { check() }
        case .working(.downloading, _): cancel()
        case .working, .checking: break
        default: check()
        }
    }

    private func connectVPN() {
        resumeUntil = Date().addingTimeInterval(300)
        LocalDevVPN.open()
    }

    private func cancel() {
        download?.cancel()
        Self.log("stopped by the user")
    }

    private func fail(_ key: String, _ detail: String? = nil, vpn: Bool = false) {
        Self.log("failed: \(key)\(detail.map { ", \($0)" } ?? "")")
        phase = .failed(DeskText.t(key) + (detail.map { " (\($0))" } ?? ""), vpn: vpn)
        over()
    }

    private func over() {
        download = nil
        UIApplication.shared.isIdleTimerDisabled = false
        try? FileManager.default.removeItem(at: Self.folder)
    }

    /// For the desk's remote control (BureauRemote): only the way to iOS's installer, or the latest version installed even
    /// when it isn't newer. Face ID is asked for as from the pane.
    func remote(onlyConnect: Bool) -> Bool {
        guard download == nil, release != nil else { return false }
        begin(onlyConnect: onlyConnect)
        return true
    }

    private func begin(onlyConnect: Bool = false) {
        guard download == nil, let release else { return }
        guard ZerethIdentity.present else { return fail("update.noIdentity") }
        guard let pairing = try? JITPairingFileStore.data() else { return fail("update.noPairing") }
        guard let profile = Self.profile, (Self.profileEnd ?? .distantPast) > Date() else { return fail("update.noProfile") }
        guard LocalDevVPN.isConnected else { return fail("update.noVPN", vpn: true) }
        Self.log("to \(release.commit.prefix(12))")
        UIApplication.shared.isIdleTimerDisabled = true
        phase = .working(.connecting, 0)
        download = Task {
            let port = await withCheckedContinuation { c in RemotePairingPortDiscovery.resolve { c.resume(returning: $0) } }
            let ports = ([port, 49152] as [UInt16?]).compactMap { $0 }.reduce(into: [UInt16]()) { if !$0.contains($1) { $0.append($1) } }
            // The way to iOS's installer first: nothing is downloaded or asked when it is closed.
            if let e = await Self.off({ UpdateLibrary.install(folder: nil, pairing: pairing, ports: ports) }) { return fail("update.noInstaller", e, vpn: false) }
            Self.log("iOS's installer answers")
            if onlyConnect {
                over()
                phase = .idle
                return check()
            }

            let ipa = Self.folder.appendingPathComponent("Zereth.ipa")
            do {
                try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
                phase = .working(.downloading, 0)
                try await fetch(release, to: ipa)
            } catch {
                if Task.isCancelled {
                    phase = .available(release)
                    return over()
                }
                return fail("update.noDownload", error.localizedDescription)
            }

            phase = .working(.signing, 0)
            Self.log("asking for the certificate")
            guard let identity = await ZerethIdentity.open() else { return fail("update.noFaceID") }
            let signed = Self.folder.appendingPathComponent("Signed", isDirectory: true), id = Bundle.main.bundleIdentifier ?? ""
            if let e = await Self.off({ UpdateLibrary.sign(ipa: ipa, folder: signed, bundleID: id, identity: identity, profile: profile) }) {
                return fail("update.noSignature", e)
            }
            try? FileManager.default.removeItem(at: ipa)

            Self.log("signed, and iOS takes every part of it")
            phase = .working(.sending, 0)
            Self.log("handing it to iOS")
            let e = await Self.off({ UpdateLibrary.install(folder: signed, pairing: pairing, ports: ports) })
            if let e {
                UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [Self.notice])
                return fail("update.noInstall", e)
            }
            Self.log("installed")
            over()
            phase = .upToDate
        }
    }

    /// The library's calls wait for the network and the disk: on a thread of their own.
    nonisolated static func off<T: Sendable>(_ f: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { c in
            Thread { c.resume(returning: f()) }.start()
        }
    }

    private func fetch(_ release: Release, to file: URL) async throws {
        let (bytes, response) = try await URLSession.shared.bytes(from: Self.source.appendingPathComponent("Henge-X.ipa"))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let said = Double(max(release.size, 1))
        let sum = try await Task.detached(priority: .userInitiated) { () throws -> String in
            FileManager.default.createFile(atPath: file.path, contents: nil)
            let out = try FileHandle(forWritingTo: file)
            defer { try? out.close() }
            var hash = SHA256(), chunk = Data(), done: Int64 = 0
            chunk.reserveCapacity(1 << 18)
            func flush() throws {
                hash.update(data: chunk)
                try out.write(contentsOf: chunk)
                done += Int64(chunk.count)
                chunk.removeAll(keepingCapacity: true)
                let part = Double(done) / said
                Task { @MainActor in ZerethUpdate.shared.progress(.downloading, part) }
            }
            for try await b in bytes {
                chunk.append(b)
                if chunk.count == 1 << 18 {
                    try Task.checkCancellation()
                    try flush()
                }
            }
            try flush()
            return hash.finalize().map { String(format: "%02x", $0) }.joined()
        }.cancelling()
        guard sum == release.sha256.lowercased() else {
            throw NSError(domain: "ZerethUpdate", code: 1, userInfo: [NSLocalizedDescriptionKey: DeskText.t("update.damaged")])
        }
        Self.log("downloaded and whole")
    }

    fileprivate func progress(_ step: Step, _ part: Double) {
        guard case .working(let now, let at) = phase, now != step || part >= at else { return }
        // A late word of an earlier step changes nothing.
        let order: [Step] = [.connecting, .downloading, .signing, .sending, .installing]
        guard (order.firstIndex(of: step) ?? 0) >= (order.firstIndex(of: now) ?? 0) else { return }
        // iOS stops Zereth while it replaces it: a notification says when it can be opened again.
        if step == .installing, now != .installing { announce() }
        phase = .working(step, min(max(part, 0), 1))
    }

    private static let notice = "zereth.updated"

    private func announce() {
        let content = UNMutableNotificationContent()
        content.title = "Zereth"
        content.body = DeskText.t("update.done")
        content.sound = .default
        let request = UNNotificationRequest(identifier: Self.notice, content: content, trigger: UNTimeIntervalNotificationTrigger(timeInterval: 12, repeats: false))
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { ok, _ in if ok { center.add(request) } }
    }
}

private extension Task where Failure == Error {
    /// The task's value, the task stopped with the one that waits for it.
    func cancelling() async throws -> Success {
        try await withTaskCancellationHandler { try await value } onCancel: { cancel() }
    }
}

/// The certificate Zereth signs its updates with: its private key is in this iPhone's keychain, given only after Face ID
/// or the passcode, never copied to iCloud or to another device. A Mac brings it once as a PKCS#12 file into the app's
/// own folder (Library/Identity), which Zereth empties as soon as it has read it.
@MainActor
enum ZerethIdentity {
    struct Opened: Sendable {
        let key: Data
        let certificate: Data
    }

    private static var inbox: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Identity", isDirectory: true)
    }
    nonisolated private static func query(_ account: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "zereth.signing", kSecAttrAccount: account]
    }
    private static func log(_ s: String) { HengeLog.log("update", s) }

    /// Whether there is one, without asking for Face ID.
    static var present: Bool {
        SecItemCopyMatching(query("certificate") as CFDictionary, nil) == errSecSuccess
    }

    static func takeIn() {
        let fm = FileManager.default, file = inbox.appendingPathComponent("identity.p12"), word = inbox.appendingPathComponent("word")
        guard fm.fileExists(atPath: file.path), fm.fileExists(atPath: word.path) else { return }
        defer { try? fm.removeItem(at: inbox) }
        guard LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil),
              let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .userPresence, nil)
        else { return log("the certificate isn't kept: this iPhone has no passcode") }
        guard let data = try? Data(contentsOf: file), let pass = try? String(contentsOf: word, encoding: .utf8) else { return }
        var items: CFArray?
        let status = SecPKCS12Import(data as CFData, [kSecImportExportPassphrase: pass.trimmingCharacters(in: .whitespacesAndNewlines)] as CFDictionary, &items)
        guard status == errSecSuccess, let first = (items as? [[String: Any]])?.first, let any = first[kSecImportItemIdentity as String] else {
            return log("the certificate brought in can't be read (\(status))")
        }
        let identity = any as! SecIdentity // what this key always holds
        var key: SecKey?, certificate: SecCertificate?
        guard SecIdentityCopyPrivateKey(identity, &key) == errSecSuccess, SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess,
              let key, let certificate, let secret = SecKeyCopyExternalRepresentation(key, nil) as Data?
        else { return log("the certificate brought in has no key") }
        for n in ["key", "certificate"] { SecItemDelete(query(n) as CFDictionary) }
        var k = query("key")
        k[kSecValueData] = secret
        k[kSecAttrAccessControl] = access
        var c = query("certificate")
        c[kSecValueData] = SecCertificateCopyData(certificate) as Data
        c[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let a = SecItemAdd(k as CFDictionary, nil), b = a == errSecSuccess ? SecItemAdd(c as CFDictionary, nil) : a
        log(b == errSecSuccess ? "the certificate is in the keychain" : "the keychain refused the certificate (\(b))")
        NotificationCenter.default.post(name: ZerethUpdate.changed, object: nil)
    }

    /// The key, after Face ID or the passcode; nil when it is refused.
    static func open() async -> Opened? {
        let context = LAContext()
        context.localizedReason = DeskText.t("update.reason")
        return await Task.detached { () -> Opened? in
            var c = query("certificate"), k = query("key")
            c[kSecReturnData] = true
            k[kSecReturnData] = true
            k[kSecUseAuthenticationContext] = context
            var cert: CFTypeRef?, key: CFTypeRef?
            guard SecItemCopyMatching(c as CFDictionary, &cert) == errSecSuccess, let cert = cert as? Data,
                  SecItemCopyMatching(k as CFDictionary, &key) == errSecSuccess, let key = key as? Data else { return nil }
            return Opened(key: key, certificate: cert)
        }.value
    }
}

/// libzereth_update.dylib (ios/update-rs), opened when it is needed. Each call returns what went wrong, or nil.
enum UpdateLibrary {
    typealias Progress = @convention(c) (Int32, Double, UnsafeMutableRawPointer?) -> Void
    typealias Sign = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<UInt8>?, Int, UnsafePointer<UInt8>?, Int,
                                     UnsafePointer<UInt8>?, Int, Progress, UnsafeMutableRawPointer?) -> UnsafeMutablePointer<CChar>?
    typealias SignLibrary = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<UInt8>?, Int, UnsafePointer<UInt8>?, Int,
                                            UnsafePointer<UInt8>?, Int) -> UnsafeMutablePointer<CChar>?
    typealias Install = @convention(c) (UnsafePointer<CChar>?, UnsafePointer<UInt8>?, Int, UnsafePointer<CChar>, UnsafePointer<UInt16>?, Int, Bool,
                                        Progress, UnsafeMutableRawPointer?) -> UnsafeMutablePointer<CChar>?
    typealias Free = @convention(c) (UnsafeMutablePointer<CChar>?) -> Void

    private static let handle: UnsafeMutableRawPointer? = Bundle.main.privateFrameworksPath.flatMap { dlopen($0 + "/libzereth_update.dylib", RTLD_NOW | RTLD_LOCAL) }
    private static func symbol<T>(_ name: String, _: T.Type) -> T? {
        guard let handle, let s = dlsym(handle, name) else { return nil }
        return unsafeBitCast(s, to: T.self)
    }

    private static let progress: Progress = { step, part, _ in
        let s: ZerethUpdate.Step
        switch step {
        case 0, 1: s = .signing
        case 2: s = .connecting
        case 3: s = .sending
        default: s = .installing
        }
        // Unpacking is the first half of the signing's bar.
        let p = step == 0 ? part / 2 : step == 1 ? 0.5 + part / 2 : part
        Task { @MainActor in ZerethUpdate.shared.progress(s, p) }
    }

    private static func said(_ s: UnsafeMutablePointer<CChar>?) -> String? {
        guard let s else { return nil }
        defer { symbol("zereth_update_string_free", Free.self)?(s) }
        return String(cString: s)
    }

    static func sign(ipa: URL, folder: URL, bundleID: String, identity: ZerethIdentity.Opened, profile: Data) -> String? {
        guard let f = symbol("zereth_update_sign", Sign.self) else { return "libzereth_update.dylib" }
        return identity.key.withUnsafeBytes { k in
            identity.certificate.withUnsafeBytes { c in
                profile.withUnsafeBytes { p in
                    said(f(ipa.path, folder.path, bundleID, k.bindMemory(to: UInt8.self).baseAddress, k.count, c.bindMemory(to: UInt8.self).baseAddress, c.count,
                           p.bindMemory(to: UInt8.self).baseAddress, p.count, progress, nil))
                }
            }
        }
    }

    /// A library signed in place (ZerethPatch).
    static func signLibrary(_ file: URL, id: String, identity: ZerethIdentity.Opened, profile: Data) -> String? {
        guard let f = symbol("zereth_update_sign_library", SignLibrary.self) else { return "libzereth_update.dylib" }
        return identity.key.withUnsafeBytes { k in
            identity.certificate.withUnsafeBytes { c in
                profile.withUnsafeBytes { p in
                    said(f(file.path, id, k.bindMemory(to: UInt8.self).baseAddress, k.count, c.bindMemory(to: UInt8.self).baseAddress, c.count,
                           p.bindMemory(to: UInt8.self).baseAddress, p.count))
                }
            }
        }
    }

    /// With no folder, only whether iOS's installer answers. LocalDevVPN brings this iPhone back to itself at 10.7.0.1.
    static func install(folder: URL?, pairing: Data, ports: [UInt16]) -> String? {
        guard let f = symbol("zereth_update_install", Install.self) else { return "libzereth_update.dylib" }
        return pairing.withUnsafeBytes { p in
            said(f(folder?.path ?? "", p.bindMemory(to: UInt8.self).baseAddress, p.count, "10.7.0.1", ports, ports.count, folder == nil, progress, nil))
        }
    }
}
