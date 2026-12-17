// SPDX-License-Identifier: GPL-2.0-or-later
import ImageIO
import QuartzCore
import SwiftUI
import UIKit

/// The desktop (experimental, 2026-12-14): Henge X's own desk on an external display, with several apps at once, a
/// menu bar, a Dock and Files. Not macOS: the pieces used every day, drawn by Henge X.
///
/// The desk is in points, origin at the bottom left (the Mac's). On an external display, `size` = the display's pixels /
/// `scale` (a 4K display looks like 2560x1440, as a Mac shows a Studio Display by default); with no display, the desk
/// is on the phone itself, as large as a Mac app's screen there (MacAppScreen.screenSize), under the phone's fingers. A Mac app runs in a process of its own
/// (MacProcess) whose screen is the whole desk at that scale, less the menu bar and the Dock (its windows stay out of
/// them): its windows go where the app puts them, as on a Mac. Henge X stacks the apps' screens, front app last, and
/// finds which app a click is for from the windows each process reports ("windows" lines). World of Warcraft and
/// Files are windows Henge X draws itself, with a title bar it moves them by.
///
/// The display takes no input (iOS 27 gives an app's content there only to a non-interactive accessory): the phone is
/// the trackpad and the keyboard (MacScreenView, or a mouse and keyboard paired with it), whose events come here
/// (MacAppInput) and go to the app under the pointer, or to the front app for keys. On the phone, MacScreenView lies
/// over the desk, clear, at the same place, so a finger in touch mode lands where it points.
@MainActor
final class BureauEntry {
    enum Kind { case mac, wow, files }
    let kind: Kind
    /// What the Dock knows it by: an app's path, "wow" or "files".
    let key: String
    let name: String
    var process: MacProcess?
    /// A window Henge X draws (the game's, Files'): its frame on the desk, title bar included.
    var frame = CGRect.zero
    /// The game's own screen in its points (World of Warcraft draws at 2x: half the window's pixels).
    var gameSize = CGSize.zero
    var view: UIView?
    /// Minimized (the yellow button): hidden until its Dock icon is clicked.
    var minimized = false
    /// Full screen (the green button) for a window Henge X draws: its frame before, to go back to.
    var savedFrame: CGRect?
    /// Full screen for one of a Mac app's windows: which, and its frame before.
    var macFull: (index: Int, saved: CGRect)?
    var isFull: Bool { savedFrame != nil }

    init(_ kind: Kind, key: String, name: String) {
        self.kind = kind
        self.key = key
        self.name = name
    }

    /// Below the title bar (full screen: all of it; the title bar comes over it when the pointer goes to the top).
    var content: CGRect {
        isFull ? frame : CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height - BureauHub.titleHeight)
    }
    var titleBar: CGRect {
        CGRect(x: frame.minX, y: frame.maxY - BureauHub.titleHeight, width: frame.width, height: BureauHub.titleHeight)
    }
    var closeButton: CGRect { BureauHub.light(0, in: titleBar, spacing: 20) }
    var backButton: CGRect { CGRect(x: frame.minX + 66, y: frame.maxY - 24, width: 24, height: 20) }
}

struct BureauDockItem {
    /// "files", "wow", "downloads", or a Mac app's path.
    let key: String
    let name: String
    let app: MacApp?
}

@MainActor
final class BureauHub {
    static let shared = BureauHub()
    /// An external display's pixels per point of the desk.
    static let scale: CGFloat = 1.5
    static let menuHeight: CGFloat = 26
    static let titleHeight: CGFloat = 28
    /// The title bar the desk draws over each of a Mac app's own windows (the app draws none of its own here: Helium's
    /// window had nothing to move it by, 2026-12-15). The app's windows stay below the menu bar with room for it.
    static let macBar: CGFloat = 24
    static let dockIcon: CGFloat = 52
    static let dockPad: CGFloat = 10
    static let dockGap: CGFloat = 12
    static let dockBottom: CGFloat = 8
    /// What the Dock keeps at the bottom: windows stay above it.
    static var dockReserve: CGFloat { dockBottom + dockIcon + 2 * dockPad + 6 }

    weak var view: BureauUIView?
    weak var display: UIScreen?
    /// On an external display, or on the phone.
    private(set) var external = false
    private(set) var size = CGSize(width: 2560, height: 1440)
    /// The pixels the apps draw per point of the desk.
    private(set) var pixelScale: CGFloat = 1.5
    /// Back to front.
    private(set) var entries: [BureauEntry] = []
    private(set) var focused: BureauEntry?
    private(set) var cursor = CGPoint(x: 1280, y: 720)
    private(set) var dock: [BureauDockItem] = []
    let files = BureauFiles()
    private(set) var running = false
    /// A press's app, which gets the drag and the release wherever the pointer goes.
    private var captured: BureauEntry?
    /// A window being moved by its title bar.
    private var moving: (entry: BureauEntry, from: CGPoint, origin: CGPoint)?
    /// A Mac app's window being moved by the title bar the desk draws over it (its index in the process's windows).
    private var movingMac: (entry: BureauEntry, index: Int, from: CGPoint, origin: CGPoint)?
    /// A window being resized by its edges: Henge X's (index nil) or a Mac app's.
    private var resizing: (entry: BureauEntry, index: Int?, edges: Edges, from: CGPoint, start: CGRect, sent: Date)?
    /// In full screen, the window whose title bar shows over it (the pointer at the top), and whether the Dock shows
    /// (the pointer at the bottom).
    private(set) var revealed: BureauEntry?
    private(set) var dockShown = false

    struct Edges: OptionSet {
        let rawValue: Int
        static let left = Edges(rawValue: 1), right = Edges(rawValue: 2), bottom = Edges(rawValue: 4)
    }

    /// What is at a point of a window: its content, its title bar and buttons (0 close, 1 minimize, 2 full screen),
    /// Files' back button, or an edge it is resized by.
    enum Part {
        case content, titleBar, light(Int), back, resize(Edges)
    }

    struct Hit {
        let entry: BureauEntry
        /// The Mac app's window (its index in the process's windows); nil for a window Henge X draws.
        let index: Int?
        let part: Part
    }

    /// The front app is full screen: the menu bar and the Dock hide (they come back at the top and bottom edges).
    var chromeHidden: Bool {
        guard let f = focused, !f.minimized else { return false }
        return f.isFull || f.macFull != nil
    }

    /// A title bar's button, from its left: 0 close, 1 minimize, 2 full screen.
    static func light(_ i: Int, in bar: CGRect, spacing: CGFloat) -> CGRect {
        CGRect(x: bar.minX + 4 + CGFloat(i) * spacing, y: bar.midY - 10, width: spacing, height: 20)
    }
    private var dockPressed: Int?
    private var wheel: CGFloat = 0

    nonisolated static func log(_ message: String) { HengeLog.log("desk", message) }

    /// Every app's home on the desk (the app group's, so the apps' processes and Files share it): Downloads,
    /// Documents, Desktop.
    nonisolated static var home: URL? {
        guard let id = Bundle.main.bundleIdentifier,
              let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group." + id) else { return nil }
        return group.appendingPathComponent("Home", isDirectory: true)
    }

    // MARK: the display

    /// Posted when the desk should move: an external display came while it was on the phone, or the display it was on
    /// went. BureauScreen ends the session and starts it again where it now belongs.
    static let displayChanged = Notification.Name("HengeDeskDisplayChanged")
    /// An external display's view that came while the desk was on the phone: it takes the desk once the phone's goes.
    private weak var waiting: BureauUIView?

    func attach(_ v: BureauUIView, screen: UIScreen) {
        if let view, view !== v, view.window != nil {
            if v.external, !view.external {
                Self.log("an external display came: the desk moves there")
                waiting = v
                NotificationCenter.default.post(name: Self.displayChanged, object: nil)
                return
            }
            Self.log("another display for the desk while it has one: left out")
            return
        }
        view = v
        display = screen
        external = v.external
        if v.external {
            MacExternalUIView.logModes(screen)
            MacExternalUIView.chooseLargestMode(screen)
            let px = screen.currentMode?.size ?? screen.nativeBounds.size
            size = CGSize(width: (max(px.width, px.height) / Self.scale).rounded(),
                          height: (min(px.width, px.height) / Self.scale).rounded())
            pixelScale = Self.scale
            Self.log("display \(Int(px.width))x\(Int(px.height)) px: desk \(Int(size.width))x\(Int(size.height)) pt at \(Self.scale)x")
        } else {
            size = MacAppScreen.screenSize()
            pixelScale = min(UIScreen.main.scale, 2) // the apps draw in software: 2x at most
            Self.log("no external display: the desk on the phone, \(Int(size.width))x\(Int(size.height)) pt at \(pixelScale)x")
        }
        cursor = CGPoint(x: size.width / 2, y: size.height / 2)
        v.rebuild()
    }

    func detach(_ v: BureauUIView) {
        if waiting === v { waiting = nil }
        guard view === v else { return }
        view = nil
        display = nil
        if let w = waiting, let screen = w.window?.windowScene?.screen {
            waiting = nil
            attach(w, screen: screen)
        } else if v.external, running {
            Self.log("the external display went: the desk comes back to the phone")
            NotificationCenter.default.post(name: Self.displayChanged, object: nil)
        }
    }

    // MARK: the session

    func begin() {
        guard !running else { return }
        running = true
        if let home = Self.home {
            for sub in ["Downloads", "Documents", "Desktop"] {
                try? FileManager.default.createDirectory(at: home.appendingPathComponent(sub), withIntermediateDirectories: true)
            }
        }
        if MacAppsStore.shared.apps.isEmpty { MacAppsStore.shared.reload() }
        dock = makeDock()
        files.setUp()
        files.onChange = { [weak self] in self?.view?.filesChanged() }
        Self.log("desktop up: \(dock.count) items in the Dock (\(dock.map(\.name).joined(separator: ", ")))")
        view?.rebuild()
        BureauRemote.shared.start()
    }

    func end() {
        guard running else { return }
        running = false
        BureauRemote.shared.stop()
        for e in entries { e.process?.stop() }
        entries.removeAll()
        focused = nil
        captured = nil
        moving = nil
        view?.rebuild()
        Self.log("desktop closed")
    }

    /// Once a second, from the display's view: the Dock follows the apps brought in.
    func tick() {
        let now = makeDock()
        if now.map(\.key) != dock.map(\.key) {
            dock = now
            Self.log("Dock: \(dock.map(\.name).joined(separator: ", "))")
            view?.dockChanged()
        }
    }

    private func makeDock() -> [BureauDockItem] {
        var items = [BureauDockItem(key: "files", name: "Files", app: nil)]
        for app in MacAppsStore.shared.apps where app.url.pathExtension.lowercased() == "app" {
            items.append(BureauDockItem(key: app.url.path, name: app.name, app: app))
        }
        if WoWFiles.home != nil { items.append(BureauDockItem(key: "wow", name: "World of Warcraft", app: nil)) }
        items.append(BureauDockItem(key: "downloads", name: "Downloads", app: nil))
        return items
    }

    /// What the processes are doing while they start or when something went wrong, for the note over the Dock.
    var note: String {
        entries.compactMap { e in
            guard let s = e.process?.status, !s.isEmpty else { return nil }
            return "\(e.name): \(s)"
        }.joined(separator: "   ")
    }

    func isRunning(_ key: String) -> Bool { entries.contains { $0.key == key } }

    // MARK: the Dock's place

    /// The Dock and its items, on the desk.
    func dockLayout() -> (frame: CGRect, items: [CGRect], separator: CGFloat?) {
        let n = dock.count, icon = Self.dockIcon, gap = Self.dockGap, pad = Self.dockPad, sepGap: CGFloat = 14
        let hasSeparator = n > 1 && dock.last?.key == "downloads"
        let width = CGFloat(n) * icon + CGFloat(max(n - 1, 0)) * gap + 2 * pad + (hasSeparator ? sepGap : 0)
        let frame = CGRect(x: ((size.width - width) / 2).rounded(), y: Self.dockBottom, width: width, height: icon + 2 * pad)
        var x = frame.minX + pad
        var rects: [CGRect] = []
        var separator: CGFloat?
        for i in 0..<n {
            if hasSeparator && i == n - 1 {
                separator = x - gap / 2 + sepGap / 2
                x += sepGap
            }
            rects.append(CGRect(x: x, y: frame.minY + pad, width: icon, height: icon))
            x += icon + gap
        }
        return (frame, rects, separator)
    }

    private func dockIndex(at p: CGPoint) -> Int? {
        let layout = dockLayout()
        guard layout.frame.insetBy(dx: -2, dy: -2).contains(p) else { return nil }
        return layout.items.firstIndex { $0.insetBy(dx: -Self.dockGap / 2, dy: -Self.dockPad).contains(p) }
    }

    // MARK: input from the phone (MacAppInput)

    func pointer(at p: CGPoint) {
        cursor = p
        // Full screen: the title bar comes when the pointer reaches the top, the Dock when it reaches the bottom.
        if chromeHidden, let f = focused {
            let bar = p.y >= size.height - 4 || (revealed === f && p.y >= size.height - Self.titleHeight - 8)
            let dockNow = p.y <= 3 || (dockShown && dockLayout().frame.insetBy(dx: -12, dy: -12).contains(p))
            if bar != (revealed === f) || dockNow != dockShown {
                revealed = bar ? f : nil
                dockShown = dockNow
                view?.chromeChanged()
            }
        } else if revealed != nil || dockShown {
            revealed = nil
            dockShown = false
            view?.chromeChanged()
        }
        view?.placeCursor()
    }

    func mouse(_ type: Int32, _ x: Double, _ y: Double, _ clicks: Int32, _ flags: UInt) {
        let p = CGPoint(x: x, y: y)
        pointer(at: p)
        switch type {
        case 1, 3, 25: press(type, p, clicks, flags)
        case 2, 4, 26: release(type, p, clicks, flags)
        default: move(type, p, clicks, flags)
        }
    }

    private var dockVisible: Bool { !chromeHidden || dockShown }

    private func press(_ type: Int32, _ p: CGPoint, _ clicks: Int32, _ flags: UInt) {
        let at = "\(Int(p.x)),\(Int(p.y))", button = type == 1 ? "press" : type == 3 ? "right press" : "other press"
        if dockVisible, let i = dockIndex(at: p) {
            Self.log("\(button) at \(at): the Dock's \(dock[i].name)")
            if type == 1 { dockPressed = i } else if type == 3 { quit(dockItem: i) }
            return
        }
        if !chromeHidden && p.y >= size.height - Self.menuHeight { Self.log("\(button) at \(at): the menu bar"); return }
        guard let h = hit(at: p) else { Self.log("\(button) at \(at): the desk"); return }
        let e = h.entry
        if focused !== e { focus(e) }
        switch h.part {
        case .light(let n):
            Self.log("\(button) at \(at): \(e.name)'s \(["close", "minimize", "full screen"][n]) button")
            guard type == 1 else { return }
            switch n {
            case 0:
                if let i = h.index {
                    if e.macFull?.index == i { e.macFull = nil; view?.chromeChanged() }
                    e.process?.send("winclose \(i)")
                } else {
                    close(e)
                }
            case 1: minimize(e)
            default: toggleFullScreen(e, index: h.index)
            }
        case .back:
            if type == 1 { files.up() }
        case .titleBar:
            Self.log("\(button) at \(at): \(e.name)'s title bar")
            guard type == 1, !e.isFull, e.macFull?.index != h.index || h.index == nil else { return }
            if let i = h.index, let w = e.process?.windows[safe: i] {
                movingMac = (e, i, p, w.frame.origin)
            } else {
                moving = (e, p, e.frame.origin)
            }
        case .resize(let edges):
            Self.log("\(button) at \(at): \(e.name)'s edge")
            guard type == 1 else { return }
            let start = h.index.flatMap { e.process?.windows[safe: $0]?.frame } ?? e.frame
            resizing = (e, h.index, edges, p, start, .distantPast)
        case .content:
            Self.log("\(button) at \(at): \(e.name)")
            captured = e
            deliver(e, type, p, clicks, flags)
        }
    }

    private func release(_ type: Int32, _ p: CGPoint, _ clicks: Int32, _ flags: UInt) {
        if let d = dockPressed {
            dockPressed = nil
            if dockIndex(at: p) == d { open(dockItem: d) }
            return
        }
        if let m = moving {
            moving = nil
            Self.log("\(m.entry.name)'s window moved to \(Int(m.entry.frame.minX)),\(Int(m.entry.frame.minY))")
            return
        }
        if let m = movingMac {
            movingMac = nil
            Self.log("\(m.entry.name)'s window \(m.index) moved by \(Int(p.x - m.from.x)),\(Int(p.y - m.from.y))")
            return
        }
        if let r = resizing {
            resizing = nil
            if let i = r.index, let w = r.entry.process?.windows[safe: i] {
                r.entry.process?.setWindowFrame(i, w.frame, free: false, send: true)
            } else if r.entry.kind == .wow {
                gameFitsWindow(r.entry)
            }
            let f = r.index.flatMap { r.entry.process?.windows[safe: $0]?.frame } ?? r.entry.frame
            Self.log("\(r.entry.name)'s window resized to \(Int(f.width))x\(Int(f.height))")
            return
        }
        if let c = captured {
            captured = nil
            deliver(c, type, p, clicks, flags)
        }
    }

    private func move(_ type: Int32, _ p: CGPoint, _ clicks: Int32, _ flags: UInt) {
        if let m = moving {
            var o = CGPoint(x: m.origin.x + p.x - m.from.x, y: m.origin.y + p.y - m.from.y)
            let f = m.entry.frame
            o.x = min(max(o.x, 80 - f.width), size.width - 80)
            o.y = min(max(o.y, Self.dockReserve + Self.titleHeight - f.height), size.height - Self.menuHeight - f.height)
            m.entry.frame.origin = o
            view?.layout(m.entry)
            return
        }
        if let m = movingMac, let w = m.entry.process?.windows[safe: m.index] {
            // Where the app keeps its windows (NSScreen's visibleFrame: below the menu bar and this bar, above the Dock).
            var o = CGPoint(x: m.origin.x + p.x - m.from.x, y: m.origin.y + p.y - m.from.y)
            let top = size.height - Self.menuHeight - Self.macBar
            o.x = min(max(o.x, 0), max(size.width - w.frame.width, 0))
            o.y = min(max(o.y, Self.dockReserve), max(top - w.frame.height, Self.dockReserve))
            m.entry.process?.moveWindow(m.index, to: CGPoint(x: o.x.rounded(), y: o.y.rounded()))
            view?.update(m.entry)
            return
        }
        if let r = resizing {
            let dx = p.x - r.from.x, dy = p.y - r.from.y
            var f = r.start
            let minW: CGFloat = 320, minH: CGFloat = r.index == nil ? 220 : 200
            if r.edges.contains(.right) { f.size.width = max(minW, r.start.width + dx) }
            if r.edges.contains(.left) {
                let w = max(minW, r.start.width - dx)
                f.origin.x = r.start.maxX - w
                f.size.width = w
            }
            if r.edges.contains(.bottom) {
                let h = max(minH, r.start.height - dy)
                f.origin.y = r.start.maxY - h
                f.size.height = h
            }
            f = CGRect(x: f.minX.rounded(), y: f.minY.rounded(), width: f.width.rounded(), height: f.height.rounded())
            if let i = r.index {
                // The app relays itself out at each size: at most 20 sizes a second, the last one on release.
                let now = Date()
                let send = now.timeIntervalSince(r.sent) > 0.05
                if send { resizing?.sent = now }
                r.entry.process?.setWindowFrame(i, f, free: false, send: send)
                view?.update(r.entry)
            } else {
                r.entry.frame = f
                view?.layout(r.entry)
            }
            return
        }
        if let c = captured {
            deliver(c, type, p, clicks, flags)
            return
        }
        if let h = hit(at: p), case .content = h.part, h.entry.kind != .files {
            deliver(h.entry, 5, p, 0, flags)
        }
    }

    func scroll(_ x: Double, _ y: Double, _ dx: Double, _ dy: Double, _ phase: Int32) {
        let p = CGPoint(x: x, y: y)
        guard let h = hit(at: p), case .content = h.part else { return }
        let e = h.entry
        switch e.kind {
        case .mac:
            e.process?.send("scroll \(p.x) \(p.y) \(dx) \(dy) \(phase)")
        case .wow:
            let l = local(e, p)
            e.process?.send("scroll \(l.x) \(l.y) \(dx) \(dy) \(phase)")
        case .files:
            // The content follows the fingers: moving it down shows the rows above.
            wheel += CGFloat(dy)
            let row = BureauFiles.rowHeight
            while wheel >= row { wheel -= row; files.scroll(by: -1) }
            while wheel <= -row { wheel += row; files.scroll(by: 1) }
        }
    }

    func key(_ down: Bool, _ code: UInt16, _ chars: String, _ flags: UInt) {
        // Control-Command-F: full screen on or off for the front window, as on a Mac.
        if code == 3 && flags & (1 << 18) != 0 && flags & (1 << 20) != 0 {
            if down, let e = focused, !e.minimized { toggleFullScreen(e, index: frontWindow(e)) }
            return
        }
        guard let e = focused, e.kind != .files, !e.minimized else { return }
        let hex = chars.utf8.map { String(format: "%02x", $0) }.joined()
        e.process?.send("key \(down ? 1 : 0) \(code) \(flags) \(hex)")
    }

    /// A mouse's raw movement (the phone's GCMouse): the game turns its camera with it while it holds the pointer.
    func raw(_ dx: Double, _ dy: Double) {
        guard let e = focused, e.kind == .wow, captured === e || e.content.contains(cursor) else { return }
        e.process?.send("raw \(dx) \(dy)")
    }

    private func deliver(_ e: BureauEntry, _ type: Int32, _ p: CGPoint, _ clicks: Int32, _ flags: UInt) {
        switch e.kind {
        case .mac:
            e.process?.send("mouse \(type) \(p.x) \(p.y) \(clicks) \(flags)")
        case .wow:
            let l = local(e, p)
            e.process?.send("mouse \(type) \(l.x) \(l.y) \(clicks) \(flags)")
        case .files:
            guard type == 1 else { return }
            let c = e.content
            files.click(at: CGPoint(x: p.x - c.minX, y: c.maxY - p.y), height: c.height, double: clicks >= 2)
        }
    }

    /// A desk point in the game's own screen (its points, origin at the bottom left).
    private func local(_ e: BureauEntry, _ p: CGPoint) -> CGPoint {
        let c = e.content, g = e.gameSize
        guard c.width > 0, c.height > 0 else { return .zero }
        return CGPoint(x: (p.x - c.minX) * g.width / c.width, y: (p.y - c.minY) * g.height / c.height)
    }

    /// The title bar the desk draws over a Mac app's window.
    func macBar(for f: CGRect) -> CGRect { CGRect(x: f.minX, y: f.maxY, width: f.width, height: Self.macBar) }

    /// The title bar over a Mac app's full-screen window, when it shows (the top of the desk).
    var fullBar: CGRect { CGRect(x: 0, y: size.height - Self.macBar, width: size.width, height: Self.macBar) }

    /// The edges of a window a point is on: a band outside it, and a thin one inside (a scroll bar keeps its clicks).
    private func edges(of f: CGRect, at p: CGPoint) -> Edges {
        let out: CGFloat = 8, inside: CGFloat = 2
        guard f.insetBy(dx: -out, dy: -out).contains(p), !f.insetBy(dx: inside, dy: inside).contains(p) else { return [] }
        var e: Edges = []
        if p.x <= f.minX + inside { e.insert(.left) }
        if p.x >= f.maxX - inside { e.insert(.right) }
        if p.y <= f.minY + inside { e.insert(.bottom) }
        // The bottom corners are easier to catch.
        if p.y <= f.minY + 14 && p.x >= f.maxX - 14 && !f.insetBy(dx: inside, dy: inside).contains(p) { e = [.right, .bottom] }
        if p.y <= f.minY + 14 && p.x <= f.minX + 14 && !f.insetBy(dx: inside, dy: inside).contains(p) { e = [.left, .bottom] }
        if p.y > f.maxY { e = [] } // above: the title bar's
        return e
    }

    private func barPart(_ bar: CGRect, _ p: CGPoint, spacing: CGFloat, back: CGRect? = nil) -> Part {
        for n in 0..<3 where Self.light(n, in: bar, spacing: spacing).contains(p) { return .light(n) }
        if let back, back.contains(p) { return .back }
        return .titleBar
    }

    /// What is at a point, in the front-most window there (minimized apps left out).
    func hit(at p: CGPoint) -> Hit? {
        for e in entries.reversed() where !e.minimized {
            switch e.kind {
            case .wow, .files:
                let back = e.kind == .files ? e.backButton : nil
                if e.isFull {
                    if revealed === e, e.titleBar.contains(p) {
                        return Hit(entry: e, index: nil, part: barPart(e.titleBar, p, spacing: 20, back: back))
                    }
                    if e.frame.contains(p) { return Hit(entry: e, index: nil, part: .content) }
                    continue
                }
                if e.titleBar.contains(p) { return Hit(entry: e, index: nil, part: barPart(e.titleBar, p, spacing: 20, back: back)) }
                let edge = edges(of: e.frame, at: p)
                if !edge.isEmpty { return Hit(entry: e, index: nil, part: .resize(edge)) }
                if e.frame.contains(p) { return Hit(entry: e, index: nil, part: .content) }
            case .mac:
                guard let ws = e.process?.windows else { continue }
                for i in ws.indices.reversed() {
                    let w = ws[i]
                    if e.macFull?.index == i {
                        if revealed === e, fullBar.contains(p) { return Hit(entry: e, index: i, part: barPart(fullBar, p, spacing: 19)) }
                        if w.frame.contains(p) { return Hit(entry: e, index: i, part: .content) }
                        continue
                    }
                    if w.titled {
                        let bar = macBar(for: w.frame)
                        if bar.contains(p) { return Hit(entry: e, index: i, part: barPart(bar, p, spacing: 19)) }
                        let edge = edges(of: w.frame, at: p)
                        if !edge.isEmpty { return Hit(entry: e, index: i, part: .resize(edge)) }
                    }
                    if w.frame.insetBy(dx: w.titled ? 0 : -4, dy: w.titled ? 0 : -4).contains(p) {
                        return Hit(entry: e, index: i, part: .content)
                    }
                }
            }
        }
        return nil
    }

    /// A place a window is moved or resized by (a title bar, not its buttons, or an edge): one finger there moves or
    /// resizes it in touch mode.
    func isHandle(at p: CGPoint) -> Bool {
        guard let h = hit(at: p) else { return false }
        switch h.part {
        case .titleBar, .resize: return true
        default: return false
        }
    }

    /// The front-most app with a window at a point.
    func entry(at p: CGPoint) -> BureauEntry? { hit(at: p)?.entry }

    /// The pointer is over the game's picture, which draws its own.
    var pointerInGame: Bool {
        guard let h = hit(at: cursor), h.entry.kind == .wow, case .content = h.part else { return false }
        return true
    }

    /// A Mac app's front window that has a title bar (the one full screen if there is one).
    private func frontWindow(_ e: BureauEntry) -> Int? {
        guard e.kind == .mac else { return nil }
        if let full = e.macFull { return full.index }
        return e.process?.windows.lastIndex { $0.titled }
    }

    /// Full screen on or off: a window Henge X draws fills the desk (the game drawn at the new size); a Mac app's window
    /// is given the whole desk by its process, past the menu bar and Dock it otherwise stays clear of.
    func toggleFullScreen(_ e: BureauEntry, index: Int?) {
        switch e.kind {
        case .wow, .files:
            if let saved = e.savedFrame {
                e.frame = saved
                e.savedFrame = nil
            } else {
                e.savedFrame = e.frame
                e.frame = CGRect(origin: .zero, size: size)
            }
            if e.kind == .wow { gameFitsWindow(e) }
            view?.layout(e)
            Self.log("\(e.name): full screen \(e.isFull ? "on" : "off")")
        case .mac:
            if let full = e.macFull {
                e.macFull = nil
                e.process?.setWindowFrame(full.index, full.saved, free: false, send: true)
                Self.log("\(e.name): full screen off")
            } else if let i = index, let w = e.process?.windows[safe: i] {
                e.macFull = (i, w.frame)
                e.process?.setWindowFrame(i, CGRect(origin: .zero, size: size), free: true, send: true)
                Self.log("\(e.name): window \(i) full screen")
            }
            view?.update(e)
        }
        revealed = nil
        dockShown = false
        view?.chromeChanged()
    }

    /// The game's screen made the window's size again, drawn at 2x on its pixels (after a resize or full screen).
    private func gameFitsWindow(_ e: BureauEntry) {
        let c = e.content.size
        e.gameSize = CGSize(width: (c.width * pixelScale / 2).rounded(), height: (c.height * pixelScale / 2).rounded())
        view?.layout(e)
        Self.log("\(e.name): game screen \(Int(e.gameSize.width))x\(Int(e.gameSize.height)) pt at 2x")
    }

    /// The yellow button: the app goes to its Dock icon, which brings it back.
    private func minimize(_ e: BureauEntry) {
        e.minimized = true
        if captured === e { captured = nil }
        if revealed === e { revealed = nil }
        focused = entries.last { !$0.minimized }
        view?.restack()
        view?.chromeChanged()
        Self.log("\(e.name) minimized")
    }

    // MARK: apps and windows

    func focus(_ e: BureauEntry) {
        if e.minimized {
            e.minimized = false
            Self.log("\(e.name) back from the Dock")
        }
        if let i = entries.firstIndex(where: { $0 === e }) {
            entries.remove(at: i)
            entries.append(e)
        }
        focused = e
        view?.restack()
    }

    private func add(_ e: BureauEntry) {
        entries.append(e)
        focused = e
        view?.add(e)
    }

    private func remove(_ e: BureauEntry) {
        guard let i = entries.firstIndex(where: { $0 === e }) else { return }
        entries.remove(at: i)
        if captured === e { captured = nil }
        if moving?.entry === e { moving = nil }
        if movingMac?.entry === e { movingMac = nil }
        if resizing?.entry === e { resizing = nil }
        if revealed === e { revealed = nil }
        if focused === e { focused = entries.last { !$0.minimized } }
        view?.chromeChanged()
        view?.remove(e)
        Self.log("\(e.name) closed")
    }

    private func close(_ e: BureauEntry) {
        e.process?.stop()
        remove(e)
    }

    /// A Dock item by its name (case and accents aside), opened as a click on it does, or its app quit as a right
    /// click does (BureauRemote).
    func useDockItem(named name: String, quit: Bool) -> Bool {
        let want = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        guard let i = dock.firstIndex(where: { $0.name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) == want })
                ?? dock.firstIndex(where: { $0.name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).contains(want) })
        else { return false }
        if quit { self.quit(dockItem: i) } else { open(dockItem: i) }
        return true
    }

    private func quit(dockItem i: Int) {
        guard i < dock.count, let e = entries.first(where: { $0.key == dock[i].key }) else { return }
        Self.log("quitting \(e.name) from the Dock")
        close(e)
    }

    private func open(dockItem i: Int) {
        guard i < dock.count else { return }
        let item = dock[i]
        if item.key == "downloads" {
            if let d = Self.home?.appendingPathComponent("Downloads") { files.go(d) }
            showFiles()
            return
        }
        if let e = entries.first(where: { $0.key == item.key }) {
            focus(e)
            return
        }
        switch item.key {
        case "files": showFiles()
        case "wow": openWoW()
        default: if let app = item.app { open(app) }
        }
    }

    private func showFiles() {
        if let e = entries.first(where: { $0.kind == .files }) {
            focus(e)
            return
        }
        let e = BureauEntry(.files, key: "files", name: "Files")
        let w: CGFloat = min(960, size.width - 80), h: CGFloat = min(600, size.height - Self.menuHeight - Self.dockReserve - 40)
        e.frame = CGRect(x: min(120, (size.width - w) / 2).rounded(), y: (size.height - Self.menuHeight - 20 - h).rounded(),
                         width: w, height: h)
        add(e)
    }

    /// A Mac app in a process of its own, on the whole desk.
    private func open(_ app: MacApp) {
        let e = BureauEntry(.mac, key: app.url.path, name: app.name)
        add(e)
        let url = app.url, desk = self.size
        Task {
            let path = await Task.detached(priority: .userInitiated) { MacProcess.reachablePath(for: url) }.value
            guard entries.contains(where: { $0 === e }) else { return }
            var extra: [String: Any] = ["insets": "\(Int(Self.menuHeight + Self.macBar)),\(Int(Self.dockReserve))"]
            if let home = Self.home { extra["home"] = home.path }
            let p = MacProcess(appPath: path, screen: desk, scale: pixelScale, extra: extra)
            p.onChange = { [weak self, weak e, weak p] in
                guard let self, let e, let p else { return }
                if !p.running { self.remove(e) } else { self.view?.update(e) }
            }
            e.process = p
            Self.log("opening \(app.name) (\(path)) on the desk: screen \(Int(desk.width))x\(Int(desk.height)) pt at \(pixelScale)x")
            p.start()
        }
    }

    /// World of Warcraft in a window: its process's own view controller (as WoWScreen on the phone), drawing at 2x
    /// on the window's pixels.
    private func openWoW() {
        let e = BureauEntry(.wow, key: "wow", name: "World of Warcraft")
        let room = CGSize(width: size.width - 80, height: size.height - Self.menuHeight - Self.dockReserve - Self.titleHeight - 30)
        var g = CGSize(width: 1600, height: 900)
        let fit = min(1, room.width / g.width, room.height / g.height)
        g = CGSize(width: (g.width * fit).rounded(), height: (g.height * fit).rounded())
        e.frame = CGRect(x: ((size.width - g.width) / 2).rounded(),
                         y: (Self.dockReserve + (room.height - g.height) / 2 + 10).rounded(),
                         width: g.width, height: g.height + Self.titleHeight)
        // The window's pixels are the desk's points times the pixel scale; the game draws at 2x on them.
        e.gameSize = CGSize(width: (g.width * pixelScale / 2).rounded(), height: (g.height * pixelScale / 2).rounded())
        add(e)
        Task {
            let (home, hasClient) = await Task.detached(priority: .userInitiated) { WoWFiles.prepare() }.value
            guard entries.contains(where: { $0 === e }) else { return }
            guard let home, hasClient else {
                Self.log("World of Warcraft: \(home == nil ? "no app group" : "not copied from the Mac yet")")
                remove(e)
                return
            }
            let p = MacProcess(appPath: nil, extensionFile: "HengeWoWProcess.appex",
                               extra: ["flavor": WoWFiles.flavor, "home": home.path, "scene": true, "scale": 2], asView: true)
            p.onChange = { [weak self, weak e, weak p] in
                guard let self, let e, let p else { return }
                if !p.running && p.remote == nil { self.remove(e) } else { self.view?.update(e) }
            }
            e.process = p
            Self.log("opening World of Warcraft on the desk: window \(Int(g.width))x\(Int(g.height)) pt, game \(Int(e.gameSize.width))x\(Int(e.gameSize.height)) pt at 2x")
            p.start()
        }
    }
}

// MARK: - Files

/// Files: the desk's home (Downloads, Documents, Desktop, shared with the apps) and Henge X's own Documents (the
/// folder the iPhone's Files app shows as Henge X's).
@MainActor
final class BureauFiles {
    struct Place {
        let name: String
        let symbol: String
        let url: URL
    }
    struct Item {
        let url: URL
        let name: String
        let folder: Bool
        let size: Int64
        let date: Date?
    }

    static let rowHeight: CGFloat = 26
    static let headerHeight: CGFloat = 26
    static let sidebarWidth: CGFloat = 190
    static let placeHeight: CGFloat = 30

    private(set) var places: [Place] = []
    private(set) var folder: URL?
    private(set) var items: [Item] = []
    private(set) var selected: Int?
    private(set) var first = 0
    var onChange: (() -> Void)?

    func setUp() {
        var p: [Place] = []
        if let home = BureauHub.home {
            p.append(Place(name: "Downloads", symbol: "arrow.down.circle", url: home.appendingPathComponent("Downloads")))
            p.append(Place(name: "Documents", symbol: "doc", url: home.appendingPathComponent("Documents")))
            p.append(Place(name: "Desktop", symbol: "menubar.dock.rectangle", url: home.appendingPathComponent("Desktop")))
        }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        p.append(Place(name: "Henge X", symbol: "iphone", url: docs))
        places = p
        if folder == nil, let start = p.first { go(start.url) } else { load() }
    }

    var title: String {
        guard let folder else { return "Files" }
        return places.first { $0.url.standardizedFileURL == folder.standardizedFileURL }?.name ?? folder.lastPathComponent
    }

    var atPlace: Bool {
        guard let folder else { return true }
        return places.contains { $0.url.standardizedFileURL == folder.standardizedFileURL }
    }

    func go(_ url: URL) {
        folder = url
        selected = nil
        first = 0
        load()
    }

    func up() {
        guard let folder, !atPlace else { return }
        go(folder.deletingLastPathComponent())
    }

    func load() {
        guard let folder else { return }
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys,
                                                                 options: [.skipsHiddenFiles])) ?? []
        items = urls.map { u in
            let v = try? u.resourceValues(forKeys: Set(keys))
            // An app (a bundle) is a file here, as in the Finder.
            let folder = (v?.isDirectory ?? false) && u.pathExtension != "app"
            return Item(url: u, name: u.lastPathComponent, folder: folder, size: Int64(v?.fileSize ?? 0),
                        date: v?.contentModificationDate)
        }.sorted { a, b in
            a.folder != b.folder ? a.folder : a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        onChange?()
    }

    func scroll(by rows: Int) {
        first = max(0, min(first + rows, max(items.count - 1, 0)))
        onChange?()
    }

    /// A click in the window's content, from its top left (desk points).
    func click(at p: CGPoint, height: CGFloat, double: Bool) {
        if p.x < Self.sidebarWidth {
            let i = Int((p.y - 34) / Self.placeHeight)
            if p.y >= 34, i >= 0, i < places.count { go(places[i].url) }
            return
        }
        guard p.y >= Self.headerHeight else { return }
        let i = first + Int((p.y - Self.headerHeight) / Self.rowHeight)
        guard i >= 0, i < items.count else {
            selected = nil
            onChange?()
            return
        }
        if double && items[i].folder {
            go(items[i].url)
            return
        }
        selected = i
        onChange?()
    }
}

// MARK: - The display

/// The desk, on the external display or on the phone: what BureauHub has, drawn in this view's points, on a canvas of
/// the desk's shape that fits the view (the whole display; on the phone, the screen less any bars).
final class BureauUIView: UIView {
    weak var controller: UIViewController?
    /// On the external display (its scene accessory), not the phone.
    var external = true
    private var hub: BureauHub { BureauHub.shared }
    private let canvas = UIView()
    private let windows = UIView()
    private let menuBar = UIView()
    private let appLabel = UILabel()
    private let clockLabel = UILabel()
    private let dockView = UIView()
    private var dockIcons: [UIImageView] = []
    private var dockDots: [UIView] = []
    private let dockSeparator = UIView()
    private let noteLabel = BureauPaddedLabel()
    private let arrow = CAShapeLayer()
    private var timer: Timer?
    private var iconCache: [String: UIImage] = [:]
    private let clock: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEE d MMM HH:mm")
        return f
    }()

    static let wallpaper = UIColor(red: 0.13, green: 0.16, blue: 0.20, alpha: 1)
    static let accent = UIColor(red: 0.47, green: 0.56, blue: 0.67, alpha: 1) // #7890AA

    /// This view's points per desk point.
    private var k: CGFloat { canvas.bounds.width / max(hub.size.width, 1) }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        isUserInteractionEnabled = false
        canvas.backgroundColor = Self.wallpaper
        canvas.clipsToBounds = true
        addSubview(canvas)
        canvas.addSubview(windows)
        menuBar.backgroundColor = UIColor(white: 0.08, alpha: 0.82)
        appLabel.textColor = .white
        clockLabel.textColor = UIColor(white: 1, alpha: 0.85)
        clockLabel.textAlignment = .right
        menuBar.addSubview(appLabel)
        menuBar.addSubview(clockLabel)
        canvas.addSubview(menuBar)
        dockView.backgroundColor = UIColor(white: 0.12, alpha: 0.88)
        dockView.layer.borderColor = UIColor(white: 1, alpha: 0.12).cgColor
        dockSeparator.backgroundColor = UIColor(white: 1, alpha: 0.18)
        dockView.addSubview(dockSeparator)
        canvas.addSubview(dockView)
        noteLabel.textColor = UIColor(white: 1, alpha: 0.9)
        noteLabel.backgroundColor = UIColor(white: 0, alpha: 0.6)
        noteLabel.textAlignment = .center
        noteLabel.clipsToBounds = true
        noteLabel.isHidden = true
        canvas.addSubview(noteLabel)
        let path = UIBezierPath()
        path.move(to: .zero)
        for p in [CGPoint(x: 0, y: 17), CGPoint(x: 4.2, y: 12.8), CGPoint(x: 7.2, y: 19.4), CGPoint(x: 10, y: 18.2),
                  CGPoint(x: 7.1, y: 11.8), CGPoint(x: 12.6, y: 11.8)] { path.addLine(to: p) }
        path.close()
        arrow.path = path.cgPath
        arrow.fillColor = UIColor.white.cgColor
        arrow.strokeColor = UIColor.black.cgColor
        arrow.lineWidth = 1.1
        arrow.lineJoin = .round
        arrow.anchorPoint = .zero
        arrow.bounds = CGRect(x: 0, y: 0, width: 13, height: 20)
        arrow.zPosition = 100
        canvas.layer.addSublayer(arrow)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        timer?.invalidate()
        timer = nil
        guard let screen = window?.windowScene?.screen else {
            hub.detach(self)
            return
        }
        hub.attach(self, screen: screen)
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.hub.tick()
                self?.refreshBars()
            }
        }
    }

    /// A desk rectangle (origin at the bottom left) on the canvas.
    private func rect(_ d: CGRect) -> CGRect {
        CGRect(x: d.minX * k, y: (hub.size.height - d.maxY) * k, width: d.width * k, height: d.height * k)
    }

    // MARK: building

    func rebuild() {
        windows.subviews.forEach { $0.removeFromSuperview() }
        for e in hub.entries { add(e, restack: false) }
        dockChanged()
        setNeedsLayout()
    }

    func add(_ e: BureauEntry, restack again: Bool = true) {
        e.view?.removeFromSuperview()
        let v: UIView
        switch e.kind {
        case .mac: v = BureauHostView()
        case .wow: v = BureauWindowView(title: e.name, content: UIView(), back: false)
        case .files: v = BureauWindowView(title: hub.files.title, content: BureauFilesView(), back: true)
        }
        e.view = v
        windows.addSubview(v)
        layout(e)
        update(e)
        if again { restack() }
    }

    func remove(_ e: BureauEntry) {
        if let remote = e.process?.remote, remote.parent != nil {
            remote.willMove(toParent: nil)
            remote.view.removeFromSuperview()
            remote.removeFromParent()
        }
        e.view?.removeFromSuperview()
        e.view = nil
        refreshBars()
        placeCursor()
    }

    func restack() {
        for e in hub.entries { if let v = e.view { windows.bringSubviewToFront(v) } }
        for e in hub.entries {
            e.view?.isHidden = e.minimized
            (e.view as? BureauWindowView)?.active = e === hub.focused
            if e.kind == .mac { updateTitleBars(e) }
        }
        refreshBars()
    }

    /// Full screen came or went, or its title bar or the Dock shows or hides.
    func chromeChanged() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        menuBar.isHidden = hub.chromeHidden
        dockView.isHidden = hub.chromeHidden && !hub.dockShown
        for e in hub.entries { layout(e) }
        CATransaction.commit()
        refreshBars()
        placeCursor()
    }

    /// The title bars over a Mac app's windows, where the process last put them.
    private func updateTitleBars(_ e: BureauEntry) {
        guard let host = e.view as? BureauHostView else { return }
        var frames: [CGRect] = []
        for (i, w) in (e.process?.windows ?? []).enumerated() where w.titled {
            if e.macFull?.index == i {
                if hub.revealed === e { frames.append(rect(hub.fullBar)) } // over the window, while the pointer is at the top
            } else {
                frames.append(rect(hub.macBar(for: w.frame)))
            }
        }
        host.setBars(frames, title: e.name, active: e === hub.focused, k: k)
    }

    /// What a process now has: its screen's context, or its view controller.
    func update(_ e: BureauEntry) {
        switch e.kind {
        case .mac:
            (e.view as? BureauHostView)?.show(e.process?.contextID ?? 0)
            // The process's own view, a clear point: it keeps the process in the foreground (sound).
            if let host = e.view, let remote = e.process?.remote, remote.parent == nil, let controller {
                controller.addChild(remote)
                remote.view.frame = CGRect(x: 0, y: 0, width: 2, height: 2)
                remote.view.isUserInteractionEnabled = false
                host.addSubview(remote.view)
                remote.didMove(toParent: controller)
            }
            updateTitleBars(e)
        case .wow:
            guard let w = e.view as? BureauWindowView, let remote = e.process?.remote, remote.parent == nil,
                  let controller else { break }
            controller.addChild(remote)
            w.content.addSubview(remote.view)
            remote.didMove(toParent: controller)
            layout(e)
            BureauHub.log("World of Warcraft's window shows its process's view controller")
        case .files:
            filesChanged()
        }
        refreshBars()
    }

    func filesChanged() {
        guard let e = hub.entries.first(where: { $0.kind == .files }), let w = e.view as? BureauWindowView else { return }
        w.title = hub.files.title
        w.backEnabled = !hub.files.atPlace
        (w.content as? BureauFilesView)?.setNeedsDisplay()
    }

    func dockChanged() {
        dockIcons.forEach { $0.removeFromSuperview() }
        dockDots.forEach { $0.removeFromSuperview() }
        dockIcons = hub.dock.map { item in
            let v = UIImageView(image: icon(for: item))
            v.contentMode = .scaleAspectFit
            dockView.addSubview(v)
            return v
        }
        dockDots = hub.dock.map { _ in
            let d = UIView()
            d.backgroundColor = UIColor(white: 1, alpha: 0.8)
            dockView.addSubview(d)
            return d
        }
        setNeedsLayout()
        refreshBars()
    }

    // MARK: placing

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let s0 = hub.size, fit = min(bounds.width / max(s0.width, 1), bounds.height / max(s0.height, 1))
        canvas.frame = CGRect(x: ((bounds.width - s0.width * fit) / 2).rounded(), y: ((bounds.height - s0.height * fit) / 2).rounded(),
                              width: (s0.width * fit).rounded(), height: (s0.height * fit).rounded())
        windows.frame = canvas.bounds
        for e in hub.entries { layout(e) }
        let s = hub.size
        menuBar.frame = rect(CGRect(x: 0, y: s.height - BureauHub.menuHeight, width: s.width, height: BureauHub.menuHeight))
        appLabel.font = .systemFont(ofSize: 13.5 * k, weight: .semibold)
        clockLabel.font = .systemFont(ofSize: 13.5 * k, weight: .medium)
        appLabel.frame = CGRect(x: 16 * k, y: 0, width: menuBar.bounds.width / 2, height: menuBar.bounds.height)
        clockLabel.frame = CGRect(x: menuBar.bounds.width / 2, y: 0, width: menuBar.bounds.width / 2 - 16 * k,
                                  height: menuBar.bounds.height)
        let dock = hub.dockLayout()
        dockView.frame = rect(dock.frame)
        dockView.layer.cornerRadius = 18 * k
        dockView.layer.borderWidth = max(1, 0.5 * k)
        for (i, r) in dock.items.enumerated() where i < dockIcons.count {
            var f = rect(r)
            f.origin.x -= dockView.frame.minX
            f.origin.y -= dockView.frame.minY
            dockIcons[i].frame = f
            dockDots[i].frame = CGRect(x: f.midX - 2.5 * k, y: f.maxY + 3 * k, width: 5 * k, height: 5 * k)
            dockDots[i].layer.cornerRadius = 2.5 * k
        }
        if let x = dock.separator {
            dockSeparator.isHidden = false
            dockSeparator.frame = CGRect(x: (x - dock.frame.minX) * k, y: 12 * k, width: max(1, 0.75 * k),
                                         height: dockView.bounds.height - 24 * k)
        } else {
            dockSeparator.isHidden = true
        }
        menuBar.isHidden = hub.chromeHidden
        dockView.isHidden = hub.chromeHidden && !hub.dockShown
        noteLabel.font = .systemFont(ofSize: 14 * k, weight: .medium)
        noteLabel.inset = 10 * k
        arrow.transform = CATransform3DMakeScale(k, k, 1)
        CATransaction.commit()
        refreshBars()
        placeCursor()
    }

    func layout(_ e: BureauEntry) {
        guard let v = e.view else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        v.isHidden = e.minimized
        switch e.kind {
        case .mac:
            v.frame = canvas.bounds
            (v as? BureauHostView)?.place(desk: hub.size, k: k)
            updateTitleBars(e)
        case .wow, .files:
            v.frame = rect(e.frame)
            (v as? BureauWindowView)?.place(k: k, full: e.isFull, showBar: hub.revealed === e)
            if e.kind == .wow, let rv = e.process?.remote?.view, let w = v as? BureauWindowView {
                // The game's screen at its points, drawn larger to fill the window's pixels.
                let c = w.content.bounds, g = e.gameSize
                rv.transform = .identity
                rv.bounds = CGRect(origin: .zero, size: g)
                rv.center = CGPoint(x: c.midX, y: c.midY)
                rv.transform = CGAffineTransform(scaleX: c.width / max(g.width, 1), y: c.height / max(g.height, 1))
            }
        }
        CATransaction.commit()
    }

    /// The desk as a JPEG, one pixel per point of the desk at scale 1 (BureauRemote): what is on the canvas, the apps'
    /// screens and the pointer included.
    /// The Mac apps' screens come as pictures from their processes (`overlays`, by entry): what Henge X hosts from
    /// another process is left out of a picture of its own views, so each goes in, for the picture only, where the
    /// app's screen is, under its title bars and the apps in front of it.
    func snapshot(scale: CGFloat, overlays: [ObjectIdentifier: UIImage] = [:]) -> Data? {
        let b = canvas.bounds
        guard b.width > 0, window != nil else { return nil }
        var added: [UIView] = []
        for e in hub.entries where e.kind == .mac {
            guard let image = overlays[ObjectIdentifier(e)], let host = e.view else { continue }
            let v = UIImageView(image: image)
            v.frame = host.bounds
            v.contentMode = .scaleToFill
            host.insertSubview(v, at: 0)
            added.append(v)
        }
        defer { added.forEach { $0.removeFromSuperview() } }
        let format = UIGraphicsImageRendererFormat()
        format.scale = hub.size.width / b.width * max(0.1, min(scale, 2))
        format.opaque = true
        let image = UIGraphicsImageRenderer(bounds: b, format: format).image { ctx in
            canvas.layer.render(in: ctx.cgContext)
        }
        return image.jpegData(compressionQuality: 0.8)
    }

    func placeCursor() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        arrow.position = CGPoint(x: hub.cursor.x * k, y: (hub.size.height - hub.cursor.y) * k)
        arrow.isHidden = !hub.running || hub.pointerInGame
        CATransaction.commit()
    }

    private func refreshBars() {
        appLabel.text = hub.focused?.name ?? "Henge X"
        clockLabel.text = clock.string(from: Date())
        for (i, item) in hub.dock.enumerated() where i < dockDots.count {
            dockDots[i].isHidden = !hub.isRunning(item.key)
        }
        let note = hub.note
        noteLabel.isHidden = note.isEmpty
        if !note.isEmpty {
            noteLabel.text = note
            let fit = noteLabel.sizeThatFits(CGSize(width: canvas.bounds.width * 0.8, height: .greatestFiniteMagnitude))
            let dock = rect(hub.dockLayout().frame)
            noteLabel.frame = CGRect(x: (canvas.bounds.width - fit.width) / 2, y: dock.minY - fit.height - 14 * k,
                                     width: fit.width, height: fit.height)
            noteLabel.layer.cornerRadius = fit.height / 2
        }
    }

    // MARK: icons

    private func icon(for item: BureauDockItem) -> UIImage? {
        if let cached = iconCache[item.key] { return cached }
        var image: UIImage?
        switch item.key {
        case "files": image = Self.symbolIcon("folder.fill", background: Self.accent)
        case "downloads": image = Self.symbolIcon("arrow.down", background: UIColor(white: 0.32, alpha: 1))
        case "wow":
            let icns = Bundle.main.builtInPlugInsURL?.appendingPathComponent("HengeWoWProcess.appex/wow.icns")
            image = icns.flatMap { Self.icns($0) } ?? Self.symbolIcon("gamecontroller.fill", background: UIColor(white: 0.25, alpha: 1))
        default:
            image = item.app.flatMap { Self.appIcon($0.url) } ?? Self.symbolIcon("app.fill", background: UIColor(white: 0.35, alpha: 1))
        }
        iconCache[item.key] = image
        return image
    }

    /// A Mac app's icon: its .icns (CFBundleIconFile), read by ImageIO.
    private static func appIcon(_ app: URL) -> UIImage? {
        let contents = app.appendingPathComponent("Contents")
        guard let info = NSDictionary(contentsOf: contents.appendingPathComponent("Info.plist")),
              var name = info["CFBundleIconFile"] as? String else { return nil }
        if !name.hasSuffix(".icns") { name += ".icns" }
        return icns(contents.appendingPathComponent("Resources").appendingPathComponent(name))
    }

    /// The image of an .icns nearest 256 pixels wide.
    private static func icns(_ url: URL) -> UIImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        var best: (index: Int, width: Int)?
        for i in 0..<CGImageSourceGetCount(src) {
            guard let props = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any],
                  let w = props[kCGImagePropertyPixelWidth] as? Int else { continue }
            if best == nil || abs(w - 256) < abs(best!.width - 256) { best = (i, w) }
        }
        guard let best, let cg = CGImageSourceCreateImageAtIndex(src, best.index, nil) else { return nil }
        return UIImage(cgImage: cg)
    }

    private static func symbolIcon(_ symbol: String, background: UIColor) -> UIImage {
        let size = CGSize(width: 128, height: 128)
        return UIGraphicsImageRenderer(size: size).image { _ in
            let r = CGRect(origin: .zero, size: size).insetBy(dx: 6, dy: 6)
            background.setFill()
            UIBezierPath(roundedRect: r, cornerRadius: 28).fill()
            let config = UIImage.SymbolConfiguration(pointSize: 56, weight: .medium)
            if let s = UIImage(systemName: symbol, withConfiguration: config)?.withTintColor(.white, renderingMode: .alwaysOriginal) {
                s.draw(at: CGPoint(x: (size.width - s.size.width) / 2, y: (size.height - s.size.height) / 2))
            }
        }
    }
}

/// A Mac app's screen (its process's Core Animation context): the whole desk, scaled to the display.
final class BureauHostView: UIView {
    private let box = CALayer()
    private var host: CALayer?
    private var shown: UInt32 = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        box.anchorPoint = .zero
        layer.addSublayer(box)
    }

    required init?(coder: NSCoder) { fatalError() }

    func place(desk: CGSize, k: CGFloat) {
        box.transform = CATransform3DIdentity
        box.bounds = CGRect(origin: .zero, size: desk)
        box.position = .zero
        box.transform = CATransform3DMakeScale(k, k, 1)
        host?.frame = box.bounds
    }

    private var bars: [BureauTitleBar] = []

    /// Title bars at these frames (this view's points), one per window, made or dropped as windows come and go.
    func setBars(_ frames: [CGRect], title: String, active: Bool, k: CGFloat) {
        while bars.count < frames.count {
            let b = BureauTitleBar()
            addSubview(b)
            bars.append(b)
        }
        while bars.count > frames.count { bars.removeLast().removeFromSuperview() }
        for (b, f) in zip(bars, frames) {
            b.frame = f
            b.set(title: title, active: active, k: k)
        }
    }

    func show(_ id: UInt32) {
        guard id != shown else { return }
        host?.removeFromSuperlayer()
        host = nil
        shown = id
        guard id != 0, let h = MacProcessDisplay.host(id) else { return }
        h.frame = box.bounds
        box.addSublayer(h)
        host = h
    }
}

/// The title bar the desk draws over a Mac app's window: its close button (sent to the app) and the app's name.
final class BureauTitleBar: UIView {
    private let titleLabel = UILabel()
    private let lights = [UIView(), UIView(), UIView()]

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = UIColor(white: 0.17, alpha: 1)
        layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        titleLabel.textColor = .white
        titleLabel.textAlignment = .center
        addSubview(titleLabel)
        lights.forEach { addSubview($0) }
    }

    required init?(coder: NSCoder) { fatalError() }

    func set(title: String, active: Bool, k: CGFloat) {
        titleLabel.text = title
        titleLabel.alpha = active ? 0.95 : 0.55
        titleLabel.font = .systemFont(ofSize: 12.5 * k, weight: .semibold)
        let h = bounds.height
        layer.cornerRadius = 8 * k
        titleLabel.frame = CGRect(x: 80 * k, y: 0, width: max(bounds.width - 160 * k, 0), height: h)
        let colors: [UIColor] = active ? [UIColor(red: 1, green: 0.37, blue: 0.34, alpha: 1),
                                          UIColor(red: 1, green: 0.74, blue: 0.18, alpha: 1),
                                          UIColor(red: 0.16, green: 0.79, blue: 0.25, alpha: 1)]
                                       : [UIColor(white: 0.4, alpha: 1), UIColor(white: 0.4, alpha: 1), UIColor(white: 0.4, alpha: 1)]
        for (i, l) in lights.enumerated() {
            l.frame = CGRect(x: (8 + CGFloat(i) * 19) * k, y: (h - 11 * k) / 2, width: 11 * k, height: 11 * k)
            l.layer.cornerRadius = 5.5 * k
            l.backgroundColor = colors[i]
        }
    }
}

/// A window Henge X draws: a title bar (close button, title) over its content.
final class BureauWindowView: UIView {
    let content: UIView
    private let bar = UIView()
    private let titleLabel = UILabel()
    private let backLabel = UILabel()
    private let lights = [UIView(), UIView(), UIView()]
    private let hasBack: Bool
    private var k: CGFloat = 1
    var title: String {
        get { titleLabel.text ?? "" }
        set { titleLabel.text = newValue }
    }
    var backEnabled = false {
        didSet { backLabel.alpha = backEnabled ? 0.9 : 0.3 }
    }
    var active = true {
        didSet { applyActive() }
    }

    private func applyActive() {
        do {
            titleLabel.alpha = active ? 0.95 : 0.55
            let colors: [UIColor] = active ? [UIColor(red: 1, green: 0.37, blue: 0.34, alpha: 1),
                                              UIColor(red: 1, green: 0.74, blue: 0.18, alpha: 1),
                                              UIColor(red: 0.16, green: 0.79, blue: 0.25, alpha: 1)]
                                           : [UIColor(white: 0.4, alpha: 1), UIColor(white: 0.4, alpha: 1), UIColor(white: 0.4, alpha: 1)]
            for (l, c) in zip(lights, colors) { l.backgroundColor = c }
        }
    }

    init(title: String, content: UIView, back: Bool) {
        self.content = content
        hasBack = back
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        backgroundColor = UIColor(white: 0.11, alpha: 1)
        clipsToBounds = true
        layer.borderColor = UIColor(white: 1, alpha: 0.16).cgColor
        bar.backgroundColor = UIColor(white: 0.17, alpha: 1)
        titleLabel.textColor = .white
        titleLabel.textAlignment = .center
        titleLabel.text = title
        backLabel.text = "‹"
        backLabel.textColor = .white
        backLabel.isHidden = !back
        addSubview(content)
        addSubview(bar)
        bar.addSubview(titleLabel)
        bar.addSubview(backLabel)
        lights.forEach { bar.addSubview($0) }
        content.clipsToBounds = true
        content.backgroundColor = .black
        applyActive()
        backLabel.alpha = 0.3
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Full screen: the content fills the window, and the title bar shows over it only while `showBar`.
    func place(k: CGFloat, full: Bool = false, showBar: Bool = true) {
        self.k = k
        let t = BureauHub.titleHeight * k
        layer.cornerRadius = full ? 0 : 10 * k
        layer.borderWidth = full ? 0 : max(1, 0.5 * k)
        bar.frame = CGRect(x: 0, y: 0, width: bounds.width, height: t)
        bar.isHidden = full && !showBar
        content.frame = full ? bounds : CGRect(x: 0, y: t, width: bounds.width, height: bounds.height - t)
        for (i, l) in lights.enumerated() {
            l.frame = CGRect(x: (9 + CGFloat(i) * 20) * k, y: (t - 12 * k) / 2, width: 12 * k, height: 12 * k)
            l.layer.cornerRadius = 6 * k
        }
        titleLabel.font = .systemFont(ofSize: 13.5 * k, weight: .semibold)
        titleLabel.frame = CGRect(x: 100 * k, y: 0, width: bounds.width - 200 * k, height: t)
        backLabel.font = .systemFont(ofSize: 22 * k, weight: .medium)
        backLabel.frame = CGRect(x: 70 * k, y: -2 * k, width: 20 * k, height: t)
        content.setNeedsDisplay()
    }
}

/// Files' content: places on the left, the folder's items on the right, drawn from BureauFiles.
final class BureauFilesView: UIView {
    private var files: BureauFiles { BureauHub.shared.files }
    private let sizes = ByteCountFormatter()
    private let dates: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        contentMode = .redraw
        isOpaque = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        let k = bounds.width / max(BureauHub.shared.entries.first { $0.kind == .files }?.frame.width ?? bounds.width, 1)
        UIColor(white: 0.10, alpha: 1).setFill()
        UIRectFill(bounds)
        let side = BureauFiles.sidebarWidth * k
        UIColor(white: 0.14, alpha: 1).setFill()
        UIRectFill(CGRect(x: 0, y: 0, width: side, height: bounds.height))
        let small: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 12 * k, weight: .semibold),
                                                    .foregroundColor: UIColor(white: 1, alpha: 0.45)]
        let body: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 14 * k),
                                                   .foregroundColor: UIColor(white: 1, alpha: 0.92)]
        let dim: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 13 * k),
                                                  .foregroundColor: UIColor(white: 1, alpha: 0.5)]
        ("Places" as NSString).draw(at: CGPoint(x: 14 * k, y: 12 * k), withAttributes: small)
        for (i, place) in files.places.enumerated() {
            let y = (34 + CGFloat(i) * BureauFiles.placeHeight) * k
            let row = CGRect(x: 6 * k, y: y, width: side - 12 * k, height: (BureauFiles.placeHeight - 4) * k)
            if place.url.standardizedFileURL == files.folder?.standardizedFileURL {
                BureauUIView.accent.withAlphaComponent(0.35).setFill()
                UIBezierPath(roundedRect: row, cornerRadius: 6 * k).fill()
            }
            symbol(place.symbol, in: CGRect(x: 14 * k, y: y + 5 * k, width: 16 * k, height: 16 * k))
            (place.name as NSString).draw(at: CGPoint(x: 38 * k, y: y + 4 * k), withAttributes: body)
        }
        let list = CGRect(x: side, y: 0, width: bounds.width - side, height: bounds.height)
        let dateX = list.maxX - 200 * k, sizeX = dateX - 110 * k
        ("Name" as NSString).draw(at: CGPoint(x: list.minX + 16 * k, y: 6 * k), withAttributes: small)
        ("Size" as NSString).draw(at: CGPoint(x: sizeX, y: 6 * k), withAttributes: small)
        ("Date modified" as NSString).draw(at: CGPoint(x: dateX, y: 6 * k), withAttributes: small)
        UIColor(white: 1, alpha: 0.1).setFill()
        UIRectFill(CGRect(x: list.minX, y: BureauFiles.headerHeight * k - 1, width: list.width, height: 1))
        if files.items.isEmpty {
            let empty = files.folder.map { "\($0.lastPathComponent) is empty" } ?? "No folder"
            (empty as NSString).draw(at: CGPoint(x: list.minX + 16 * k, y: (BureauFiles.headerHeight + 14) * k), withAttributes: dim)
            return
        }
        let rows = Int((bounds.height / k - BureauFiles.headerHeight) / BureauFiles.rowHeight) + 1
        for n in 0..<rows {
            let i = files.first + n
            guard i < files.items.count else { break }
            let item = files.items[i]
            let y = (BureauFiles.headerHeight + CGFloat(n) * BureauFiles.rowHeight) * k
            let row = CGRect(x: list.minX + 6 * k, y: y + 1 * k, width: list.width - 12 * k, height: (BureauFiles.rowHeight - 2) * k)
            if i == files.selected {
                BureauUIView.accent.setFill()
                UIBezierPath(roundedRect: row, cornerRadius: 5 * k).fill()
            } else if n % 2 == 1 {
                UIColor(white: 1, alpha: 0.03).setFill()
                UIRectFill(row)
            }
            symbol(item.folder ? "folder.fill" : Self.symbol(for: item.url),
                   in: CGRect(x: list.minX + 16 * k, y: y + 5 * k, width: 16 * k, height: 16 * k))
            let nameWidth = sizeX - list.minX - 60 * k
            (item.name as NSString).draw(with: CGRect(x: list.minX + 42 * k, y: y + 4 * k, width: nameWidth, height: 20 * k),
                                         options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: body, context: nil)
            if !item.folder { (sizes.string(fromByteCount: item.size) as NSString).draw(at: CGPoint(x: sizeX, y: y + 5 * k), withAttributes: dim) }
            if let d = item.date { (dates.string(from: d) as NSString).draw(at: CGPoint(x: dateX, y: y + 5 * k), withAttributes: dim) }
        }
    }

    private func symbol(_ name: String, in r: CGRect) {
        let config = UIImage.SymbolConfiguration(pointSize: r.height * 0.85, weight: .regular)
        guard let s = UIImage(systemName: name, withConfiguration: config)?
            .withTintColor(UIColor(red: 0.62, green: 0.71, blue: 0.82, alpha: 1), renderingMode: .alwaysOriginal) else { return }
        s.draw(in: CGRect(x: r.midX - s.size.width / 2, y: r.midY - s.size.height / 2, width: s.size.width, height: s.size.height))
    }

    private static func symbol(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "pdf": return "doc.richtext"
        case "png", "jpg", "jpeg", "heic", "gif", "webp": return "photo"
        case "mp4", "mov", "m4v", "webm": return "film"
        case "mp3", "m4a", "wav", "aac": return "music.note"
        case "zip", "dmg", "gz", "tar", "7z": return "archivebox"
        case "app": return "app"
        case "txt", "md", "rtf": return "doc.plaintext"
        default: return "doc"
        }
    }
}

final class BureauPaddedLabel: UILabel {
    var inset: CGFloat = 10
    override func drawText(in rect: CGRect) { super.drawText(in: rect.insetBy(dx: inset * 1.4, dy: inset / 2)) }
    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let s = super.sizeThatFits(CGSize(width: size.width - inset * 2.8, height: size.height))
        return CGSize(width: s.width + inset * 2.8, height: s.height + inset)
    }
}

final class BureauController: UIViewController {
    var external = true
    override func loadView() {
        let v = BureauUIView()
        v.controller = self
        v.external = external
        view = v
    }
}

private struct BureauDisplayView: UIViewControllerRepresentable {
    var external = true
    func makeUIViewController(context: Context) -> BureauController {
        let c = BureauController()
        c.external = external
        return c
    }
    func updateUIViewController(_ c: BureauController, context: Context) {}
}

/// Gives the desk the external display (iOS 27: a scene accessory, where nothing is touched).
private struct BureauExternalModifier: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
#if HENGE_SCENE_ACCESSORY
        if #available(iOS 27.0, *) {
            content.sceneAccessory {
                ExternalNonInteractiveAccessory {
                    BureauDisplayView()
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                        .preferredColorScheme(.dark)
                }
            }
        } else {
            content
        }
#else
        content
#endif
    }
}

// MARK: - The phone

/// The phone while the desk is up: with an external display, the desk's trackpad and keyboard; without one, the desk
/// itself, with the trackpad and keyboard over it.
struct BureauScreen: View {
    @State private var desk: CGSize?
    /// No external display: the desk is drawn here.
    @State private var onPhone = false
    @State private var trackpad = UserDefaults.standard.object(forKey: MacScreenUIView.trackpadKey) as? Bool ?? true
    @State private var settings = false
    /// Bumped when a display comes or goes: the desk starts again where it now belongs.
    @State private var generation = 0

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if onPhone { BureauDisplayView(external: false).ignoresSafeArea() }
            if let desk {
                MacScreenView(screen: desk).ignoresSafeArea()
                HStack(spacing: 10) {
                    Button {
                        trackpad.toggle()
                        MacScreenHub.shared.view?.trackpad = trackpad
                    } label: { circle(trackpad ? "cursorarrow" : "hand.point.up.left") }
                    Button { MacScreenHub.shared.view?.toggleKeyboard() } label: { circle("keyboard") }
                    Button { settings = true } label: { circle("gearshape") }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(14)
            }
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .modifier(BureauExternalModifier())
        .sheet(isPresented: $settings) { SettingsView() }
        .task(id: generation) { await start() }
        .onReceive(NotificationCenter.default.publisher(for: BureauHub.displayChanged)) { _ in
            stop()
            desk = nil
            onPhone = false
            generation += 1
        }
        .onDisappear { stop() }
    }

    private func circle(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.system(size: 15, weight: .medium)).foregroundStyle(.white.opacity(0.9))
            .frame(width: 38, height: 38).background(.black.opacity(0.45), in: Circle())
    }

    private func start() async {
        let hub = BureauHub.shared
        // Again after a display came or went: the phone's desk leaves first (SwiftUI removes it on its next pass).
        if generation > 0 { try? await Task.sleep(nanoseconds: 400_000_000) }
        // An external display's accessory comes a moment after this screen; without one, the desk goes on the phone.
        for _ in 0..<15 where hub.display == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
        if hub.display == nil {
            onPhone = true
            for _ in 0..<20 where hub.display == nil { try? await Task.sleep(nanoseconds: 50_000_000) }
        }
        guard hub.display != nil else {
            BureauHub.log("the desk found no place to show")
            return
        }
        hub.begin()
        MacScreenHub.shared.bureau = hub
        desk = hub.size
    }

    private func stop() {
        MacScreenHub.shared.bureau = nil
        BureauHub.shared.end()
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { i >= 0 && i < count ? self[i] : nil }
}
