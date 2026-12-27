// SPDX-License-Identifier: GPL-2.0-or-later
import UIKit

/// The desk's menu bar, as a Mac's: the mark, the front app's menus (its name first, in bold), then at the right the
/// battery, Wi-Fi, the controls and the clock. A menu opens at a press, follows the pointer from one title to the next,
/// and does what is let go of. Every line does something: one that can't now is grey. Geometry in the desk's points,
/// origin at the bottom left, as the hub's.
@MainActor
final class BureauMenus {
    struct Item {
        var title = ""
        var keys: String?
        var enabled = true
        var checked = false
        var separator = false
        var run: (() -> Void)?
        static let line = Item(separator: true)
    }

    struct Menu {
        enum Look { case mark, bold, text, battery, wifi, controls, clock }
        let look: Look
        let title: String
        let items: [Item]
    }

    private unowned let hub: BureauHub
    /// The menu open (its place in `list`), and the line under the pointer.
    private(set) var opened: Int?
    private(set) var highlighted: Int?
    /// The bar as it was when the menu opened: it stays while it is open.
    private var kept: [Menu] = []
    /// A press on the bar or a menu, until it is let go.
    var down = false

    init(_ hub: BureauHub) { self.hub = hub }

    var list: [Menu] { opened == nil ? make() : kept }

    // MARK: places

    static let font = UIFont.systemFont(ofSize: 13, weight: .medium)
    static let bold = UIFont.systemFont(ofSize: 13, weight: .bold)
    static let itemFont = UIFont.systemFont(ofSize: 13)
    static let side: CGFloat = 10
    static let rowHeight: CGFloat = 24, lineHeight: CGFloat = 11, pad: CGFloat = 5

    private static func width(_ s: String, _ f: UIFont) -> CGFloat { ceil((s as NSString).size(withAttributes: [.font: f]).width) }

    /// Each menu's title on the bar; one there is no room for is empty.
    func titles(_ list: [Menu]) -> [CGRect] {
        let bar = CGRect(x: 0, y: hub.size.height - BureauHub.menuHeight, width: hub.size.width, height: BureauHub.menuHeight)
        var out = [CGRect](repeating: .zero, count: list.count)
        let edge = max(8, hub.cornerMargin - Self.side + 2)
        var right = bar.maxX - edge
        for (i, m) in list.enumerated().reversed() {
            let w: CGFloat
            switch m.look {
            case .clock: w = Self.width(m.title, Self.font) + 2 * Self.side
            case .battery: w = 27 + 2 * 8
            case .wifi: w = 18 + 2 * 8
            case .controls: w = 17 + 2 * 8
            default: continue
            }
            right -= w
            out[i] = CGRect(x: right, y: bar.minY, width: w, height: bar.height)
        }
        var x = bar.minX + edge
        for (i, m) in list.enumerated() {
            let w: CGFloat
            switch m.look {
            case .mark: w = 15 + 2 * Self.side
            case .bold: w = Self.width(m.title, Self.bold) + 2 * Self.side
            case .text: w = Self.width(m.title, Self.font) + 2 * Self.side
            default: continue
            }
            guard x + w < right - 8 else { break }
            out[i] = CGRect(x: x, y: bar.minY, width: w, height: bar.height)
            x += w
        }
        return out
    }

    /// The open menu's panel, and its lines from the panel's top left.
    func panel() -> (frame: CGRect, rows: [CGRect])? {
        guard let i = opened, kept.indices.contains(i), !kept[i].items.isEmpty else { return nil }
        let items = kept[i].items, title = titles(kept)[i]
        let check: CGFloat = items.contains { $0.checked } ? 16 : 0
        var w: CGFloat = 160
        for it in items where !it.separator {
            let keys = it.keys.map { Self.width($0, Self.itemFont) + 28 } ?? 0
            w = max(w, Self.width(it.title, Self.itemFont) + keys + check + 2 * (Self.pad + 10))
        }
        w = min(w, 460)
        var rows: [CGRect] = [], y = Self.pad
        for it in items {
            let h = it.separator ? Self.lineHeight : Self.rowHeight
            rows.append(CGRect(x: Self.pad, y: y, width: w - 2 * Self.pad, height: h))
            y += h
        }
        let h = y + Self.pad
        let x = min(max(title.minX, 6), hub.size.width - w - 6)
        return (CGRect(x: x.rounded(), y: title.minY - h - 1, width: w, height: h), rows)
    }

    func title(at p: CGPoint) -> Int? { titles(list).firstIndex { !$0.isEmpty && $0.contains(p) } }

    private func row(at p: CGPoint) -> Int? {
        guard let (frame, rows) = panel(), frame.contains(p) else { return nil }
        let q = CGPoint(x: p.x - frame.minX, y: frame.maxY - p.y)
        guard let i = rows.firstIndex(where: { $0.contains(q) }), let o = opened, kept[o].items[i].enabled, !kept[o].items[i].separator else { return nil }
        return i
    }

    // MARK: input

    /// A press: true when the bar or the open menu took it.
    func press(at p: CGPoint, barShown: Bool) -> Bool {
        if opened != nil {
            down = true
            if let f = panel()?.frame, f.contains(p) { highlighted = row(at: p); changed(); return true }
            if let i = title(at: p), i != opened { show(i) } else { close() }
            return true
        }
        guard barShown, p.y >= hub.size.height - BureauHub.menuHeight else { return false }
        down = true
        if let i = title(at: p) {
            if list[i].look == .clock { BureauHub.log("menu bar: the clock"); hub.openDock { $0.key == "calendar" } } else { show(i) }
        }
        return true
    }

    /// Let go: true when the press was the menus'.
    func release(at p: CGPoint) -> Bool {
        guard down else { return false }
        down = false
        guard let o = opened else { return true }
        if let i = row(at: p) {
            let item = kept[o].items[i]
            BureauHub.log("menu bar: \(kept[o].title) › \(item.title)")
            close()
            item.run?()
        } else if title(at: p) == nil, panel()?.frame.contains(p) != true {
            close()
        }
        return true
    }

    /// The pointer moved, a menu being open: another title opens its menu, a line lights up.
    func hover(at p: CGPoint) {
        guard opened != nil else { return }
        if let i = title(at: p), i != opened, kept[i].look != .clock { show(i); return }
        let r = row(at: p)
        if r != highlighted { highlighted = r; changed() }
    }

    /// Escape, the arrows and Return while a menu is open.
    func key(code: UInt16) -> Bool {
        guard let o = opened else { return false }
        let items = kept[o].items, able = items.indices.filter { items[$0].enabled && !items[$0].separator }
        switch code {
        case 53: close()
        case 125: highlighted = able.first { $0 > (highlighted ?? -1) } ?? able.first; changed()
        case 126: highlighted = able.last { $0 < (highlighted ?? items.count) } ?? able.last; changed()
        case 123, 124:
            let n = kept.count, step = code == 124 ? 1 : n - 1, places = titles(kept)
            var i = (o + step) % n
            while places[i].isEmpty || kept[i].look == .clock { i = (i + step) % n }
            show(i)
        case 36, 76:
            let run = highlighted.flatMap { items[$0].run }
            close()
            run?()
        default: break
        }
        return true
    }

    private func show(_ i: Int) {
        if opened == nil { kept = make() }
        opened = i
        highlighted = nil
        changed()
    }

    func close() {
        guard opened != nil else { return }
        opened = nil
        highlighted = nil
        changed()
    }

    private func changed() { hub.view?.menusChanged() }

    // MARK: what is in them

    private func t(_ key: String) -> String { DeskText.t(key) }
    private func t(_ key: String, _ name: String) -> String { DeskText.t(key).replacingOccurrences(of: "%@", with: name) }

    private func make() -> [Menu] {
        let e = hub.focused
        var out: [Menu] = []
        func add(_ title: String, _ items: [Item], look: Menu.Look = .text) { out.append(Menu(look: look, title: title, items: items)) }
        let name = e?.displayName ?? DeskText.finder

        add("Zereth", [
            Item(title: t("menu.about", "Zereth")) { [hub] in hub.showSettings(page: .about) },
            .line,
            Item(title: t("System Settings") + "…") { [hub] in hub.showSettings() },
            Item(title: t("Store") + "…") { [hub] in hub.showStore() },
            .line,
            Item(title: t("menu.quitAll"), enabled: !hub.entries.isEmpty) { [hub] in hub.entries.forEach { hub.close($0) } },
        ], look: .mark)

        // The app's own.
        let others = hub.entries.contains { $0.key != e?.key && !$0.minimized }
        var app: [Item] = []
        app.append(Item(title: t("menu.hide", name), keys: "⌘H", enabled: e != nil) { [hub] in if let e { hub.hide(e.key) } })
        app.append(Item(title: t("menu.hideOthers"), keys: "⌥⌘H", enabled: others) { [hub] in hub.hideOthers(than: e?.key) })
        app.append(Item(title: t("menu.showAll"), enabled: hub.entries.contains { $0.minimized }) { [hub] in hub.showAll() })
        if let e, e.kind != .files {
            app.append(.line)
            app.append(Item(title: t("menu.quit", name), keys: "⌘Q") { [hub] in hub.quitKey(e.key) })
        }
        add(name, app, look: .bold)

        let b = e?.browser
        func send(_ code: UInt16, _ flags: UInt) -> () -> Void {
            { [hub] in
                hub.key(true, code, "", flags)
                hub.key(false, code, "", flags)
            }
        }
        let cmd = BureauBrowser.command, shift = BureauBrowser.shift

        // File.
        var file: [Item] = []
        if let b, b.app == nil {
            file += [Item(title: t("menu.newWindow"), keys: "⌘N", run: send(45, cmd)),
                     Item(title: t("menu.newPrivate"), keys: "⇧⌘N", run: send(45, cmd | shift)),
                     Item(title: t("menu.newTab"), keys: "⌘T", run: send(17, cmd)),
                     Item(title: t("menu.openLocation"), keys: "⌘L", run: send(37, cmd)), .line,
                     Item(title: t("menu.closeTab"), keys: "⌘W", run: send(13, cmd))]
        }
        if e == nil || e?.kind == .files {
            file.append(Item(title: t("menu.newFinder"), keys: "⌘N") { [hub] in hub.openDock { $0.key == "files" } })
        }
        file.append(Item(title: t("menu.closeWindow"), keys: b != nil && b?.app == nil ? "⇧⌘W" : "⌘W", enabled: e != nil && e?.kind != .mac) { [hub] in
            if let e { hub.close(e) }
        })
        add(t("menu.File"), file)

        // Edit: the usual keys, to whoever takes them.
        let edits = e.map { [.browser, .mac, .wow].contains($0.kind) } ?? false
        add(t("menu.Edit"), [
            Item(title: t("menu.undo"), keys: "⌘Z", enabled: edits, run: send(6, cmd)),
            Item(title: t("menu.redo"), keys: "⇧⌘Z", enabled: edits, run: send(6, cmd | shift)), .line,
            Item(title: t("menu.cut"), keys: "⌘X", enabled: edits, run: send(7, cmd)),
            Item(title: t("menu.copy"), keys: "⌘C", enabled: edits, run: send(8, cmd)),
            Item(title: t("menu.paste"), keys: "⌘V", enabled: edits, run: send(9, cmd)),
            Item(title: t("menu.selectAll"), keys: "⌘A", enabled: edits, run: send(0, cmd)),
        ] + (b == nil ? [] : [.line, Item(title: t("menu.find"), keys: "⌘F", run: send(3, cmd))]))

        // View.
        var view: [Item] = []
        if e == nil || e?.kind == .files {
            let mode = hub.files.viewMode
            view += [Item(title: t("menu.asIcons"), keys: "⌘1", checked: mode == .icons) { [hub] in hub.files.setViewMode(.icons) },
                     Item(title: t("menu.asList"), keys: "⌘2", checked: mode == .list) { [hub] in hub.files.setViewMode(.list) }, .line]
        }
        if let b {
            if b.app == nil { view.append(Item(title: t("menu.sidebar"), keys: "⇧⌘L", checked: b.sidebarShown, run: send(37, cmd | shift))) }
            view += [Item(title: t("menu.reload"), keys: "⌘R", run: send(15, cmd)), .line,
                     Item(title: t("menu.actualSize"), keys: "⌘0", run: send(29, cmd)),
                     Item(title: t("menu.zoomIn"), keys: "⌘+", run: send(24, cmd)),
                     Item(title: t("menu.zoomOut"), keys: "⌘-", run: send(27, cmd)), .line]
        }
        view.append(Item(title: t(hub.chromeHidden ? "Exit Full Screen" : "menu.fullScreen"), keys: "⌃⌘F", enabled: e != nil, run: send(3, cmd | BureauBrowser.control)))
        add(t("menu.View"), view)

        if e == nil || e?.kind == .files {
            let f = hub.files
            var go = [Item(title: t("menu.back"), keys: "⌘[", enabled: f.canGoBack) { f.back() },
                      Item(title: t("menu.forward"), keys: "⌘]", enabled: f.canGoForward) { f.forward() },
                      Item(title: t("menu.enclosing"), keys: "⌘↑", enabled: !f.atPlace) { f.up() }, Item.line]
            for p in f.places {
                go.append(Item(title: t(p.name)) { [hub] in
                    hub.openDock { $0.key == "files" }
                    f.go(p.url)
                })
            }
            add(t("menu.Go"), go)
        }
        if let b, b.app == nil {
            let web = b.current?.webView
            var past = [Item(title: t("menu.back"), keys: "⌘[", enabled: web?.canGoBack == true, run: send(33, cmd)),
                        Item(title: t("menu.forward"), keys: "⌘]", enabled: web?.canGoForward == true, run: send(30, cmd))]
            let recent = b.sidebarItems.recent.prefix(10)
            if !recent.isEmpty { past.append(.line) }
            for v in recent { past.append(Item(title: Self.short(v.title.isEmpty ? v.url.absoluteString : v.title)) { b.go(v.url) }) }
            add(t("browser.history"), past)
            var marks = [Item(title: t("menu.addBookmark"), keys: "⌘D", enabled: b.current?.url != nil, run: send(2, cmd))]
            let favorites = b.sidebarItems.favorites
            if !favorites.isEmpty { marks.append(.line) }
            for v in favorites.prefix(16) { marks.append(Item(title: Self.short(v.title)) { b.go(v.url) }) }
            add(t("menu.Bookmarks"), marks)
        }

        // Window.
        let own = e != nil && e?.kind != .mac
        var window = [Item(title: t("menu.minimize"), keys: "⌘M", enabled: e != nil) { [hub] in if let e { hub.minimize(e) } },
                      Item(title: t("menu.zoom"), enabled: own && e?.isFull == false) { [hub] in if let e { hub.toggleZoom(e, index: nil) } },
                      Item(title: t("menu.center"), enabled: own && e?.isFull == false) { [hub] in if let e { hub.center(e) } }]
        if !hub.entries.isEmpty { window.append(.line) }
        for w in hub.entries { window.append(Item(title: Self.short(w.windowTitle), checked: w === e) { [hub] in hub.focus(w) }) }
        add(t("menu.Window"), window)
        add(t("menu.Help"), [Item(title: "Zereth – GitHub") { [hub] in hub.openInBrowser("https://github.com/connor-nw/Henge-X") }])

        // The right side.
        let level = UIDevice.current.batteryLevel, plugged = [.charging, .full].contains(UIDevice.current.batteryState)
        add(t("Battery"), [
            Item(title: level < 0 ? t("Battery") : "\(t("Battery")) : \(Int((level * 100).rounded())) %" + (plugged ? "  ⚡︎" : ""), enabled: false), .line,
            Item(title: t("menu.settingsOf", t("Battery"))) { [hub] in hub.showSettings(page: .battery) },
        ], look: .battery)
        add("Wi-Fi", [
            Item(title: "Wi-Fi : " + t(DeskTheme.network.wifi ? "Connected" : "Not Connected"), enabled: false), .line,
            Item(title: t("menu.settingsOf", "Wi-Fi")) { [hub] in hub.showSettings(page: .wifi) },
        ], look: .wifi)
        let mode = DeskTheme.appearance, pointer = UserDefaults.standard.bool(forKey: MacScreenUIView.trackpadKey)
        add(t("menu.controls"), [
            Item(title: t("Light"), checked: mode == .light) { DeskTheme.setAppearance(.light) },
            Item(title: t("Dark"), checked: mode == .dark) { DeskTheme.setAppearance(.dark) },
            Item(title: t("Auto"), checked: mode == .auto) { DeskTheme.setAppearance(.auto) }, .line,
            Item(title: t("Mouse"), checked: pointer) { BureauScreen.setPointer(true) },
            Item(title: t("Touch"), checked: !pointer) { BureauScreen.setPointer(false) },
        ], look: .controls)
        add(hub.clockText(Date()), [], look: .clock)
        return out
    }

    private static func short(_ s: String) -> String { s.count > 48 ? String(s.prefix(46)) + "…" : s }
}

/// The open menu's lines, over its glass.
final class BureauMenuPanel: UIView {
    var k: CGFloat = 1

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        let m = BureauHub.shared.menus
        guard let which = m.opened, let p = m.panel() else { return }
        let items = m.list[which].items, ink = DeskPalette.ink
        let check: CGFloat = items.contains { $0.checked } ? 16 : 0
        let font = UIFont.systemFont(ofSize: 13 * k)
        let cut = NSMutableParagraphStyle()
        cut.lineBreakMode = .byTruncatingTail
        for (i, it) in items.enumerated() {
            let r = CGRect(x: p.rows[i].minX * k, y: p.rows[i].minY * k, width: p.rows[i].width * k, height: p.rows[i].height * k)
            if it.separator {
                ink.withAlphaComponent(0.14).setFill()
                UIBezierPath(rect: CGRect(x: r.minX + 10 * k, y: r.midY, width: r.width - 20 * k, height: max(0.5, k / 2))).fill()
                continue
            }
            let on = m.highlighted == i
            if on {
                DeskPalette.accent.setFill()
                UIBezierPath(roundedRect: r, cornerRadius: 8 * k).fill()
            }
            let color = on ? UIColor.white : it.enabled ? ink : ink.withAlphaComponent(0.32)
            let a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: cut]
            let h = font.lineHeight
            if it.checked, let mark = UIImage(systemName: "checkmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10.5 * k, weight: .bold))?
                .withTintColor(color, renderingMode: .alwaysOriginal) {
                mark.draw(at: CGPoint(x: r.minX + 8 * k, y: r.midY - mark.size.height / 2))
            }
            var right = r.maxX - 10 * k
            if let keys = it.keys {
                let ka: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: on ? UIColor.white : ink.withAlphaComponent(it.enabled ? 0.5 : 0.25)]
                let w = (keys as NSString).size(withAttributes: ka).width
                (keys as NSString).draw(at: CGPoint(x: right - w, y: r.midY - h / 2), withAttributes: ka)
                right -= w + 12 * k
            }
            let x = r.minX + (10 + check) * k
            (it.title as NSString).draw(in: CGRect(x: x, y: r.midY - h / 2, width: max(right - x, 0), height: h + 1), withAttributes: a)
        }
    }
}
