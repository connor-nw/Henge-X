// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import Network
import UIKit

/// Claude at the desktop (experimental, 2026-12-15): while the desk is up (Bureau.swift), Henge X answers a small HTTP
/// service on port 8765, which a program on the person's Mac relays to (Claude reaches the Mac, not the phone: the Mac
/// finds the phone on its cable or its Wi-Fi as <name>.local). It sees the desk (a picture and what is where) and uses
/// it as the person does: the pointer, clicks, drags, scrolling, keys, the Dock.
///
/// Every request carries the header X-Henge-Token, a random token made once and kept in Henge X; the Mac reads it from
/// the app's container (Library/desk-remote-token.txt, through devicectl, which only a Mac paired with the phone can
/// do). Coordinates are the desk's points from its top left, as in the picture (/screenshot is one pixel per point).
///
///   GET  /state                       the desk: size, apps and their windows, the Dock, the front app, the pointer
///   GET  /screenshot[?scale=s]        the desk as a JPEG
///   POST /move?x=&y=                  the pointer
///   POST /click?x=&y=[&button=right][&count=2]
///   POST /stick?x=&y=                 the touch stick's position to World of Warcraft (-1 to 1, y up)
///   POST /preview[?w=&h=]            the desk as on a display of w by h points, drawn on the phone (none: the phone's)
///   GET  /phone                       the phone's whole window, its controls and iOS's menus included
///   POST /drag?x1=&y1=&x2=&y2=        the left button held from one point to the other
///   POST /scroll?x=&y=&dy=[&dx=]      points the content moves (positive dy: towards the bottom, showing what is above)
///   POST /type                        the body, as typed text ("\n" is Return)
///   POST /key?code=[&flags=]          a key by its Mac key code (36 Return, 48 Tab, 51 Delete, 53 Escape, 123-126
///                                     arrows), flags as AppKit's (1<<17 Shift, 1<<18 Control, 1<<19 Option, 1<<20 Command)
///   POST /open?name=                  a Dock item (Files, Downloads, an app), as a click on it
///   POST /quit?name=                  an open app, as a right click on its Dock icon
///   POST /wow?verify=1|again=1|addons=1|previous=1     Blizzard's build of the game checked against the one here, or taken again; its add-ons' versions, in the log; the client before the last update put back
///   POST /update[?check=1]            the latest version installed (Settings › Software Update); check: only the way to iOS's installer
///
/// A window's title bar has three buttons from its left (close, minimize, full screen), 23 points apart on Henge X's
/// windows and on the bars over Mac apps' windows; its edges and bottom corners resize it.
@MainActor
final class BureauRemote {
    static let shared = BureauRemote()
    static let port: UInt16 = 8765
    private var listener: NWListener?
    let token: String

    private init() {
        let key = "henge.desk.remoteToken"
        if let t = UserDefaults.standard.string(forKey: key), t.count >= 32 {
            token = t
        } else {
            token = (0..<24).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
            UserDefaults.standard.set(token, forKey: key)
        }
        let lib = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        try? token.write(to: lib.appendingPathComponent("desk-remote-token.txt"), atomically: true, encoding: .utf8)
    }

    func start() {
        guard listener == nil else { return }
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let l = try NWListener(using: params, on: NWEndpoint.Port(rawValue: Self.port)!)
            l.newConnectionHandler = { c in BureauRemote.serve(c) }
            l.stateUpdateHandler = { state in BureauHub.log("remote: \(state)") }
            l.start(queue: .global(qos: .userInitiated))
            listener = l
        } catch {
            BureauHub.log("remote: no listener on port \(Self.port): \(error.localizedDescription)")
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    // MARK: HTTP

    struct Request {
        let method: String
        let path: String
        let query: [String: String]
        let headers: [String: String]
        let body: Data
    }

    struct Response {
        var status = 200
        var type = "application/json"
        var body = Data()

        static func json(_ object: Any, status: Int = 200) -> Response {
            Response(status: status, body: (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data())
        }
        static func error(_ status: Int, _ message: String) -> Response { json(["error": message], status: status) }

        var bytes: Data {
            let reason = [200: "OK", 400: "Bad Request", 403: "Forbidden", 404: "Not Found", 409: "Conflict"][status] ?? "Error"
            var d = Data("HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8)
            d.append(body)
            return d
        }
    }

    private final class Buffer { var data = Data() }

    /// One connection: one request, one response.
    nonisolated private static func serve(_ c: NWConnection) {
        c.start(queue: .global(qos: .userInitiated))
        let buffer = Buffer()
        func receive() {
            c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, done, error in
                if let data { buffer.data.append(data) }
                if let request = parse(buffer.data) {
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            BureauRemote.shared.handle(request) { response in
                                c.send(content: response.bytes, completion: .contentProcessed { _ in c.cancel() })
                            }
                        }
                    }
                    return
                }
                if done || error != nil || buffer.data.count > 4 << 20 {
                    c.cancel()
                    return
                }
                receive()
            }
        }
        receive()
    }

    nonisolated private static func parse(_ d: Data) -> Request? {
        guard let end = d.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        var lines = String(decoding: d[d.startIndex..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ").map(String.init)
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        guard d.distance(from: end.upperBound, to: d.endIndex) >= length else { return nil }
        let body = d[end.upperBound..<d.index(end.upperBound, offsetBy: length)]
        let target = first.count > 1 ? first[1] : "/"
        let parts = URLComponents(string: target)
        var query: [String: String] = [:]
        for item in parts?.queryItems ?? [] { query[item.name] = item.value ?? "" }
        return Request(method: first.first ?? "GET", path: parts?.path ?? target, query: query, headers: headers, body: Data(body))
    }

    // MARK: the desk

    private var hub: BureauHub { BureauHub.shared }

    func handle(_ r: Request, reply: @escaping (Response) -> Void) {
        let t = Date()
        let finish: (Response) -> Void = { response in
            BureauHub.log("remote: \(r.method) \(r.path) \(r.query.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "&")) -> \(response.status), \(response.body.count) bytes (\(Int(Date().timeIntervalSince(t) * 1000)) ms)")
            reply(response)
        }
        if r.method == "GET", r.path == "/screenshot", r.headers["x-henge-token"] == token, hub.running {
            screenshot(scale: r.query["scale"].flatMap { Double($0) }.map { CGFloat($0) } ?? 1, reply: finish)
            return
        }
        finish(route(r))
    }

    /// The desk's picture: each Mac app's process draws its own screen to a PNG first (Henge X cannot), then Henge X
    /// draws the desk with them in place (BureauUIView.snapshot).
    private func screenshot(scale: CGFloat, reply: @escaping (Response) -> Void) {
        let macs = hub.entries.filter { $0.kind == .mac && $0.process?.running == true }
        final class Pictures { var byEntry: [ObjectIdentifier: UIImage] = [:] }
        let pictures = Pictures()
        let group = DispatchGroup()
        if let dir = BureauHub.home?.deletingLastPathComponent().appendingPathComponent(".desk-snapshots", isDirectory: true) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for (n, e) in macs.enumerated() {
                let url = dir.appendingPathComponent("\(n).png")
                try? FileManager.default.removeItem(at: url)
                group.enter()
                e.process?.snapshot(to: url.path) { ok in
                    if ok, let image = UIImage(contentsOfFile: url.path) { pictures.byEntry[ObjectIdentifier(e)] = image }
                    group.leave()
                }
            }
        }
        group.notify(queue: .main) {
            MainActor.assumeIsolated {
                let overlays = pictures.byEntry
                if overlays.count < macs.count { BureauHub.log("remote: \(macs.count - overlays.count) of \(macs.count) apps gave no picture") }
                guard let jpeg = self.hub.view?.snapshot(scale: scale, overlays: overlays) else {
                    reply(.error(409, "no picture of the desk"))
                    return
                }
                reply(Response(status: 200, type: "image/jpeg", body: jpeg))
            }
        }
    }

    private func route(_ r: Request) -> Response {
        guard r.headers["x-henge-token"] == token else { return .error(403, "wrong or missing X-Henge-Token") }
        guard hub.running else { return .error(409, "the desktop is not open") }
        func num(_ k: String) -> CGFloat? { r.query[k].flatMap { Double($0) }.map { CGFloat($0) } }
        /// A point from the desk's top left to the desk's own (origin at the bottom left).
        func point(_ xk: String = "x", _ yk: String = "y") -> CGPoint? {
            guard let x = num(xk), let y = num(yk) else { return nil }
            return CGPoint(x: x, y: hub.size.height - y)
        }
        switch (r.method, r.path) {
        case ("GET", "/state"):
            return .json(state())
        case ("POST", "/move"):
            guard let p = point() else { return .error(400, "x and y") }
            hub.mouse(5, p.x, p.y, 0, 0)
            return .json(["ok": true])
        case ("POST", "/click"):
            guard let p = point() else { return .error(400, "x and y") }
            let right = r.query["button"] == "right"
            let count = max(1, min(Int(r.query["count"] ?? "1") ?? 1, 3))
            let flags = UInt(r.query["flags"] ?? "0") ?? 0
            hub.mouse(5, p.x, p.y, 0, flags)
            for n in 1...count {
                hub.mouse(right ? 3 : 1, p.x, p.y, Int32(n), flags)
                hub.mouse(right ? 4 : 2, p.x, p.y, Int32(n), flags)
            }
            return .json(["ok": true, "under": orNull(hub.entry(at: p)?.name)])
        case ("POST", "/drag"):
            guard let a = point("x1", "y1"), let b = point("x2", "y2") else { return .error(400, "x1, y1, x2 and y2") }
            hub.mouse(5, a.x, a.y, 0, 0)
            hub.mouse(1, a.x, a.y, 1, 0)
            let steps = 12
            for i in 1...steps {
                let f = CGFloat(i) / CGFloat(steps)
                hub.mouse(6, a.x + (b.x - a.x) * f, a.y + (b.y - a.y) * f, 1, 0)
            }
            hub.mouse(2, b.x, b.y, 1, 0)
            return .json(["ok": true])
        case ("POST", "/scroll"):
            guard let p = point() else { return .error(400, "x and y") }
            hub.mouse(5, p.x, p.y, 0, 0)
            hub.scroll(p.x, p.y, Double(num("dx") ?? 0), Double(num("dy") ?? 0), 1)
            hub.scroll(p.x, p.y, 0, 0, 8)
            return .json(["ok": true])
        case ("POST", "/type"):
            let text = String(decoding: r.body, as: UTF8.self)
            for ch in text {
                if ch == "\n" { press(36, "\r", 0); continue }
                let (code, shift) = MacKeys.code(for: ch)
                press(code, String(ch), shift ? 1 << 17 : 0)
            }
            return .json(["ok": true, "typed": text.count])
        case ("POST", "/key"):
            guard let code = r.query["code"].flatMap({ UInt16($0) }) else { return .error(400, "code") }
            let flags = UInt(r.query["flags"] ?? "0") ?? 0
            let chars = r.query["chars"] ?? [36: "\r", 48: "\t", 51: "\u{7f}", 53: "\u{1b}", 49: " "][Int(code)] ?? ""
            press(code, chars, flags)
            return .json(["ok": true])
        case ("POST", "/keys"):
            // The keyboard's Command and Control exchanged on the iPhone or not; release: Command let go (after ⌘Tab).
            if let on = r.query["swapped"] { DeskKeys.setSwapped(on != "0") }
            if r.query["release"] != nil { hub.switcher.commit() }
            return .json(["swapped": DeskKeys.swapped, "switcher": hub.switcher.apps.map(\.name), "chosen": hub.switcher.chosen,
                          "search": hub.spotlight.open, "results": hub.spotlight.results.map(\.title)])
        case ("POST", "/stick"):
            // The touch stick's position (x and y from -1 to 1, y up) as the stick sends it to the game.
            guard let x = num("x"), let y = num("y") else { return .error(400, "x and y") }
            hub.stick(x, y)
            return .json(["ok": true, "shown": hub.wantsStick])
        case ("POST", "/preview"):
            // The desk as on a display of w by h points, on the phone; without them, the phone's again.
            hub.preview(num("w").flatMap { w in num("h").map { CGSize(width: w, height: $0) } })
            return .json(["desk": [Int(hub.size.width), Int(hub.size.height)]])
        case ("GET", "/phone"):
            // The phone's whole window as it shows, its own controls and iOS's menus included (Mac apps' hosted
            // pictures excepted: Henge X cannot draw them).
            guard let w = r.query["display"] == nil ? MacScreenHub.shared.view?.window : hub.view?.window, let scene = w.windowScene else { return .error(409, "no window on the phone") }
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let image = UIGraphicsImageRenderer(bounds: w.bounds, format: format).image { _ in
                for win in scene.windows.sorted(by: { $0.windowLevel < $1.windowLevel }) where !win.isHidden {
                    win.drawHierarchy(in: win.convert(win.bounds, to: w), afterScreenUpdates: false)
                }
            }
            guard let jpeg = image.jpegData(compressionQuality: 0.8) else { return .error(409, "no picture of the phone") }
            return Response(status: 200, type: "image/jpeg", body: jpeg)
        case ("POST", "/open"), ("POST", "/quit"):
            guard let name = r.query["name"], !name.isEmpty else { return .error(400, "name") }
            let ok = hub.useDockItem(named: name, quit: r.path == "/quit")
            return ok ? .json(["ok": true]) : .error(404, "no Dock item named \(name)")
        case ("POST", "/wow"):
            // verify: Blizzard's build downloaded apart and compared with the game here; previous: the client before the last update.
            if r.query["verify"] != nil {
                Task.detached { await BlizzardGame.verify() }
                return .json(["ok": true])
            }
            if r.query["addons"] != nil {
                Task.detached { _ = await WoWAddons.check() }
                return .json(["ok": true])
            }
            if r.query["again"] != nil { return StoreClient.shared.getGameAgain() ? .json(["ok": true]) : .error(409, "open the Store first") }
            return r.query["previous"] != nil && WoWFiles.restorePrevious() ? .json(["ok": true]) : .error(409, "verify or previous; no client kept")
        case ("POST", "/update"):
            let ok = ZerethUpdate.shared.remote(onlyConnect: r.query["check"] != nil)
            return ok ? .json(["ok": true]) : .error(409, "no known version, or an update is under way")
        case ("GET", "/patch"):
            let p = ZerethPatch.shared
            return .json(["loaded": p.loaded, "waiting": p.waiting, "failure": orNull(p.failure), "busy": p.busy])
        case ("POST", "/patch"):
            // The patches published for this build: looked for, or taken (Face ID on the iPhone).
            if r.query["check"] != nil { ZerethPatch.shared.check() } else { ZerethPatch.shared.apply() }
            return .json(["ok": true])
        case ("GET", "/smooth"):
            return .json(BureauSmooth.shared.last)
        case ("POST", "/smooth"):
            // The desk's real pictures per second on its display, while the pointer goes round (still=1: not); off: what
            // to leave out meanwhile (glass,shadows,windows,wallpaper). The answer comes with GET /smooth.
            let off = Set((r.query["off"] ?? "").split(separator: ",").map(String.init))
            // like=mouse: moved as a Bluetooth mouse; paced=0 or 1: with or without MousePace, until told otherwise.
            if let on = r.query["paced"] { MacScreenUIView.pacing = on != "0" }
            let ok = BureauSmooth.shared.run(seconds: Double(num("seconds") ?? 5), moving: r.query["still"] == nil, off: off,
                                             mouse: r.query["like"] == "mouse")
            return ok ? .json(["ok": true]) : .error(409, "already measuring, or no desk to measure")
        default:
            return .error(404, "unknown: \(r.method) \(r.path)")
        }
    }

    private func orNull(_ s: String?) -> Any { s.map { $0 as Any } ?? NSNull() }

    private func press(_ code: UInt16, _ chars: String, _ flags: UInt) {
        MacAppInput.key(true, code, chars, flags)
        MacAppInput.key(false, code, chars, flags)
    }

    /// The menu bar's titles, and the open menu's lines.
    private func menuBar(_ box: (CGRect) -> [Int]) -> [[String: Any]] {
        let m = hub.menus, list = m.list, places = m.titles(list)
        return list.enumerated().map { i, menu in
            var d: [String: Any] = ["title": menu.title, "frame": box(places[i]), "open": m.opened == i]
            if m.opened == i, let p = m.panel() {
                d["items"] = zip(menu.items, p.rows).filter { !$0.0.separator }.map { it, r -> [String: Any] in
                    ["title": it.title, "enabled": it.enabled,
                     "frame": box(CGRect(x: p.frame.minX + r.minX, y: p.frame.maxY - r.maxY, width: r.width, height: r.height))]
                }
            }
            return d
        }
    }

    /// What is where, from the desk's top left.
    private func state() -> [String: Any] {
        let h = hub.size.height
        func box(_ r: CGRect) -> [Int] { [Int(r.minX), Int(h - r.maxY), Int(r.width), Int(r.height)] }
        var apps: [[String: Any]] = []
        for e in hub.entries {
            var a: [String: Any] = ["name": e.name, "front": e === hub.focused, "minimized": e.minimized,
                                    "full screen": e.isFull || e.macFull != nil]
            switch e.kind {
            case .mac:
                a["kind"] = "mac app"
                a["windows"] = (e.process?.windows ?? []).map { w -> [String: Any] in
                    var d: [String: Any] = ["frame": box(w.frame), "own": w.titled]
                    if w.titled { d["title bar"] = box(hub.macBar(for: w.frame)) }
                    return d
                }
                if let s = e.process?.status, !s.isEmpty { a["status"] = s }
            case .wow:
                a["kind"] = "game"
                a["windows"] = [["frame": box(e.frame), "title bar": box(e.titleBar)]]
            case .settings:
                a["kind"] = "settings"
                a["windows"] = [["frame": box(e.frame), "title bar": box(e.titleBar)]]
                a["page"] = "\(hub.settings.page)"
            case .store:
                a["kind"] = "store"
                a["windows"] = [["frame": box(e.frame), "title bar": box(e.titleBar)]]
            case .photos, .calendar:
                a["kind"] = "\(e.kind)"
                a["windows"] = [["frame": box(e.frame), "title bar": box(e.titleBar)]]
            case .browser:
                a["kind"] = "browser"
                a["windows"] = [["frame": box(e.frame), "title bar": box(e.titleBar)]]
                if let b = e.browser {
                    a["tabs"] = b.tabs.enumerated().map { i, t -> [String: Any] in
                        ["title": t.title, "url": orNull(t.url?.absoluteString), "active": i == b.active, "loading": t.loading]
                    }
                    if b.editing { a["address field"] = b.text }
                    if let d = b.dialog { a["sheet"] = d.message }
                }
            case .files:
                a["kind"] = "files"
                a["windows"] = [["frame": box(e.frame), "title bar": box(e.titleBar)]]
                a["folder"] = orNull(hub.files.folder?.path)
                a["items"] = hub.files.items.map(\.name)
            }
            apps.append(a)
        }
        let layout = hub.dockLayout()
        let dock = hub.dock.enumerated().map { i, item -> [String: Any] in
            ["name": item.name, "frame": i < layout.items.count ? box(layout.items[i]) : [], "running": hub.isRunning(item.key)]
        }
        return ["desk": [Int(hub.size.width), Int(hub.size.height)], "on": hub.external ? "external display" : "phone",
                "front": orNull(hub.focused?.name), "pointer": [Int(hub.cursor.x), Int(h - hub.cursor.y)], "pointer shape": hub.pointerShape.rawValue,
                "apps": apps, "dock": dock, "menu bar height": Int(BureauHub.menuHeight), "menus": menuBar(box),
                "downloads stack": hub.stackFrame().map { box($0) as Any } ?? NSNull(),
                "touch stick": hub.wantsStick, "lift": Int(hub.lift),
                "button": hub.controlButton.map { box($0) as Any } ?? NSNull(),
                "button menu": hub.controlMenu().map { m in ["frame": box(m.panel), "items": hub.controlItems.map { "\($0)" }] as Any } ?? NSNull(),
                "phone button (window)": hub.phoneButton.map { [Int($0.minX), Int($0.minY), Int($0.width), Int($0.height)] as Any } ?? NSNull()]
    }
}
