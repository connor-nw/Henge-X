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
    static let pad: CGFloat = 22
    static let cardHeight: CGFloat = 84
    static let gap: CGFloat = 12

    enum Button {
        case get, open, update, retry
        /// A fraction below 0: under way, without a measure yet (the download).
        case progress(Double, String)
    }

    /// What the window shows, in its points from its top left before scrolling.
    enum Item {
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

    static func searchField(width: CGFloat) -> CGRect {
        CGRect(x: width - 16 - 210, y: 12, width: 210, height: 28)
    }

    static func buttonFrame(in card: CGRect) -> CGRect {
        CGRect(x: card.maxX - 16 - 96, y: card.midY - 14, width: 96, height: 28)
    }

    /// The stop button beside a download's bar.
    static func stopFrame(beside button: CGRect) -> CGRect {
        CGRect(x: button.minX - 26, y: button.midY - 9, width: 18, height: 18)
    }

    /// The apps the search keeps, with their place in the catalogue.
    private var shown: [(index: Int, item: StoreClient.Item)] {
        let q = query.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        return client.items.enumerated().filter { _, i in
            q.isEmpty || i.name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).contains(q)
        }.map { (index: $0.offset, item: $0.element) }
    }

    func items(size: CGSize) -> [Item] {
        let x = Self.pad, w = max(size.width - 2 * Self.pad, 240)
        var y = Self.toolbarHeight + 16
        var out: [Item] = []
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
            out.append(.status(folder + " · " + DeskText.apps(client.items.count), dot: green, line))
            out.append(.action(change, pill: false, link))
        case .failed(let folder, let missing):
            out.append(.status(DeskText.t(missing ? "store.nocatalogue" : "store.unreadable").replacingOccurrences(of: "%@", with: folder),
                               dot: UIColor.systemOrange, line))
            out.append(.action(change, pill: false, link))
        }
        y += 34

        let columns = w >= 560 ? 2 : 1
        let cw = (w - CGFloat(columns - 1) * Self.gap) / CGFloat(columns)
        let list = shown
        for (n, entry) in list.enumerated() {
            let item = entry.item
            let f = CGRect(x: x + CGFloat(n % columns) * (cw + Self.gap), y: y + CGFloat(n / columns) * (Self.cardHeight + Self.gap),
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
                detail = DeskText.t("Copy stopped")
                warning = true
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
        if !list.isEmpty { y += CGFloat((list.count + columns - 1) / columns) * (Self.cardHeight + Self.gap) - Self.gap }
        if case .found = client.source, client.items.isEmpty {
            out.append(.status(DeskText.t("store.empty"), dot: nil, CGRect(x: x, y: y, width: w, height: 20)))
            y += 20
        }
        y += 18
        let note = DeskText.t("store.footnote")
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
        guard type == 1, p.y > Self.toolbarHeight else { return }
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
    private static let blue = UIColor(red: 0.039, green: 0.518, blue: 1.0, alpha: 1)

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

        // The cards, scrolled, under the toolbar.
        ctx?.saveGState()
        UIRectClip(CGRect(x: 0, y: BureauStore.toolbarHeight * k, width: bounds.width, height: bounds.height))
        ctx?.translateBy(x: 0, y: -s.scroll * k)
        for item in s.items(size: size) {
            switch item {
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
                DeskPalette.settingsGroup.setFill()
                UIBezierPath(roundedRect: r, cornerRadius: 14 * k).fill()
                let pic = CGRect(x: r.minX + 14 * k, y: r.midY - 29 * k, width: 58 * k, height: 58 * k)
                if let icon {
                    ctx?.saveGState()
                    UIBezierPath(roundedRect: pic, cornerRadius: 13 * k).addClip()
                    icon.draw(in: pic)
                    ctx?.restoreGState()
                } else {
                    UIColor(white: 0.5, alpha: 0.25).setFill()
                    UIBezierPath(roundedRect: pic, cornerRadius: 13 * k).fill()
                }
                let b = R(BureauStore.buttonFrame(in: f))
                var stop: CGFloat = 0
                if case .progress = button { stop = 28 * k }  // room for the stop button
                let textX = pic.maxX + 14 * k, textW = max(b.minX - 10 * k - stop - textX, 40 * k)
                let para = NSMutableParagraphStyle()
                para.lineBreakMode = .byTruncatingTail
                (name as NSString).draw(in: CGRect(x: textX, y: r.midY - 19 * k, width: textW, height: 20 * k),
                                        withAttributes: [.font: font(15, .semibold), .foregroundColor: ink, .paragraphStyle: para])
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

        // The toolbar: the title after the traffic lights, the search field at the right, a hairline under.
        DeskPalette.settingsPage.setFill()
        UIRectFill(CGRect(x: 0, y: 0, width: bounds.width, height: BureauStore.toolbarHeight * k))
        DeskPalette.line.setFill()
        UIRectFill(CGRect(x: 0, y: BureauStore.toolbarHeight * k - max(1, 0.5 * k), width: bounds.width, height: max(1, 0.5 * k)))
        let title = DeskText.t("Store") as NSString
        let ta: [NSAttributedString.Key: Any] = [.font: font(15, .semibold), .foregroundColor: ink]
        title.draw(at: CGPoint(x: 92 * k, y: (BureauStore.toolbarHeight * k - title.size(withAttributes: ta).height) / 2), withAttributes: ta)
        let field = R(BureauStore.searchField(width: size.width))
        DeskPalette.searchField.setFill()
        UIBezierPath(roundedRect: field, cornerRadius: field.height / 2).fill()
        if let glass = UIImage(systemName: "magnifyingglass", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12 * k, weight: .medium))?
            .withTintColor(grey, renderingMode: .alwaysOriginal) {
            glass.draw(at: CGPoint(x: field.minX + 9 * k, y: field.midY - glass.size.height / 2))
        }
        let typed = !s.query.isEmpty
        ((typed ? s.query : DeskText.t("Search")) as NSString).draw(
            at: CGPoint(x: field.minX + 28 * k, y: field.midY - 8.5 * k),
            withAttributes: [.font: font(13, .regular), .foregroundColor: typed ? ink : grey])
    }

    private func drawButton(_ button: BureauStore.Button, in b: CGRect, k: CGFloat, font: (CGFloat, UIFont.Weight) -> UIFont) {
        func pill(_ title: String, fill: UIColor, text: UIColor) {
            fill.setFill()
            UIBezierPath(roundedRect: b, cornerRadius: b.height / 2).fill()
            let a: [NSAttributedString.Key: Any] = [.font: font(13, .semibold), .foregroundColor: text]
            let sz = (title as NSString).size(withAttributes: a)
            (title as NSString).draw(at: CGPoint(x: b.midX - sz.width / 2, y: b.midY - sz.height / 2), withAttributes: a)
        }
        let soft = Self.blue.withAlphaComponent(DeskPalette.dark ? 0.28 : 0.12)
        switch button {
        case .get: pill(DeskText.t("Get"), fill: soft, text: Self.blue)
        case .update: pill(DeskText.t("Update"), fill: soft, text: Self.blue)
        case .retry: pill(DeskText.t("Try Again"), fill: soft, text: Self.blue)
        case .open: pill(DeskText.t("Open"), fill: DeskPalette.chosen, text: DeskPalette.ink)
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
