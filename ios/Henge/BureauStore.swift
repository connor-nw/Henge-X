// SPDX-License-Identifier: GPL-2.0-or-later
import UIKit

/// The Store, a window of the desk: the apps of the user's own Store folder in iCloud Drive (StoreClient), each on a
/// card with its icon, what it is and weighs, and a button: Get, a bar while it downloads and unpacks, Open once it is
/// here, Update when the folder has another version. Until a folder is chosen, a button asks the iPhone for one. A search field in the toolbar keeps the apps whose names have what is typed. Removing an app is
/// Settings › Apps' (as on an iPhone, where the App Store doesn't delete). The desk draws it (BureauStoreView) and gives
/// it its clicks, scrolls and keys, in the window's points from its top left.
@MainActor
final class BureauStore {
    static let toolbarHeight: CGFloat = 52
    // The App Store's, measured on a Mac (2026-12-27): a sidebar of 214 points with its search field and its sections,
    // a large title, then the apps in rows with a line between them.
    static let sidebarWidth: CGFloat = 214
    static let pad: CGFloat = 36
    static let cardHeight: CGFloat = 78
    static let gap: CGFloat = 28
    static let search = CGRect(x: 10, y: 58, width: sidebarWidth - 21, height: 28)

    /// The sidebar's sections.
    enum Section: CaseIterable {
        case discover, apps, games, updates
        var title: String {
            switch self {
            case .discover: return DeskText.t("Discover")
            case .apps: return DeskText.t("Apps")
            case .games: return DeskText.t("Games")
            case .updates: return DeskText.t("Updates")
            }
        }
        var symbol: String {
            switch self {
            case .discover: return "star"
            case .apps: return "square.grid.2x2"
            case .games: return "gamecontroller"
            case .updates: return "square.and.arrow.down"
            }
        }
        var row: CGRect {
            let i = CGFloat(Section.allCases.firstIndex(of: self) ?? 0)
            return CGRect(x: 10, y: 103 + i * 37, width: BureauStore.sidebarWidth - 21, height: 36)
        }
    }
    private(set) var section = Section.discover

    enum Button {
        case get, open, update, retry
        /// A fraction below 0: under way, without a measure yet (the download).
        case progress(Double, String)
    }

    /// What the window shows, in its points from its top left before scrolling.
    enum Item {
        case title(String, CGRect)
        case status(String, dot: UIColor?, CGRect)
        case card(index: Int, name: String, detail: String, warning: Bool, icon: UIImage?, button: Button, frame: CGRect)
        case note(String, CGRect)
        /// Something to press that isn't a card's: choosing the Store's folder (a pill), or another (a link).
        case action(String, pill: Bool, CGRect)
    }

    private(set) var scroll: CGFloat = 0
    private var contentHeight: CGFloat = 0
    /// What is typed in the search field.
    private(set) var query = ""
    var onChange: (() -> Void)?

    private var client: StoreClient { StoreClient.shared }

    init() {
        StoreClient.shared.onChange = { [weak self] in self?.onChange?() }
    }


    static func buttonFrame(in card: CGRect) -> CGRect {
        CGRect(x: card.maxX - 78, y: card.midY - 13, width: 78, height: 26)
    }

    /// The stop button beside a download's bar.
    static func stopFrame(beside button: CGRect) -> CGRect {
        CGRect(x: button.minX - 26, y: button.midY - 9, width: 18, height: 18)
    }

    /// The apps the search keeps, with their place in the catalogue.
    private var shown: [(index: Int, item: StoreClient.Item)] {
        let q = query.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        return client.items.enumerated().filter { _, i in
            if !q.isEmpty { return i.name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).contains(q) }
            switch section {
            case .discover: return true
            case .apps: return !i.isGame && !i.isAddons
            case .games: return i.isGame || i.isAddons
            case .updates: return client.installed(i) && client.outdated(i)
            }
        }.map { (index: $0.offset, item: $0.element) }
    }

    func items(size: CGSize) -> [Item] {
        let x = Self.sidebarWidth + Self.pad, w = max(size.width - x - Self.pad, 240)
        var y: CGFloat = 58
        var out: [Item] = [.title(query.isEmpty ? section.title : "« " + query + " »", CGRect(x: x, y: y, width: w, height: 38))]
        y += 48
        let green = UIColor(red: 0.20, green: 0.78, blue: 0.35, alpha: 1)

        // Where the apps come from, and changing it.
        let change = DeskText.t("Change Folder…")
        let changeWidth = ceil((change as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: 13)]).width) + 4
        let line = CGRect(x: x, y: y, width: w - changeWidth - 12, height: 20)
        let link = CGRect(x: x + w - changeWidth, y: y, width: changeWidth, height: 20)
        switch client.source {
        case .noFolder:
            out.append(.status(DeskText.t("store.nofolder"), dot: nil, CGRect(x: x, y: y, width: w, height: 20)))
            y += 32
            out.append(.action(DeskText.t("Choose Folder…"), pill: true, CGRect(x: x, y: y, width: 190, height: 30)))
            y += 16
        case .reading(let folder):
            out.append(.status(DeskText.t("store.reading").replacingOccurrences(of: "%@", with: folder), dot: nil, line))
            out.append(.action(change, pill: false, link))
        case .found(let folder):
            out.append(.status(folder + " · " + DeskText.apps(client.folderCount), dot: green, line))
            out.append(.action(change, pill: false, link))
        case .failed(let folder, let missing):
            out.append(.status(DeskText.t(missing ? "store.nocatalogue" : "store.unreadable").replacingOccurrences(of: "%@", with: folder),
                               dot: UIColor.systemOrange, line))
            out.append(.action(change, pill: false, link))
        }
        y += 30

        let columns = w >= 520 ? 2 : 1
        let cw = (w - CGFloat(columns - 1) * Self.gap) / CGFloat(columns)
        let list = shown
        for (n, entry) in list.enumerated() {
            let item = entry.item
            let f = CGRect(x: x + CGFloat(n % columns) * (cw + Self.gap), y: y + CGFloat(n / columns) * Self.cardHeight,
                           width: cw, height: Self.cardHeight)
            let button: Button
            let kind = DeskText.t(item.isGame ? "Game" : "App")
            var detail = kind + " · " + ByteText.string(item.size) + (item.version.isEmpty ? "" : " · " + item.version)
            var warning = false
            if let p = client.progress(item.id) {
                switch p.phase {
                case .downloading:
                    button = .progress(-1, DeskText.t("Downloading…"))
                case .unpacking:
                    let text = DeskText.t("store.progress").replacingOccurrences(of: "%a", with: ByteText.string(p.done))
                        .replacingOccurrences(of: "%b", with: ByteText.string(p.total))
                    button = .progress(Double(p.done) / Double(max(p.total, 1)), text)
                }
            } else if client.failed.contains(item.id) {
                button = .retry
                detail = DeskText.t(item.isAddons ? "store.addons.failed" : "Copy stopped")
                warning = true
            } else if item.isAddons, let a = client.addons {
                let names = a.updates.map(\.title)
                button = names.isEmpty ? .open : .update
                if names.count > 1 { detail = DeskText.t("store.addons.new").replacingOccurrences(of: "%d", with: "\(names.count)") } else {
                detail = names.isEmpty ? DeskText.t("store.addons.current").replacingOccurrences(of: "%d", with: "\(a.current.count)") : names[0]
                }
            } else if client.installed(item) {
                let here = client.installedVersion(item) ?? ""
                if client.outdated(item) {
                    // The version here, then the Store's, said short: what follows the part they share.
                    button = .update
                    detail = Self.change(from: here, to: item.version)
                } else {
                    button = .open
                    detail = DeskText.t("Installed") + (here.isEmpty ? " · " + kind : " · " + here)
                }
            } else {
                button = .get
            }
            out.append(.card(index: entry.index, name: item.name, detail: detail, warning: warning, icon: client.icons[item.id],
                             button: button, frame: f))
        }
        if !list.isEmpty { y += CGFloat((list.count + columns - 1) / columns) * Self.cardHeight }
        if case .found = client.source, list.isEmpty, !client.items.isEmpty {
            out.append(.status(DeskText.t(section == .updates && query.isEmpty ? "store.uptodate" : "store.none"), dot: nil, CGRect(x: x, y: y, width: w, height: 20)))
            y += 20
        }
        if case .found = client.source, client.items.isEmpty {
            out.append(.status(DeskText.t("store.empty"), dot: nil, CGRect(x: x, y: y, width: w, height: 20)))
            y += 20
        }
        y += 18
        var note = DeskText.t("store.footnote")
        if let e = client.addons?.elsewhere, !e.isEmpty, WoWFiles.installed {
            note += "\n\n" + DeskText.t("store.addons.elsewhere").replacingOccurrences(of: "%@", with: e.joined(separator: ", "))
        }
        let h = ceil((note as NSString).boundingRect(with: CGSize(width: w, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin],
                                                    attributes: [.font: UIFont.systemFont(ofSize: 12)], context: nil).height)
        out.append(.note(note, CGRect(x: x, y: y, width: w, height: h)))
        contentHeight = y + h + 20
        return out
    }

    /// "12.1.7.71423 → 71535": a version, then the next one without the beginning they have in common.
    static func change(from a: String, to b: String) -> String {
        let x = a.split(separator: ".", omittingEmptySubsequences: false), y = b.split(separator: ".", omittingEmptySubsequences: false)
        var same = 0
        while same < min(x.count, y.count) - 1, x[same] == y[same] { same += 1 }
        return a + " → " + (same > 0 ? y[same...].joined(separator: ".") : b)
    }

    /// A press in the window, from its top left (desk points): a card's button, or choosing the folder.
    func mouse(_ type: Int32, at p: CGPoint, size: CGSize) {
        guard type == 1 else { return }
        if p.x < Self.sidebarWidth {
            if let s = Section.allCases.first(where: { $0.row.contains(p) }) {
                section = s
                query = ""
                scroll = 0
                onChange?()
            }
            return
        }
        guard p.y > Self.toolbarHeight else { return }
        let c = CGPoint(x: p.x, y: p.y + scroll)
        for case .action(_, _, let f) in items(size: size) where f.insetBy(dx: -6, dy: -6).contains(c) {
            client.chooseFolder()
            return
        }
        for case .card(let index, _, _, _, _, let button, let f) in items(size: size)
            where Self.buttonFrame(in: f).union(Self.stopFrame(beside: Self.buttonFrame(in: f))).insetBy(dx: -6, dy: -6).contains(c)
                && index < client.items.count {
            let item = client.items[index]
            switch button {
            case .get, .update, .retry:
                BureauHub.log("Store: gets \(item.name)")
                client.get(item)
            case .open:
                BureauHub.log("Store: opens \(item.name)")
                client.open(item)
            case .progress:
                BureauHub.log("Store: stops \(item.name)")
                client.cancel(item)
            }
            onChange?()
            return
        }
    }

    func scroll(by dy: CGFloat, visible: CGFloat) {
        scroll = min(max(scroll + dy, 0), max(contentHeight - visible, 0))
        onChange?()
    }

    /// A key, while the Store is in front: it goes to the search field (delete, escape to empty it).
    func key(_ down: Bool, code: UInt16, chars: String) {
        guard down else { return }
        switch code {
        case 51:
            if !query.isEmpty { query.removeLast() }
        case 53:
            query = ""
        default:
            let printable = String(chars.unicodeScalars.filter { $0.value >= 32 && $0.value != 127 && !(0xF700...0xF8FF).contains($0.value) })
            guard !printable.isEmpty else { return }
            query += printable
        }
        scroll = 0
        onChange?()
    }
}

/// The Store's window, drawn: its toolbar (title, search field) and the cards.
final class BureauStoreView: UIView {
    private var store: BureauStore { BureauHub.shared.store }
    private static var blue: UIColor { DeskPalette.accent }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        contentMode = .redraw
        isOpaque = true
    }

    required init?(coder: NSCoder) { fatalError() }

    private var k: CGFloat {
        bounds.width / max(BureauHub.shared.entries.first { $0.kind == .store }?.frame.width ?? bounds.width, 1)
    }

    func refresh() { setNeedsDisplay() }

    override func draw(_ rect: CGRect) {
        let k = self.k, s = store
        let size = CGSize(width: bounds.width / max(k, 0.01), height: bounds.height / max(k, 0.01))
        func R(_ r: CGRect) -> CGRect { CGRect(x: r.minX * k, y: r.minY * k, width: r.width * k, height: r.height * k) }
        func font(_ size: CGFloat, _ weight: UIFont.Weight) -> UIFont { .systemFont(ofSize: size * k, weight: weight) }
        let ctx = UIGraphicsGetCurrentContext()
        let ink = DeskPalette.ink, grey = DeskPalette.grey

        DeskPalette.settingsPage.setFill()
        UIRectFill(bounds)

        ctx?.interpolationQuality = .high
        // The apps, scrolled.
        ctx?.saveGState()
        UIRectClip(CGRect(x: BureauStore.sidebarWidth * k, y: 0, width: bounds.width, height: bounds.height))
        ctx?.translateBy(x: 0, y: -s.scroll * k)
        for item in s.items(size: size) {
            switch item {
            case .title(let text, let f):
                (text as NSString).draw(at: R(f).origin, withAttributes: [.font: font(28, .bold), .foregroundColor: ink])

            case .status(let text, let dot, let f):
                let r = R(f)
                var x = r.minX
                if let dot {
                    dot.setFill()
                    UIBezierPath(ovalIn: CGRect(x: x, y: r.midY - 4 * k, width: 8 * k, height: 8 * k)).fill()
                    x += 16 * k
                }
                (text as NSString).draw(at: CGPoint(x: x, y: r.midY - 8.5 * k), withAttributes: [.font: font(13, .regular), .foregroundColor: grey])

            case .card(_, let name, let detail, let warning, let icon, let button, let f):
                let r = R(f)
                // The icon has a Mac's margin of its own (DeskIcons.asMacIcon).
                let pic = CGRect(x: r.minX - 6 * k, y: r.midY - 33 * k, width: 66 * k, height: 66 * k)
                if let icon { DeskIcons.asMacIcon(icon).draw(in: pic) } else {
                    DeskPalette.chosen.setFill()
                    UIBezierPath(roundedRect: pic.insetBy(dx: 6.5 * k, dy: 6.5 * k), cornerRadius: 12 * k).fill()
                }
                DeskPalette.line.setFill()
                UIBezierPath(rect: CGRect(x: pic.maxX + 8 * k, y: r.maxY - max(0.5, 0.5 * k), width: r.maxX - pic.maxX - 8 * k, height: max(0.5, 0.5 * k))).fill()
                let b = R(BureauStore.buttonFrame(in: f))
                var stop: CGFloat = 0
                if case .progress = button { stop = 28 * k }  // room for the stop button
                let textX = pic.maxX + 8 * k, textW = max(b.minX - 10 * k - stop - textX, 40 * k)
                let para = NSMutableParagraphStyle()
                para.lineBreakMode = .byTruncatingTail
                (name as NSString).draw(in: CGRect(x: textX, y: r.midY - 19 * k, width: textW, height: 20 * k),
                                        withAttributes: [.font: font(14, .medium), .foregroundColor: ink, .paragraphStyle: para])
                (detail as NSString).draw(in: CGRect(x: textX, y: r.midY + 3 * k, width: textW, height: 18 * k),
                                          withAttributes: [.font: font(12, .regular), .paragraphStyle: para,
                                                           .foregroundColor: warning ? UIColor.systemRed : grey])
                drawButton(button, in: b, k: k, font: font)

            case .note(let text, let f):
                (text as NSString).draw(with: R(f), options: [.usesLineFragmentOrigin],
                                        attributes: [.font: font(12, .regular), .foregroundColor: grey], context: nil)

            case .action(let title, let pill, let f):
                let r = R(f)
                if pill {
                    Self.blue.setFill()
                    UIBezierPath(roundedRect: r, cornerRadius: r.height / 2).fill()
                    let a: [NSAttributedString.Key: Any] = [.font: font(13, .semibold), .foregroundColor: UIColor.white]
                    let sz = (title as NSString).size(withAttributes: a)
                    (title as NSString).draw(at: CGPoint(x: r.midX - sz.width / 2, y: r.midY - sz.height / 2), withAttributes: a)
                } else {
                    (title as NSString).draw(at: CGPoint(x: r.minX, y: r.midY - 8.5 * k),
                                             withAttributes: [.font: font(13, .regular), .foregroundColor: Self.blue])
                }
            }
        }
        ctx?.restoreGState()

        // The sidebar: the search field, the sections, the account.
        let side = BureauStore.sidebarWidth * k, thin = max(0.5, 0.5 * k)
        DeskPalette.settingsSidebar.setFill()
        UIRectFill(CGRect(x: 0, y: 0, width: side, height: bounds.height))
        DeskPalette.sidebarEdge.setFill()
        UIRectFill(CGRect(x: side - thin, y: 0, width: thin, height: bounds.height))
        DeskDraw.search(R(BureauStore.search), text: s.query, editing: false, k: k)
        for section in BureauStore.Section.allCases {
            let r = R(section.row), here = section == s.section && s.query.isEmpty
            if here {
                DeskPalette.chosen.setFill()
                UIBezierPath(roundedRect: r, cornerRadius: 9 * k).fill()
            }
            DeskDraw.symbol(section.symbol, 15 * k, .regular, ink.withAlphaComponent(0.85), at: CGPoint(x: r.minX + 19 * k, y: r.midY))
            let f = font(14, here ? .semibold : .regular)
            (section.title as NSString).draw(at: CGPoint(x: r.minX + 37 * k, y: r.midY - f.lineHeight / 2), withAttributes: [.font: f, .foregroundColor: ink])
        }
        if let owner = DeskIcons.owner {
            let pic = CGRect(x: 17 * k, y: bounds.height - 52 * k, width: 35 * k, height: 35 * k)
            if let icon = DeskIcons.own("account") {
                ctx?.saveGState()
                UIBezierPath(ovalIn: pic).addClip()
                icon.draw(in: pic)
                ctx?.restoreGState()
            }
            let f = font(13, .semibold)
            (owner as NSString).draw(at: CGPoint(x: pic.maxX + 8 * k, y: pic.midY - f.lineHeight / 2), withAttributes: [.font: f, .foregroundColor: ink])
        }
    }

    private func drawButton(_ button: BureauStore.Button, in b: CGRect, k: CGFloat, font: (CGFloat, UIFont.Weight) -> UIFont) {
        func pill(_ title: String, fill: UIColor, text: UIColor) {
            fill.setFill()
            UIBezierPath(roundedRect: b, cornerRadius: b.height / 2).fill()
            var a: [NSAttributedString.Key: Any] = [.font: font(12.5, .bold), .foregroundColor: text]
            if (title as NSString).size(withAttributes: a).width > b.width - 12 * k { a[.font] = font(10.5, .bold) }
            let sz = (title as NSString).size(withAttributes: a)
            (title as NSString).draw(at: CGPoint(x: b.midX - sz.width / 2, y: b.midY - sz.height / 2), withAttributes: a)
        }
        // The App Store's: a light capsule with the system's blue in it.
        let soft = DeskPalette.dark ? UIColor(white: 0.95, alpha: 1) : UIColor(red: 0.925, green: 0.925, blue: 0.937, alpha: 1)
        switch button {
        case .get: pill(DeskText.t("Get"), fill: soft, text: Self.blue)
        case .update: pill(DeskText.t("Update"), fill: soft, text: Self.blue)
        case .retry: pill(DeskText.t("Try Again"), fill: soft, text: Self.blue)
        case .open: pill(DeskText.t("Open"), fill: soft, text: Self.blue)
        case .progress(let fraction, let text):
            let s = BureauStore.stopFrame(beside: CGRect(x: b.minX / k, y: b.minY / k, width: b.width / k, height: b.height / k))
            if let stop = UIImage(systemName: "xmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17 * k))?
                .withTintColor(DeskPalette.grey, renderingMode: .alwaysOriginal) {
                stop.draw(in: CGRect(x: s.minX * k, y: s.minY * k, width: s.width * k, height: s.height * k))
            }
            let a: [NSAttributedString.Key: Any] = [.font: font(11, .regular), .foregroundColor: DeskPalette.grey]
            let sz = (text as NSString).size(withAttributes: a)
            (text as NSString).draw(at: CGPoint(x: b.maxX - sz.width, y: b.minY - 2 * k), withAttributes: a)
            let track = CGRect(x: b.minX, y: b.maxY - 7 * k, width: b.width, height: 5 * k)
            DeskPalette.chosen.setFill()
            UIBezierPath(roundedRect: track, cornerRadius: track.height / 2).fill()
            Self.blue.setFill()
            if fraction < 0 {
                // No measure yet: a third of the track that slides along it and back (the Store is drawn 30 times a
                // second meanwhile).
                let t = Date().timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6) / 1.6
                let along = CGFloat(t < 0.5 ? t * 2 : 2 - t * 2)
                let piece = CGRect(x: track.minX + (track.width * 2 / 3) * along, y: track.minY, width: track.width / 3, height: track.height)
                UIBezierPath(roundedRect: piece, cornerRadius: track.height / 2).fill()
            } else {
                UIBezierPath(roundedRect: CGRect(x: track.minX, y: track.minY, width: track.width * min(max(fraction, 0.02), 1), height: track.height),
                             cornerRadius: track.height / 2).fill()
            }
        }
    }
}
