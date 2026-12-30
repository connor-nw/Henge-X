// SPDX-License-Identifier: GPL-2.0-or-later
import GameController
import UIKit

/// The hardware keyboard as a Mac's: Command given back to the desk, and shortcuts read by their letters.
///
/// iOS keeps ⌘Tab, ⌘Space and ⌘H for itself before any app hears of them. With Command and Control exchanged in the
/// iPhone's own settings (General › Keyboard › Hardware Keyboard › Modifier Keys) it sees Control there and lets them
/// through (tried on an iPhone Duo, 2026-12-30): `swapped` says so, and the desk exchanges them back.
@MainActor
final class DeskKeys {
    static let shared = DeskKeys()
    static let swappedKey = "henge.keys.swapped"

    static var swapped: Bool { UserDefaults.standard.bool(forKey: swappedKey) }
    static func setSwapped(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: swappedKey)
        BureauHub.log("keyboard: Command and Control \(on ? "exchanged on the iPhone, exchanged back here" : "as they are")")
    }

    /// What iOS calls the key the hand holds as Command.
    static var command: UIKeyModifierFlags { swapped ? .control : .command }

    /// A shortcut's key code by the letter printed on the key, as a Mac matches shortcuts, and not by its place on a US
    /// keyboard: on an AZERTY one ⌘A came as ⌘Q and quit the app, ⌘Z as ⌘W, ⌘, as ⌘M (2026-12-30).
    static func shortcutCode(_ code: UInt16, chars: String, flags: UInt) -> UInt16 {
        guard flags & (1 << 20) != 0, let c = chars.lowercased().first else { return code }
        if c.isASCII, c.isLetter || ",-=".contains(c) { return MacKeys.code(for: c).0 }
        if c == "+" { return 24 }
        return code
    }

    // MARK: Command let go

    private var watching = false
    private var held = Set<Int>()
    private var logged = 0

    /// The modifiers come from GameController too: the application switcher ends when Command is let go, which a page
    /// that has the keyboard tells no one.
    func start() {
        guard !watching else { return }
        watching = true
        NotificationCenter.default.addObserver(forName: .GCKeyboardDidConnect, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { DeskKeys.shared.attach() }
        }
        attach()
    }

    private func attach() {
        guard let input = GCKeyboard.coalesced?.keyboardInput else { return }
        input.keyChangedHandler = { _, _, code, down in
            let usage = Int(code.rawValue)
            guard (224...231).contains(usage) else { return }
            MainActor.assumeIsolated { DeskKeys.shared.modifier(usage, down, by: "GameController") }
        }
        BureauHub.log("keyboard: its modifiers are watched")
    }

    /// A modifier went down or up, as GameController or UIKit has it. The log says which, to know what the iPhone's
    /// exchange (or "No Action") makes of each key; never what is typed.
    func modifier(_ usage: Int, _ down: Bool, by source: String) {
        guard (224...231).contains(usage) else { return }
        if logged < 60 {
            logged += 1
            let names = ["Control", "Shift", "Option", "Command"]
            BureauHub.log("keyboard, \(source): \(usage < 228 ? "left" : "right") \(names[(usage - 224) % 4]) \(down ? "down" : "up")")
        }
        let command: Set<Int> = [224, 227, 228, 231]
        if down { held.insert(usage) } else {
            held.remove(usage)
            if command.contains(usage), held.isDisjoint(with: command) { BureauHub.shared.switcher.commit() }
        }
    }

    func forget() { held = [] }
}

// MARK: - The application switcher (⌘Tab)

/// The open apps, the last used first: Tab goes on, Shift goes back, letting Command go brings the chosen one.
@MainActor
final class BureauSwitcher {
    struct App { let key: String, name: String }
    private(set) var apps: [App] = []
    private(set) var chosen = 0
    /// On screen: not at once, a quick ⌘Tab changes apps without it, as on a Mac.
    private(set) var shown = false
    var onChange: (() -> Void)?
    private var turn = 0
    var active: Bool { !apps.isEmpty }

    func step(back: Bool) {
        if apps.isEmpty {
            let entries = BureauHub.shared.entries
            for e in entries.reversed().filter({ !$0.minimized }) + entries.reversed().filter(\.minimized)
            where !apps.contains(where: { $0.key == e.key }) {
                apps.append(App(key: e.key, name: e.displayName))
            }
            guard !apps.isEmpty else { return }
            // Nothing in front (every window in the Dock): the first is the one to bring back.
            let front = entries.contains { !$0.minimized }
            chosen = back ? apps.count - 1 : front ? min(1, apps.count - 1) : 0
            turn += 1
            let now = turn
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                guard let self, self.turn == now, self.active else { return }
                self.shown = true
                self.onChange?()
            }
            return
        }
        chosen = (chosen + (back ? -1 : 1) + apps.count) % apps.count
        shown = true
        onChange?()
    }

    func commit() {
        guard active else { return }
        let app = apps[chosen]
        cancel()
        BureauHub.shared.bringApp(app.key)
    }

    func cancel() {
        guard active else { return }
        apps = []
        shown = false
        onChange?()
    }

    /// Q and H act on the chosen app, as on a Mac.
    func act(quit: Bool) {
        guard active else { return }
        let key = apps[chosen].key
        if quit { BureauHub.shared.quitKey(key) } else { BureauHub.shared.hide(key) }
        if quit {
            apps.remove(at: chosen)
            chosen = min(chosen, max(apps.count - 1, 0))
            if apps.isEmpty { shown = false }
        }
        onChange?()
    }

    // Its places, in the desk's points from the panel's top left.
    static let pad: CGFloat = 18, label: CGFloat = 24
    func cell(in desk: CGSize) -> CGFloat { min(116, (desk.width - 80 - 2 * Self.pad) / CGFloat(max(apps.count, 1))) }
    func frame(in desk: CGSize) -> CGRect {
        let c = cell(in: desk), w = c * CGFloat(apps.count) + 2 * Self.pad, h = c + 2 * Self.pad + Self.label
        return CGRect(x: ((desk.width - w) / 2).rounded(), y: ((desk.height - h) / 2).rounded(), width: w, height: h)
    }
    func press(_ p: CGPoint, desk: CGSize) {
        let f = frame(in: desk), i = Int((p.x - f.minX - Self.pad) / cell(in: desk))
        guard f.contains(p), p.x >= f.minX + Self.pad, apps.indices.contains(i) else { cancel(); return }
        chosen = i
        commit()
    }
}

// MARK: - The search over the desk (⌘Space)

/// Spotlight's place: an app or a settings pane by its name, else the web.
@MainActor
final class BureauSpotlight {
    enum Target { case dock(String), page(BureauSettings.Page), web(String) }
    struct Result { let title: String, detail: String, target: Target }
    private(set) var open = false
    private(set) var text = ""
    private(set) var results: [Result] = []
    private(set) var chosen = 0
    private var allSelected = false
    var onChange: (() -> Void)?

    func toggle() { open ? close() : show() }

    func show() {
        open = true
        text = ""
        find()
        // The letters come to the desk, not to the page that had the keyboard.
        BureauHub.shared.takeKeys()
        onChange?()
    }

    func close() {
        guard open else { return }
        open = false
        onChange?()
    }

    private static func plain(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }

    private func find() {
        chosen = 0
        results = []
        let q = Self.plain(text.trimmingCharacters(in: .whitespaces))
        guard !q.isEmpty else { return }
        // A name that begins with it, then one with a word that does, then one that has it.
        func rank(_ name: String) -> Int? {
            let n = Self.plain(name)
            if n.hasPrefix(q) { return 0 }
            if n.split(whereSeparator: { " -&'’".contains($0) }).contains(where: { $0.hasPrefix(q) }) { return 1 }
            return n.contains(q) ? 2 : nil
        }
        var found: [(rank: Int, result: Result)] = []
        for item in BureauHub.shared.dock {
            let name = BureauHub.shared.shownName(item)
            if let r = [rank(name), rank(item.name)].compactMap({ $0 }).min() {
                found.append((r, Result(title: name, detail: DeskText.t(item.key == "downloads" ? "Folder" : "Application"), target: .dock(item.key))))
            }
        }
        for page in BureauSettings.Page.allCases where page != .general {
            if let r = rank(page.title) {
                found.append((r + 3, Result(title: page.title, detail: DeskText.t("System Settings"), target: .page(page))))
            }
        }
        results = found.enumerated().sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }.prefix(6).map(\.element.result)
        let typed = text.trimmingCharacters(in: .whitespaces)
        let site = BureauBrowser.url(from: typed)
        let web = Result(title: site?.host ?? DeskText.t("browser.searchFor").replacingOccurrences(of: "%@", with: typed),
                         detail: BureauBrowser.appName,
                         target: .web(site?.absoluteString ?? BureauBrowser.searchPrefix + (typed.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? typed)))
        if site != nil { results.insert(web, at: 0) } else { results.append(web) }
    }

    func key(_ code: UInt16, _ chars: String, _ flags: UInt) {
        let command = flags & (1 << 20) != 0
        switch code {
        case 53: if text.isEmpty { close() } else { text = ""; find(); onChange?() }
        case 36, 76: run(chosen)
        case 125: chosen = min(chosen + 1, max(results.count - 1, 0)); onChange?()
        case 126: chosen = max(chosen - 1, 0); onChange?()
        case 51:
            if command || allSelected { text = "" } else if !text.isEmpty { text.removeLast() }
            changed()
        case 9 where command:
            guard let s = UIPasteboard.general.string?.components(separatedBy: .newlines).first, !s.isEmpty else { return }
            text = allSelected ? s : text + s
            changed()
        case 0 where command: allSelected = !text.isEmpty; onChange?()
        default:
            guard flags & (1 << 20 | 1 << 18) == 0, !chars.isEmpty,
                  chars.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value != 127 && !(0xF700...0xF8FF).contains($0.value) }) else { return }
            text = allSelected ? chars : text + chars
            changed()
        }
    }
    var selected: Bool { allSelected && !text.isEmpty }
    private func changed() {
        allSelected = false
        find()
        onChange?()
    }

    private func run(_ i: Int) {
        guard results.indices.contains(i) else { return }
        let target = results[i].target
        close()
        switch target {
        case .dock(let key): BureauHub.shared.openDock { $0.key == key }
        case .page(let page): BureauHub.shared.showSettings(page: page)
        case .web(let address): BureauHub.shared.openInBrowser(address)
        }
    }

    // Its places, in the desk's points from the desk's top left.
    static let field: CGFloat = 56, row: CGFloat = 46, pad: CGFloat = 8
    func frame(in desk: CGSize) -> CGRect {
        let w = min(640, desk.width - 40), h = Self.field + (results.isEmpty ? 0 : CGFloat(results.count) * Self.row + 2 * Self.pad)
        return CGRect(x: ((desk.width - w) / 2).rounded(), y: (desk.height * 0.2).rounded(), width: w, height: h)
    }
    private func row(at p: CGPoint, desk: CGSize) -> Int? {
        let f = frame(in: desk), y = p.y - f.minY - Self.field - Self.pad
        guard f.contains(p), y >= 0 else { return nil }
        let i = Int(y / Self.row)
        return results.indices.contains(i) ? i : nil
    }
    func press(_ p: CGPoint, desk: CGSize) {
        guard frame(in: desk).contains(p) else { close(); return }
        if let i = row(at: p, desk: desk) { run(i) }
    }
    func hover(_ p: CGPoint, desk: CGSize) {
        if let i = row(at: p, desk: desk), i != chosen { chosen = i; onChange?() }
    }
}

// MARK: - Their drawing

/// The switcher or the search, on glass: drawn as macOS 27 has them, in the desk's points.
final class BureauOverlayView: UIVisualEffectView {
    private let drawing = Drawing()
    init() {
        super.init(effect: nil)
        drawing.backgroundColor = .clear
        drawing.isOpaque = false
        drawing.contentMode = .redraw
        contentView.addSubview(drawing)
        isHidden = true
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ draw: @escaping (CGRect) -> Void, scale: CGFloat) {
        effect = DeskTheme.menuMaterial()
        isHidden = false
        drawing.contentScaleFactor = scale
        drawing.paint = draw
        drawing.frame = bounds
        drawing.setNeedsDisplay()
    }
    func hide() {
        isHidden = true
        effect = nil
        drawing.paint = nil
    }

    private final class Drawing: UIView {
        var paint: ((CGRect) -> Void)?
        override func draw(_ rect: CGRect) { paint?(bounds) }
    }

    @MainActor
    static func switcher(_ s: BureauSwitcher, desk: CGSize, icon: @escaping (String) -> UIImage?) -> (CGRect) -> Void {
        { r in
            let c = s.cell(in: desk), pad = BureauSwitcher.pad, ink = DeskPalette.ink
            for (i, app) in s.apps.enumerated() {
                let cell = CGRect(x: pad + CGFloat(i) * c, y: pad, width: c, height: c)
                if i == s.chosen {
                    ink.withAlphaComponent(DeskPalette.dark ? 0.2 : 0.13).setFill()
                    UIBezierPath(roundedRect: cell, cornerRadius: c * 0.2).fill()
                    let style = NSMutableParagraphStyle()
                    style.alignment = .center
                    style.lineBreakMode = .byTruncatingTail
                    let font = UIFont.systemFont(ofSize: 13, weight: .medium)
                    let w = min(max(c + 60, 160), r.width - 12), x = min(max(cell.midX - w / 2, 6), r.width - w - 6)
                    (app.name as NSString).draw(with: CGRect(x: x, y: cell.maxY + 8, width: w, height: font.lineHeight + 2),
                                                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                                attributes: [.font: font, .foregroundColor: ink, .paragraphStyle: style], context: nil)
                }
                icon(app.key)?.draw(in: cell.insetBy(dx: c * 0.09, dy: c * 0.09))
            }
        }
    }

    @MainActor
    static func spotlight(_ s: BureauSpotlight, icon: @escaping (String) -> UIImage?) -> (CGRect) -> Void {
        { r in
            let ink = DeskPalette.ink, field = BureauSpotlight.field, pad = BureauSpotlight.pad, h = BureauSpotlight.row
            DeskDraw.symbol("magnifyingglass", 21, .medium, ink.withAlphaComponent(0.75), at: CGPoint(x: 31, y: field / 2))
            let font = UIFont.systemFont(ofSize: 22), empty = s.text.isEmpty
            let words = (empty ? DeskText.t("Search") : s.text) as NSString
            var a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink.withAlphaComponent(empty ? 0.4 : 1)]
            if s.selected { a[.backgroundColor] = DeskPalette.accent.withAlphaComponent(0.35) }
            let room = r.width - 56 - 20, wide = words.size(withAttributes: a).width, top = (field - font.lineHeight) / 2
            UIGraphicsGetCurrentContext()?.saveGState()
            UIRectClip(CGRect(x: 54, y: 0, width: room + 6, height: field))
            // The end of a long line stays in sight, where one types.
            words.draw(at: CGPoint(x: 56 + (empty ? 0 : min(room - wide, 0)), y: top), withAttributes: a)
            DeskPalette.accent.setFill()
            UIRectFill(CGRect(x: 56 + (empty ? -1 : min(wide, room) + 1), y: top, width: 2, height: font.lineHeight))
            UIGraphicsGetCurrentContext()?.restoreGState()
            guard !s.results.isEmpty else { return }
            ink.withAlphaComponent(0.14).setFill()
            UIRectFill(CGRect(x: 0, y: field - 0.5, width: r.width, height: 0.5))
            for (i, result) in s.results.enumerated() {
                let row = CGRect(x: pad, y: field + pad + CGFloat(i) * h, width: r.width - 2 * pad, height: h), on = i == s.chosen
                if on {
                    DeskPalette.accent.setFill()
                    UIBezierPath(roundedRect: row, cornerRadius: 10).fill()
                }
                let box = CGRect(x: row.minX + 10, y: row.midY - 15, width: 30, height: 30)
                switch result.target {
                case .dock(let key): icon(key)?.draw(in: box)
                case .web: icon("browser")?.draw(in: box)
                case .page: icon("settings")?.draw(in: box)
                }
                let color = on ? UIColor.white : ink
                let name = UIFont.systemFont(ofSize: 14, weight: .medium), small = UIFont.systemFont(ofSize: 12)
                let detail = result.detail as NSString, da: [NSAttributedString.Key: Any] = [.font: small, .foregroundColor: color.withAlphaComponent(on ? 0.85 : 0.55)]
                let dw = min(detail.size(withAttributes: da).width.rounded(.up), row.width * 0.35)
                detail.draw(with: CGRect(x: row.maxX - 12 - dw, y: row.midY - small.lineHeight / 2, width: dw, height: small.lineHeight),
                            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: da, context: nil)
                (result.title as NSString).draw(with: CGRect(x: box.maxX + 11, y: row.midY - name.lineHeight / 2,
                                                             width: max(row.maxX - 24 - dw - box.maxX - 11, 0), height: name.lineHeight),
                                                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                                attributes: [.font: name, .foregroundColor: color], context: nil)
            }
        }
    }
}
