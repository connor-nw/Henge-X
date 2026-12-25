// SPDX-License-Identifier: GPL-2.0-or-later
import AuthenticationServices
import CryptoKit
import LocalAuthentication
import UIKit
import WebKit

/// The passwords the desk's pages are filled with: a copy of the Passwords app's, which its own export hands over
/// (Passwords › … › Export Data to Another App › Zereth, Credential Exchange). WebKit gives an app's pages none of iOS's
/// own suggestions for sites that aren't the app's.
///
/// Two sealed files (AES-GCM) in Library/Application Support/Passwords, never backed up nor sent anywhere: which sites
/// have which user names, to know what to offer, and the passwords with the keys of the codes. The key of the second
/// is in the keychain behind Face ID or the passcode. Nothing of either is ever logged. Passkeys are left out: iOS only
/// lets them be used by the site's own apps and by browsers Apple has approved.
@MainActor
final class BureauPasswords {
    static let shared = BureauPasswords()
    static let changed = Notification.Name("HengePasswordsChanged")

    /// What is known without unlocking: enough to offer a login on its site.
    struct Entry: Codable, Equatable {
        let id: UUID
        let hosts: [String]
        let title: String
        let user: String
        let hasPassword: Bool
        let hasCode: Bool
    }

    struct Code: Codable {
        enum Algorithm: String, Codable { case sha1, sha256, sha512 }
        let secret: Data
        let algorithm: Algorithm
        let digits: Int
        let period: Int

        /// RFC 6238.
        func now(_ date: Date = Date()) -> String {
            var counter = UInt64(date.timeIntervalSince1970 / Double(max(period, 1))).bigEndian
            let message = withUnsafeBytes(of: &counter) { Data($0) }
            let key = SymmetricKey(data: secret)
            let mac: [UInt8]
            switch algorithm {
            case .sha1: mac = Array(HMAC<Insecure.SHA1>.authenticationCode(for: message, using: key))
            case .sha256: mac = Array(HMAC<SHA256>.authenticationCode(for: message, using: key))
            case .sha512: mac = Array(HMAC<SHA512>.authenticationCode(for: message, using: key))
            }
            let o = Int(mac[mac.count - 1] & 15)
            let n = (UInt32(mac[o]) & 127) << 24 | UInt32(mac[o + 1]) << 16 | UInt32(mac[o + 2]) << 8 | UInt32(mac[o + 3])
            let d = min(max(digits, 6), 9)
            var mod: UInt32 = 1
            for _ in 0..<d { mod *= 10 }
            let s = String(n % mod)
            return String(repeating: "0", count: d - s.count) + s
        }
    }

    struct Secret: Codable {
        let password: String
        let code: Code?
    }

    private struct Index: Codable {
        var date: Date
        var entries: [Entry]
    }

    enum Problem: Error { case keychain(OSStatus), noPasscode }

    private var index: Index?
    private var indexRead = false
    /// Face ID's answer, kept five minutes so a form of two pages asks once.
    private var unlocked: (context: LAContext, until: Date)?

    var entries: [Entry] { read(); return index?.entries ?? [] }
    var date: Date? { read(); return index?.date }

    private let folder: URL = {
        var f = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Passwords", isDirectory: true)
        try? FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        var v = URLResourceValues()
        v.isExcludedFromBackup = true
        try? f.setResourceValues(v)
        return f
    }()
    private var indexFile: URL { folder.appendingPathComponent("sites") }
    private var secretsFile: URL { folder.appendingPathComponent("passwords") }

    private init() {
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { BureauPasswords.shared.lock() }
        }
    }

    private func lock() {
        unlocked?.context.invalidate()
        unlocked = nil
    }

    // MARK: the export from Passwords

    static let activity = "ASCredentialExchangeActivity"

    /// iOS opened the app with what Passwords exports: it replaces the copy there was.
    func receive(_ activity: NSUserActivity) {
        guard #available(iOS 26.0, *) else { return }
        let raw = activity.userInfo?[ASCredentialImportToken]
        guard let token = raw as? UUID ?? (raw as? String).flatMap(UUID.init(uuidString:)) else {
            HengeLog.log("passwords", "an export came without its token")
            return
        }
        HengeLog.log("passwords", "an export comes")
        Task {
            do {
                let data = try await ASCredentialImportManager().importCredentials(token: token)
                let (entries, secrets, left) = Self.read(data)
                guard !entries.isEmpty else {
                    HengeLog.log("passwords", "the export had no password for a site (\(left) other items)")
                    tell(DeskText.t("passwords.none"))
                    return
                }
                try keep(entries, secrets)
                HengeLog.log("passwords", "\(entries.count) logins kept, \(entries.filter(\.hasCode).count) with a code, \(left) items left out")
                tell(DeskText.t("passwords.received").replacingOccurrences(of: "%d", with: "\(entries.count)"))
            } catch {
                // An error's own text says nothing of what was exported.
                let e = error as NSError
                HengeLog.log("passwords", "the export couldn't be kept: \(e.domain) \(e.code)")
                tell(DeskText.t("passwords.failed"))
            }
            NotificationCenter.default.post(name: Self.changed, object: nil)
        }
    }

    private func tell(_ text: String) {
        NotificationCenter.default.post(name: BureauHub.phoneAction, object: "passwords", userInfo: ["text": text])
    }

    @available(iOS 26.0, *)
    private static func read(_ data: ASExportedCredentialData) -> ([Entry], [UUID: Secret], Int) {
        var entries: [Entry] = [], secrets: [UUID: Secret] = [:], left = 0
        for item in data.accounts.flatMap(\.items) {
            let hosts = Set((item.scope?.urls ?? []).compactMap(host(of:)))
            var user = "", password = "", code: Code?, codeUser: String?
            for credential in item.credentials {
                switch credential {
                case .basicAuthentication(let b):
                    if password.isEmpty {
                        user = b.userName?.value ?? ""
                        password = b.password?.value ?? ""
                    }
                case .totp(let t):
                    let algorithm: Code.Algorithm
                    switch t.algorithm {
                    case .sha256: algorithm = .sha256
                    case .sha512: algorithm = .sha512
                    default: algorithm = .sha1
                    }
                    code = Code(secret: t.secret, algorithm: algorithm, digits: Int(t.digits), period: Int(t.period))
                    codeUser = t.userName
                default: break
                }
            }
            guard !hosts.isEmpty, !password.isEmpty || code != nil else { left += 1; continue }
            if user.isEmpty { user = codeUser ?? "" }
            let e = Entry(id: UUID(), hosts: hosts.sorted(), title: item.title, user: user, hasPassword: !password.isEmpty, hasCode: code != nil)
            entries.append(e)
            secrets[e.id] = Secret(password: password, code: code)
        }
        return (entries, secrets, left)
    }

    /// A saved address's host, without its www ("example.com" alone is one too).
    private static func host(of url: URL) -> String? {
        let u = url.host == nil ? URL(string: "https://" + url.absoluteString) : url
        guard let h = u?.host?.lowercased(), h.contains(".") else { return nil }
        return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
    }

    // MARK: which logins a site gets

    /// The logins to offer on a host: those saved for it or for a domain it is under, then those of the same site under
    /// another name (accounts.example.com's on mail.example.com).
    func logins(for host: String, code: Bool) -> [Entry] {
        var h = host.lowercased()
        if h.hasPrefix("www.") { h.removeFirst(4) }
        let able = entries.filter { code ? $0.hasCode : $0.hasPassword }
        let own = able.filter { $0.hosts.contains { h == $0 || (h.hasSuffix("." + $0) && !Self.isSuffix($0)) } }
        guard let site = Self.site(h) else { return own }
        return own + able.filter { e in !own.contains(e) && e.hosts.contains { Self.site($0) == site } }
    }

    /// The part of a host its owner registered (example.co.uk of mail.example.co.uk), by the list of public suffixes
    /// iOS has for cookies. Nil when it can't be told: only the host's own logins are then offered.
    private static func site(_ host: String) -> String? {
        guard suffixTest != nil else { return nil }
        var parts = host.split(separator: ".").map(String.init)
        while parts.count >= 2 {
            if isSuffix(parts.dropFirst().joined(separator: ".")) { return parts.joined(separator: ".") }
            parts.removeFirst()
        }
        return nil
    }

    private static func isSuffix(_ domain: String) -> Bool { suffixTest?(domain as CFString) ?? !domain.contains(".") }

    private static let suffixTest: ((CFString) -> Bool)? = {
        _ = dlopen("/System/Library/Frameworks/CFNetwork.framework/CFNetwork", RTLD_LAZY)
        guard let s = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_CFHostIsDomainTopLevel") else { return nil }
        let f = unsafeBitCast(s, to: (@convention(c) (CFString) -> UInt8).self)
        // It must know what it is asked before it is trusted with a password.
        guard f("com" as CFString) != 0, f("co.uk" as CFString) != 0, f("example.com" as CFString) == 0 else { return nil }
        return { f($0) != 0 }
    }()

    // MARK: the sealed files

    private func read() {
        guard !indexRead, UIApplication.shared.isProtectedDataAvailable else { return }
        indexRead = true
        guard let box = try? Data(contentsOf: indexFile), let key = try? Self.key("sites", context: nil),
              let plain = try? AES.GCM.open(AES.GCM.SealedBox(combined: box), using: key) else { return }
        index = try? JSONDecoder().decode(Index.self, from: plain)
    }

    private func keep(_ entries: [Entry], _ secrets: [UUID: Secret]) throws {
        lock()
        let new = Index(date: Date(), entries: entries)
        let sitesKey = SymmetricKey(size: .bits256), secretsKey = SymmetricKey(size: .bits256)
        let sites = try AES.GCM.seal(JSONEncoder().encode(new), using: sitesKey).combined ?? Data()
        let passwords = try AES.GCM.seal(JSONEncoder().encode(secrets), using: secretsKey).combined ?? Data()
        // Without a passcode nothing would guard the second key: keep none.
        guard LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { throw Problem.noPasscode }
        delete()
        do {
            try Self.store(sitesKey, "sites", guarded: false)
            try Self.store(secretsKey, "passwords", guarded: true)
            try sites.write(to: indexFile, options: [.atomic, .completeFileProtection])
            try passwords.write(to: secretsFile, options: [.atomic, .completeFileProtection])
        } catch {
            delete()
            throw error
        }
        index = new
        indexRead = true
    }

    /// The copy and its keys, off this iPhone. The Passwords app's own aren't touched.
    func delete() {
        lock()
        for f in [indexFile, secretsFile] { try? FileManager.default.removeItem(at: f) }
        for name in ["sites", "passwords"] { SecItemDelete(Self.query(name) as CFDictionary) }
        index = nil
        indexRead = true
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    nonisolated private static func query(_ name: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "zereth.passwords", kSecAttrAccount: name]
    }

    private static func store(_ key: SymmetricKey, _ name: String, guarded: Bool) throws {
        var q = query(name)
        q[kSecValueData] = key.withUnsafeBytes { Data($0) }
        if guarded {
            guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .userPresence, nil)
            else { throw Problem.keychain(errSecParam) }
            q[kSecAttrAccessControl] = access
        } else {
            q[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        }
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else { throw Problem.keychain(status) }
    }

    nonisolated private static func key(_ name: String, context: LAContext?) throws -> SymmetricKey {
        var q = query(name)
        q[kSecReturnData] = true
        if let context { q[kSecUseAuthenticationContext] = context }
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        guard status == errSecSuccess, let data = out as? Data else { throw Problem.keychain(status) }
        return SymmetricKey(data: data)
    }

    /// One login's password and code, after Face ID or the passcode on the iPhone. Nil when it was refused.
    func secret(of entry: Entry) async -> Secret? {
        let context: LAContext
        if let u = unlocked, u.until > Date() {
            context = u.context
        } else {
            lock()
            context = LAContext()
            context.localizedReason = DeskText.t("passwords.reason")
        }
        let file = secretsFile, id = entry.id
        let found = await Task.detached(priority: .userInitiated) { () -> Secret? in
            guard let key = try? Self.key("passwords", context: context), let box = try? Data(contentsOf: file),
                  let plain = try? AES.GCM.open(AES.GCM.SealedBox(combined: box), using: key) else { return nil }
            return (try? JSONDecoder().decode([UUID: Secret].self, from: plain))?[id]
        }.value
        if found == nil {
            lock()
        } else if unlocked == nil {
            unlocked = (context, Date().addingTimeInterval(300))
        }
        return found
    }

    // MARK: the page's side

    /// The pages' scripts can neither see nor speak for what runs in this world of its own.
    static let world = WKContentWorld.world(name: "zereth.passwords")
    static let handler = "zerethPasswords"

    /// Says when a sign-in's field has the caret, and where it is.
    static let script = """
    (function(){if(window.__zp)return;
    function active(){var a=document.activeElement;while(a&&a.shadowRoot&&a.shadowRoot.activeElement)a=a.shadowRoot.activeElement;return a;}
    function shown(e){var r=e.getBoundingClientRect();return r.width>8&&r.height>8&&getComputedStyle(e).visibility!=='hidden';}
    function inputs(e){var root=e.form||e.getRootNode();return Array.prototype.filter.call(root.querySelectorAll('input'),function(i){return !i.disabled&&!i.readOnly&&shown(i);});}
    function type(e){return (e.getAttribute('type')||'text').toLowerCase();}
    function auto(e){return (e.getAttribute('autocomplete')||'').toLowerCase();}
    function secret(e){return type(e)==='password'&&auto(e).indexOf('new-password')<0;}
    function words(e){return [e.name,e.id,e.placeholder,e.getAttribute('aria-label')].join(' ').toLowerCase();}
    function kind(e){
      if(!e||e.tagName!=='INPUT'||e.disabled||e.readOnly)return '';
      var t=type(e),a=auto(e),w=words(e);
      if(a.indexOf('one-time-code')>=0)return 'code';
      if(t==='password')return secret(e)?'login':'';
      if(['text','email','tel','number'].indexOf(t)<0)return '';
      if(/(^|[^a-z])(otp|totp|2fa|mfa)([^a-z]|$)|one.?time|verification.?code|code de v/.test(w))return 'code';
      if(t==='number')return '';
      if(a.indexOf('username')>=0)return 'login';
      var all=inputs(e),p=all.findIndex(secret),i=all.indexOf(e);
      if(p>0&&i===p-1)return 'login';
      if((t==='email'||a.indexOf('email')>=0||/e-?mail|login|user|identifiant/.test(w))&&/log.?in|sign.?in|auth|connexion|account|identif/.test((location.href+' '+document.title).toLowerCase()))return 'login';
      return '';}
    var last='';
    function say(){var e=active(),k=kind(e),m={kind:k,top:window===window.top,secret:k==='login'&&inputs(e).some(secret)};
      if(k&&m.top){var r=e.getBoundingClientRect(),v=window.visualViewport;m.x=(r.left-v.offsetLeft)*v.scale;m.y=(r.top-v.offsetTop)*v.scale;m.w=r.width*v.scale;m.h=r.height*v.scale;}
      if(k)window.__zp.field=e;
      var s=JSON.stringify(m);if(s===last)return;last=s;
      try{window.webkit.messageHandlers.zerethPasswords.postMessage(m);}catch(x){}}
    var due=0;function soon(){if(due)return;due=setTimeout(function(){due=0;say();},60);}
    window.__zp={field:null,active:active,kind:kind,inputs:inputs,secret:secret,type:type};
    ['focusin','focusout','click'].forEach(function(n){document.addEventListener(n,soon,true);});
    window.addEventListener('scroll',function(){if(last.indexOf('"kind":""')<0)soon();},{capture:true,passive:true});
    window.addEventListener('resize',soon);soon();})();
    """

    /// Fills the field that has the caret and the one that goes with it. The values come as arguments, never in a script's
    /// text, and only a page still of the host they are for gets them.
    static let fill = """
    if(location.protocol!=='https:'||location.hostname!==host||!window.__zp)return 'moved';
    var z=window.__zp,e=z.active(),k=z.kind(e);
    // Face ID took the caret away: the field that had it.
    if(!k){e=z.field;k=e&&e.isConnected?z.kind(e):'';}
    if(!k)return 'no field';
    function put(i,v){i.focus();Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,'value').set.call(i,v);
      i.dispatchEvent(new InputEvent('input',{bubbles:true,composed:true,inputType:'insertText',data:v}));
      i.dispatchEvent(new Event('change',{bubbles:true}));}
    if(k==='code'){if(!code)return 'no code';
      var boxes=z.inputs(e).filter(function(i){return i.maxLength===1;});
      if(e.maxLength===1&&boxes.length>=code.length){for(var n=0;n<code.length;n++)put(boxes[n],code[n]);}else put(e,code);
      return 'filled';}
    var all=z.inputs(e),p=z.secret(e)?all.indexOf(e):all.findIndex(z.secret);
    if(p<0){put(e,user);return 'filled';}
    var u=p>0?all[p-1]:null;
    if(u&&user&&['text','email','tel'].indexOf(z.type(u))>=0)put(u,user);
    put(all[p],password);return 'filled';
    """

    /// WebKit keeps its message handlers: this one holds the browser weakly.
    final class Messages: NSObject, WKScriptMessageHandler {
        weak var browser: BureauBrowser?
        init(_ browser: BureauBrowser) { self.browser = browser }
        func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let m = message.body as? [String: Any] else { return }
            var field: CGRect?
            if m["top"] as? Bool == true, let x = m["x"] as? Double, let y = m["y"] as? Double, let w = m["w"] as? Double, let h = m["h"] as? Double {
                field = CGRect(x: x, y: y, width: w, height: h)
            }
            browser?.signInField(m["kind"] as? String ?? "", secret: m["secret"] as? Bool ?? true, at: field, frame: message.frameInfo, in: message.webView)
        }
    }
}
