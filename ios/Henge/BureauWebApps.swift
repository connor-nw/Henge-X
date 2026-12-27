// SPDX-License-Identifier: GPL-2.0-or-later
import UIKit
import UserNotifications
import WebKit

/// A site as an app of the desk, as Safari's "Add to Dock" makes one on a Mac: its icon in the Dock, a window of its own
/// with no address field, its notifications the iPhone's. Claude's and Discord's Mac apps are their sites in a copy of
/// Chromium each (Electron); here they are drawn by WebKit, iOS's own engine, with its compiler.
struct BureauWebApp: Codable, Equatable {
    /// The site's host, without its www; with the start of its path for one of several apps of a site (icloud.com/mail).
    let id: String
    let name: String
    let url: URL

    var key: String { "web:" + id }

    /// The site's own pages: its domain and what is under it (not a link to somewhere else).
    func owns(_ url: URL?) -> Bool {
        guard let host = url?.host?.lowercased() else { return true } // about:blank and the like
        return Self.domain(host) == Self.domain(id.split(separator: "/").first.map(String.init) ?? id)
    }

    private static func domain(_ host: String) -> String { host.split(separator: ".").suffix(2).joined(separator: ".") }

    static func id(for url: URL) -> String? {
        guard let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

@MainActor
final class BureauWebApps: NSObject, UNUserNotificationCenterDelegate {
    static let shared = BureauWebApps()

    private(set) var apps: [BureauWebApp] = []

    private let file: URL = {
        let f = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Browser", isDirectory: true)
        try? FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        return f.appendingPathComponent("apps.json")
    }()

    private override init() {
        super.init()
        apps = (try? JSONDecoder().decode([BureauWebApp].self, from: Data(contentsOf: file))) ?? Self.known(0)
        // The apps a version of Zereth brings come once: taken off the Dock, they stay off.
        let had = UserDefaults.standard.integer(forKey: Self.broughtKey)
        if had < Self.brought.count - 1 {
            apps.removeAll { $0.id == "icloud.com/calendar" } // the desk has its own since (BureauCalendar)
            for n in max(had, 0)..<(Self.brought.count - 1) {
                apps += Self.known(n + 1).filter { new in !apps.contains { $0.id == new.id } }
            }
            UserDefaults.standard.set(Self.brought.count - 1, forKey: Self.broughtKey)
            save()
        }
    }

    private static let broughtKey = "henge.webapps.brought"
    private static let brought: [[(String, String, String)]] = [
        [("claude.ai", "Claude", "https://claude.ai/new"), ("discord.com", "Discord", "https://discord.com/app")],
        // Apple's own apps have no part iOS gives another app, but their sites.
        [("icloud.com/mail", "Mail", "https://www.icloud.com/mail/"), ("mail.google.com", "Gmail", "https://mail.google.com/mail/"),
         ("icloud.com/notes", "Notes", "https://www.icloud.com/notes/"),
         ("tv.apple.com", "Apple TV", "https://tv.apple.com/")],
        [],
    ]
    private static func known(_ n: Int) -> [BureauWebApp] {
        brought[n].compactMap { id, name, u in URL(string: u).map { BureauWebApp(id: id, name: name, url: $0) } }
    }

    private func save() {
        if let d = try? JSONEncoder().encode(apps) { try? d.write(to: file, options: .atomic) }
    }

    func app(for url: URL?) -> BureauWebApp? {
        guard let url, let id = BureauWebApp.id(for: url) else { return nil }
        return apps.first { $0.id == id } ?? apps.first { $0.id.contains("/") && (id + url.path + "/").hasPrefix($0.id + "/") }
    }

    func add(_ url: URL, name: String) {
        guard let id = BureauWebApp.id(for: url), app(for: url) == nil else { return }
        apps.append(BureauWebApp(id: id, name: name.isEmpty ? id : name, url: url))
        save()
        BureauBrowser.log("\(id) added to the Dock")
    }

    func remove(_ app: BureauWebApp) {
        apps.removeAll { $0.id == app.id }
        // The microphone and the camera it was allowed go with it.
        let media = UserDefaults.standard.stringArray(forKey: BureauBrowser.mediaKey) ?? []
        UserDefaults.standard.set(media.filter { key in URL(string: "https://" + String(key.split(separator: " ").first ?? "")).map(app.owns) != true },
                                  forKey: BureauBrowser.mediaKey)
        save()
        BureauBrowser.log("\(app.id) taken off the Dock")
    }

    // MARK: icons

    /// Its Dock icon: the Mac app's when the Mac copied it in (icones-mac.sh, as Safari's), else the site's own on a
    /// tile with a Mac icon's margin and corners. Nil until the site's has come.
    func icon(_ app: BureauWebApp) -> UIImage? {
        if let own = DeskIcons.own("web-\(app.id.replacingOccurrences(of: "/", with: "-"))") { return own }
        guard let site = BureauBrowserStore.shared.icon(for: app.url) else { return nil }
        let side: CGFloat = 256, tile = CGRect(x: 25, y: 25, width: 206, height: 206)
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
            let shape = UIBezierPath(roundedRect: tile, cornerRadius: 46)
            UIColor.white.setFill()
            shape.fill()
            shape.addClip()
            // A touch icon fills the tile; a small favicon sits in its middle.
            let full = site.size.width * site.scale >= 100
            site.draw(in: full ? tile : tile.insetBy(dx: 52, dy: 52))
        }
    }

    // MARK: notifications

    /// The page's Notification, which WebKit doesn't give an app's pages: handed to the iPhone's.
    static let script = """
    (function(){if(window.__zerethApp)return;window.__zerethApp=1;
    var post=function(m){try{window.webkit.messageHandlers.zerethApp.postMessage(m)}catch(e){}};
    class N extends EventTarget{constructor(t,o){super();o=o||{};this.title=String(t);this.body=String(o.body||'');this.tag=String(o.tag||'');
    this.data=o.data;this.icon=o.icon||'';this.silent=!!o.silent;post({kind:'notify',title:this.title,body:this.body,tag:this.tag,silent:this.silent});
    var s=this;setTimeout(function(){var e=new Event('show');s.dispatchEvent(e);if(s.onshow)s.onshow(e);},0);}
    close(){}
    static get permission(){return 'granted'} static get maxActions(){return 0}
    static requestPermission(cb){post({kind:'ask'});if(cb)cb('granted');return Promise.resolve('granted');}}
    Object.defineProperty(window,'Notification',{value:N,configurable:true,writable:true});})();
    """

    /// WebKit keeps its message handlers: this one holds nothing but the app it speaks for.
    final class Messages: NSObject, WKScriptMessageHandler {
        let app: BureauWebApp
        init(_ app: BureauWebApp) { self.app = app }
        func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let m = message.body as? [String: Any], app.owns(message.frameInfo.request.url) else { return }
            if m["kind"] as? String == "notify" {
                BureauWebApps.shared.notify(app, title: m["title"] as? String ?? "", body: m["body"] as? String ?? "",
                                            tag: m["tag"] as? String ?? "", silent: m["silent"] as? Bool ?? false)
            } else {
                BureauWebApps.shared.askOnce {}
            }
        }
    }

    private func askOnce(_ then: @escaping @Sendable () -> Void) {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { ok, _ in if ok { then() } }
    }

    private func notify(_ app: BureauWebApp, title: String, body: String, tag: String, silent: Bool) {
        let c = UNMutableNotificationContent()
        c.title = title.isEmpty ? app.name : title
        c.subtitle = title.isEmpty || title == app.name ? "" : app.name
        c.body = body
        c.sound = silent ? nil : .default
        c.threadIdentifier = app.key
        c.userInfo = ["webApp": app.key]
        let request = UNNotificationRequest(identifier: tag.isEmpty ? UUID().uuidString : "\(app.key).\(tag)", content: c, trigger: nil)
        BureauBrowser.log("\(app.name): a notification")
        askOnce { UNUserNotificationCenter.current().add(request) }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler done: @escaping () -> Void) {
        let key = response.notification.request.content.userInfo["webApp"] as? String
        DispatchQueue.main.async {
            MainActor.assumeIsolated { if let key { BureauHub.shared.openDock { $0.key == key } } }
        }
        done()
    }
}
