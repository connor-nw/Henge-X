import UIKit

/// System Settings' window, drawn: the sidebar, the toolbar and the pane (BureauSettings' items). The glass preview is
/// a real UIVisualEffectView over a piece of the wallpaper, so the slider shows the glass the Dock will have.
final class BureauSettingsView: UIView {
    private var settings: BureauSettings { BureauHub.shared.settings }
    private let previewImage = UIImageView()
    private let previewGlass = UIVisualEffectView(effect: nil)
    private var previewIcons: [UIImageView] = []

    private static let blue = UIColor(red: 0.184, green: 0.486, blue: 0.965, alpha: 1)
    private static var ink: UIColor { DeskPalette.ink }
    private static var grey: UIColor { DeskPalette.grey }
    private static var page: UIColor { DeskPalette.settingsPage }
    private static var groupFill: UIColor { DeskPalette.settingsGroup }
    private static var line: UIColor { DeskPalette.line }
    private static var sidebar: UIColor { DeskPalette.settingsSidebar }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        contentMode = .redraw
        isOpaque = true
        previewImage.contentMode = .scaleAspectFill
        previewImage.clipsToBounds = true
        addSubview(previewImage)
        previewImage.addSubview(previewGlass)
        previewImage.isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    private var k: CGFloat {
        bounds.width / max(BureauHub.shared.entries.first { $0.kind == .settings }?.frame.width ?? bounds.width, 1)
    }

    private var deskSize: CGSize { CGSize(width: bounds.width / max(k, 0.01), height: bounds.height / max(k, 0.01)) }

    /// Settings in front: the sidebar's choice blue, as in a Mac's key window; grey otherwise.
    private var active: Bool { BureauHub.shared.focused?.kind == .settings }

    override func layoutSubviews() {
        super.layoutSubviews()
        placePreview()
    }

    /// The glass preview where the Appearance pane has it, with three of the Dock's icons in it.
    private func placePreview() {
        let k = self.k, s = settings
        var frame: CGRect?
        if s.page == .appearance {
            for case .glassPreview(let f) in s.items(size: deskSize) { frame = f }
        }
        guard var f = frame else {
            previewImage.isHidden = true
            return
        }
        f.origin.y -= s.scroll
        let shown = CGRect(x: f.minX * k, y: f.minY * k, width: f.width * k, height: f.height * k)
        previewImage.isHidden = f.minY < BureauSettings.toolbarHeight
        previewImage.frame = shown
        previewImage.layer.cornerRadius = 10 * k
        previewImage.image = DeskTheme.image
        previewGlass.effect = DeskTheme.material()
        previewGlass.overrideUserInterfaceStyle = DeskTheme.lightMode ? .light : .dark
        let icons = [DeskIcons.own("finder") ?? DeskIcons.files, DeskIcons.own("settings") ?? DeskIcons.settings,
                     DeskIcons.own("downloads") ?? DeskIcons.downloads]
        if previewIcons.count != icons.count {
            previewIcons.forEach { $0.removeFromSuperview() }
            previewIcons = icons.map { _ in
                let v = UIImageView()
                v.contentMode = .scaleAspectFit
                previewGlass.contentView.addSubview(v)
                return v
            }
        }
        let tile = 46 * k, pad = 6 * k
        let gw = CGFloat(icons.count) * tile + 2 * pad, gh = tile + 2 * pad
        previewGlass.frame = CGRect(x: (shown.width - gw) / 2, y: shown.height - gh - 14 * k, width: gw, height: gh)
        DeskTheme.round(previewGlass, 18 * k)
        for (i, v) in previewIcons.enumerated() {
            v.image = icons[i]
            v.frame = CGRect(x: pad + CGFloat(i) * tile, y: pad, width: tile, height: tile)
        }
    }

    func refresh() {
        setNeedsDisplay()
        setNeedsLayout()
    }

    /// A pane's icon: the Mac's own, else a symbol on a coloured rounded square.
    private func paneIcon(_ p: BureauSettings.Page, in r: CGRect) {
        if let image = DeskIcons.own(p.pane) {
            image.draw(in: r)
            return
        }
        p.symbol.color.setFill()
        UIBezierPath(roundedRect: r.insetBy(dx: r.width * 0.06, dy: r.height * 0.06), cornerRadius: r.width * 0.24).fill()
        symbol(p.symbol.name, color: .white, in: r.insetBy(dx: r.width * 0.26, dy: r.height * 0.26))
    }

    /// Henge X's own icon, for its row at the top of the sidebar (where a Mac shows its account).
    private static let appIcon: UIImage? = {
        guard let icons = Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any],
              let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
              let files = primary["CFBundleIconFiles"] as? [String], let last = files.last else { return nil }
        return UIImage(named: last)
    }()

    override func draw(_ rect: CGRect) {
        let k = self.k, s = settings, size = deskSize
        func R(_ r: CGRect) -> CGRect { CGRect(x: r.minX * k, y: r.minY * k, width: r.width * k, height: r.height * k) }
        func font(_ size: CGFloat, _ weight: UIFont.Weight) -> UIFont { .systemFont(ofSize: size * k, weight: weight) }
        let ctx = UIGraphicsGetCurrentContext()

        Self.page.setFill()
        UIRectFill(bounds)

        // The pane, scrolled, under the toolbar.
        ctx?.saveGState()
        UIRectClip(CGRect(x: BureauSettings.sidebarWidth * k, y: BureauSettings.toolbarHeight * k, width: bounds.width, height: bounds.height))
        ctx?.translateBy(x: 0, y: -s.scroll * k)
        for item in s.items(size: size) { draw(item, k: k, R: R, font: font) }
        ctx?.restoreGState()

        // The toolbar: back and forward in a capsule, the pane's name (General has its own in its header).
        let back = R(BureauSettings.backButton()), forward = R(BureauSettings.forwardButton())
        let capsule = back.union(forward)
        DeskPalette.control.setFill()
        let cap = UIBezierPath(roundedRect: capsule, cornerRadius: capsule.height / 2)
        ctx?.saveGState()
        ctx?.setShadow(offset: CGSize(width: 0, height: 0.5 * k), blur: 2 * k, color: UIColor(white: 0, alpha: 0.14).cgColor)
        cap.fill()
        ctx?.restoreGState()
        Self.line.setFill()
        UIBezierPath(rect: CGRect(x: back.maxX - 0.5, y: back.minY + 9 * k, width: max(1, 0.5 * k), height: back.height - 18 * k)).fill()
        symbol("chevron.left", color: s.canGoBack ? Self.ink : Self.grey.withAlphaComponent(0.45), in: back.insetBy(dx: 12 * k, dy: 10 * k))
        symbol("chevron.right", color: s.canGoForward ? Self.ink : Self.grey.withAlphaComponent(0.45), in: forward.insetBy(dx: 12 * k, dy: 10 * k))
        if s.page != .general {
            let title = s.page.title as NSString
            let ta: [NSAttributedString.Key: Any] = [.font: font(15, .semibold), .foregroundColor: Self.ink]
            let tsz = title.size(withAttributes: ta)
            title.draw(at: CGPoint(x: forward.maxX + 14 * k, y: capsule.midY - tsz.height / 2), withAttributes: ta)
        }

        // The sidebar, the full height, under the traffic lights.
        Self.sidebar.setFill()
        UIRectFill(CGRect(x: 0, y: 0, width: BureauSettings.sidebarWidth * k, height: bounds.height))
        Self.line.setFill()
        UIRectFill(CGRect(x: BureauSettings.sidebarWidth * k - max(1, 0.5 * k), y: 0, width: max(1, 0.5 * k), height: bounds.height))

        // The search field.
        let field = R(BureauSettings.search)
        DeskPalette.searchField.setFill()
        UIBezierPath(roundedRect: field, cornerRadius: field.height / 2).fill()
        symbol("magnifyingglass", color: Self.grey, in: CGRect(x: field.minX + 9 * k, y: field.midY - 6.5 * k, width: 13 * k, height: 13 * k))
        let typed = !s.query.isEmpty
        ((typed ? s.query : DeskText.t("Search")) as NSString).draw(
            at: CGPoint(x: field.minX + 28 * k, y: field.midY - 8.5 * k),
            withAttributes: [.font: font(13, .regular), .foregroundColor: typed ? Self.ink : Self.grey])

        // Henge X's own row, where a Mac has its account.
        let acc = R(BureauSettings.account)
        let pic = CGRect(x: acc.minX + 6 * k, y: acc.midY - 18 * k, width: 36 * k, height: 36 * k)
        if let icon = Self.appIcon {
            ctx?.saveGState()
            UIBezierPath(roundedRect: pic, cornerRadius: 8.5 * k).addClip()
            icon.draw(in: pic)
            ctx?.restoreGState()
        }
        ("Henge X" as NSString).draw(at: CGPoint(x: pic.maxX + 10 * k, y: acc.midY - 17 * k),
                                     withAttributes: [.font: font(13, .semibold), .foregroundColor: Self.ink])
        (HengeLog.deviceModel as NSString).draw(at: CGPoint(x: pic.maxX + 10 * k, y: acc.midY + 1 * k),
                                               withAttributes: [.font: font(11, .regular), .foregroundColor: Self.grey])

        // The panes.
        for r in s.sidebarRows() {
            let f = R(r.frame), here = r.page == s.page.parent
            if here {
                (active ? Self.blue : DeskPalette.chosen).setFill()
                UIBezierPath(roundedRect: f, cornerRadius: 8 * k).fill()
            }
            paneIcon(r.page, in: CGRect(x: f.minX + 8 * k, y: f.midY - 10.5 * k, width: 21 * k, height: 21 * k))
            let white = here && active
            (r.page.title as NSString).draw(at: CGPoint(x: f.minX + 36 * k, y: f.midY - 8.5 * k),
                                           withAttributes: [.font: font(13, .regular), .foregroundColor: white ? UIColor.white : Self.ink])
        }
    }

    private func draw(_ item: BureauSettings.Item, k: CGFloat, R: (CGRect) -> CGRect, font: (CGFloat, UIFont.Weight) -> UIFont) {
        switch item {
        case .group(let f):
            Self.groupFill.setFill()
            UIBezierPath(roundedRect: R(f), cornerRadius: 12 * k).fill()

        case .header(let page, let title, let text, let f):
            let r = R(f)
            paneIcon(page, in: CGRect(x: r.midX - 26 * k, y: r.minY + 20 * k, width: 52 * k, height: 52 * k))
            let para = NSMutableParagraphStyle()
            para.alignment = .center
            (title as NSString).draw(in: CGRect(x: r.minX, y: r.minY + 80 * k, width: r.width, height: 30 * k),
                                     withAttributes: [.font: font(22, .bold), .foregroundColor: Self.ink, .paragraphStyle: para])
            (text as NSString).draw(with: CGRect(x: r.minX + 30 * k, y: r.minY + 110 * k, width: r.width - 60 * k, height: r.height - 110 * k),
                                    options: [.usesLineFragmentOrigin],
                                    attributes: [.font: font(12.5, .regular), .foregroundColor: Self.ink.withAlphaComponent(0.78),
                                                 .paragraphStyle: para],
                                    context: nil)

        case .section(let text, let f):
            (text as NSString).draw(at: R(f).origin, withAttributes: [.font: font(13, .bold), .foregroundColor: Self.ink])

        case .row(let label, let value, let icon, let pane, let checked, let selected, let chevron, let separator, let f):
            let r = R(f)
            if selected {
                Self.blue.setFill()
                UIBezierPath(roundedRect: r.insetBy(dx: 5 * k, dy: 3 * k), cornerRadius: 7 * k).fill()
            }
            var x = r.minX + 12 * k
            if let pane {
                paneIcon(pane, in: CGRect(x: x, y: r.midY - 11 * k, width: 22 * k, height: 22 * k))
                x += 34 * k
            } else if let icon {
                icon.draw(in: CGRect(x: x - 2 * k, y: r.midY - 13 * k, width: 26 * k, height: 26 * k))
                x += 34 * k
            } else {
                x += 2 * k
            }
            let ink = selected ? UIColor.white : Self.ink
            (label as NSString).draw(at: CGPoint(x: x, y: r.midY - 8.5 * k), withAttributes: [.font: font(13, .regular), .foregroundColor: ink])
            var right = r.maxX - 14 * k
            if chevron {
                symbol("chevron.right", color: Self.grey.withAlphaComponent(0.7), in: CGRect(x: right - 8 * k, y: r.midY - 6 * k, width: 8 * k, height: 12 * k))
                right -= 18 * k
            }
            if let value {
                let a: [NSAttributedString.Key: Any] = [.font: font(13, .regular), .foregroundColor: selected ? UIColor.white : Self.grey]
                let w = (value as NSString).size(withAttributes: a).width
                (value as NSString).draw(at: CGPoint(x: right - w, y: r.midY - 8.5 * k), withAttributes: a)
            }
            if checked { symbol("checkmark", color: Self.blue, in: CGRect(x: r.maxX - 30 * k, y: r.midY - 7 * k, width: 14 * k, height: 14 * k)) }
            if separator {
                Self.line.setFill()
                UIRectFill(CGRect(x: x, y: r.maxY - max(1, 0.5 * k), width: r.maxX - 12 * k - x, height: max(1, 0.5 * k)))
            }

        case .button(let title, let f):
            let r = R(f)
            DeskPalette.control.setFill()
            let b = UIBezierPath(roundedRect: r, cornerRadius: 7 * k)
            let ctx = UIGraphicsGetCurrentContext()
            ctx?.saveGState()
            ctx?.setShadow(offset: CGSize(width: 0, height: 0.5 * k), blur: 1.5 * k, color: UIColor(white: 0, alpha: 0.2).cgColor)
            b.fill()
            ctx?.restoreGState()
            let a: [NSAttributedString.Key: Any] = [.font: font(13, .regular), .foregroundColor: Self.ink]
            let sz = (title as NSString).size(withAttributes: a)
            (title as NSString).draw(at: CGPoint(x: r.midX - sz.width / 2, y: r.midY - sz.height / 2), withAttributes: a)

        case .mode(let a, let selected, let f):
            let r = R(f), pic = CGRect(x: r.minX, y: r.minY, width: r.width, height: 46 * k)
            drawMode(a, in: pic, k: k)
            if selected {
                Self.blue.setStroke()
                let ring = UIBezierPath(roundedRect: pic.insetBy(dx: -2.5 * k, dy: -2.5 * k), cornerRadius: 8 * k)
                ring.lineWidth = 2.5 * k
                ring.stroke()
            }
            let name = DeskText.t(a == .light ? "Light" : a == .dark ? "Dark" : "Auto") as NSString
            let para = NSMutableParagraphStyle()
            para.alignment = .center
            name.draw(in: CGRect(x: r.minX - 14 * k, y: pic.maxY + 6 * k, width: r.width + 28 * k, height: 16 * k),
                      withAttributes: [.font: font(11.5, selected ? .semibold : .regular), .foregroundColor: Self.ink, .paragraphStyle: para])

        case .glassPreview(let f):
            UIColor(white: 0, alpha: 0.08).setStroke()
            let p = UIBezierPath(roundedRect: R(f).insetBy(dx: -0.5 * k, dy: -0.5 * k), cornerRadius: 10.5 * k)
            p.lineWidth = max(1, 0.5 * k)
            p.stroke()

        case .slider(let value, let f):
            let r = R(f), t = R(BureauSettings.track(f))
            symbol("square.on.square.dashed", color: Self.grey, in: CGRect(x: r.minX, y: r.midY - 8 * k, width: 16 * k, height: 16 * k))
            symbol("square.fill.on.square.fill", color: Self.grey, in: CGRect(x: r.maxX - 16 * k, y: r.midY - 8 * k, width: 16 * k, height: 16 * k))
            DeskPalette.chosen.setFill()
            UIBezierPath(roundedRect: t, cornerRadius: t.height / 2).fill()
            let x = t.minX + t.width * value
            Self.blue.setFill()
            UIBezierPath(roundedRect: CGRect(x: t.minX, y: t.minY, width: x - t.minX, height: t.height), cornerRadius: t.height / 2).fill()
            let knob = CGRect(x: x - 11 * k, y: r.midY - 8 * k, width: 22 * k, height: 16 * k)
            let ctx = UIGraphicsGetCurrentContext()
            ctx?.saveGState()
            ctx?.setShadow(offset: CGSize(width: 0, height: 1 * k), blur: 3 * k, color: UIColor(white: 0, alpha: 0.25).cgColor)
            UIColor.white.setFill()
            UIBezierPath(roundedRect: knob, cornerRadius: knob.height / 2).fill()
            ctx?.restoreGState()
            let small: [NSAttributedString.Key: Any] = [.font: font(10.5, .regular), .foregroundColor: Self.grey]
            (DeskText.t("Clear") as NSString).draw(at: CGPoint(x: t.minX, y: r.maxY + 1 * k), withAttributes: small)
            let tinted = DeskText.t("Tinted") as NSString
            tinted.draw(at: CGPoint(x: t.maxX - tinted.size(withAttributes: small).width, y: r.maxY + 1 * k), withAttributes: small)

        case .tile(let id, let name, let selected, let f):
            let r = R(f)
            if let t = DeskTheme.thumbnail(id) {
                UIGraphicsGetCurrentContext()?.saveGState()
                UIBezierPath(roundedRect: r, cornerRadius: 8 * k).addClip()
                let s = max(r.width / t.size.width, r.height / t.size.height)
                let w = t.size.width * s, h = t.size.height * s
                t.draw(in: CGRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h))
                UIGraphicsGetCurrentContext()?.restoreGState()
            }
            if selected {
                Self.blue.setStroke()
                let ring = UIBezierPath(roundedRect: r.insetBy(dx: -2.5 * k, dy: -2.5 * k), cornerRadius: 10 * k)
                ring.lineWidth = 2.5 * k
                ring.stroke()
            }
            let para = NSMutableParagraphStyle()
            para.alignment = .center
            para.lineBreakMode = .byTruncatingTail
            (name as NSString).draw(in: CGRect(x: r.minX, y: r.maxY + 6 * k, width: r.width, height: 16 * k),
                                    withAttributes: [.font: font(11.5, selected ? .semibold : .regular), .foregroundColor: Self.ink,
                                                     .paragraphStyle: para])

        case .addTile(let text, let f):
            let r = R(f)
            Self.groupFill.setFill()
            UIBezierPath(roundedRect: r, cornerRadius: 8 * k).fill()
            symbol("photo.badge.plus", color: Self.grey, in: CGRect(x: r.midX - 13 * k, y: r.midY - 14 * k, width: 26 * k, height: 22 * k))
            let para = NSMutableParagraphStyle()
            para.alignment = .center
            (text as NSString).draw(in: CGRect(x: r.minX, y: r.maxY + 6 * k, width: r.width, height: 16 * k),
                                    withAttributes: [.font: font(11.5, .regular), .foregroundColor: Self.ink, .paragraphStyle: para])

        case .current(let id, let name, let note, let f):
            let r = R(f), pic = CGRect(x: r.minX + 12 * k, y: r.minY + 12 * k, width: (r.height - 24 * k) * 1.6, height: r.height - 24 * k)
            if let t = DeskTheme.thumbnail(id) {
                UIGraphicsGetCurrentContext()?.saveGState()
                UIBezierPath(roundedRect: pic, cornerRadius: 8 * k).addClip()
                let s = max(pic.width / t.size.width, pic.height / t.size.height)
                t.draw(in: CGRect(x: pic.midX - t.size.width * s / 2, y: pic.midY - t.size.height * s / 2,
                                  width: t.size.width * s, height: t.size.height * s))
                UIGraphicsGetCurrentContext()?.restoreGState()
            }
            (name as NSString).draw(at: CGPoint(x: pic.maxX + 16 * k, y: pic.minY + 4 * k),
                                    withAttributes: [.font: font(13, .semibold), .foregroundColor: Self.ink])
            if let note {
                (note as NSString).draw(at: CGPoint(x: pic.maxX + 16 * k, y: pic.minY + 24 * k),
                                        withAttributes: [.font: font(12, .regular), .foregroundColor: Self.grey])
            }

        case .plusMinus(let plus, let minus, let minusEnabled):
            let p = R(plus), m = R(minus)
            symbol("plus", color: Self.ink, in: p.insetBy(dx: 6 * k, dy: 5 * k))
            symbol("minus", color: minusEnabled ? Self.ink : Self.grey.withAlphaComponent(0.5), in: m.insetBy(dx: 6 * k, dy: 9 * k))
            Self.line.setFill()
            UIRectFill(CGRect(x: p.maxX + 0.5 * k, y: p.minY + 4 * k, width: max(1, 0.5 * k), height: p.height - 8 * k))

        case .footnote(let text, let f):
            (text as NSString).draw(with: R(f), options: [.usesLineFragmentOrigin],
                                    attributes: [.font: font(11.5, .regular), .foregroundColor: Self.grey], context: nil)
        }
    }

    /// The three appearance modes, drawn as little windows over a wallpaper: light, dark, half of each.
    private func drawMode(_ a: DeskTheme.Appearance, in r: CGRect, k: CGFloat) {
        let ctx = UIGraphicsGetCurrentContext()
        ctx?.saveGState()
        UIBezierPath(roundedRect: r, cornerRadius: 6 * k).addClip()
        let top = UIColor(red: 0.42, green: 0.62, blue: 0.86, alpha: 1), bottom = UIColor(red: 0.20, green: 0.30, blue: 0.62, alpha: 1)
        if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [top.cgColor, bottom.cgColor] as CFArray, locations: [0, 1]) {
            ctx?.drawLinearGradient(g, start: CGPoint(x: r.minX, y: r.minY), end: CGPoint(x: r.minX, y: r.maxY), options: [])
        }
        func window(_ light: Bool) {
            let w = CGRect(x: r.minX + r.width * 0.16, y: r.minY + r.height * 0.24, width: r.width * 0.68, height: r.height * 0.62)
            (light ? UIColor(white: 0.97, alpha: 1) : UIColor(white: 0.17, alpha: 1)).setFill()
            UIBezierPath(roundedRect: w, cornerRadius: 3 * k).fill()
            (light ? UIColor(white: 0.86, alpha: 1) : UIColor(white: 0.30, alpha: 1)).setFill()
            UIBezierPath(rect: CGRect(x: w.minX, y: w.minY, width: w.width * 0.3, height: w.height)).fill()
            for (i, c) in BureauLights.on.enumerated() {
                c.setFill()
                UIBezierPath(ovalIn: CGRect(x: w.minX + (3 + CGFloat(i) * 4) * k, y: w.minY + 3 * k, width: 2.6 * k, height: 2.6 * k)).fill()
            }
            Self.blue.setFill()
            UIBezierPath(roundedRect: CGRect(x: w.minX + w.width * 0.42, y: w.minY + w.height * 0.55, width: w.width * 0.4, height: 4 * k),
                         cornerRadius: 2 * k).fill()
        }
        switch a {
        case .light: window(true)
        case .dark: window(false)
        case .auto:
            ctx?.saveGState()
            UIRectClip(CGRect(x: r.minX, y: r.minY, width: r.width / 2, height: r.height))
            window(true)
            ctx?.restoreGState()
            UIRectClip(CGRect(x: r.midX, y: r.minY, width: r.width / 2, height: r.height))
            window(false)
        }
        ctx?.restoreGState()
    }

    private func symbol(_ name: String, color: UIColor, in r: CGRect) {
        let config = UIImage.SymbolConfiguration(pointSize: r.height, weight: .semibold)
        guard let image = UIImage(systemName: name, withConfiguration: config)?.withTintColor(color, renderingMode: .alwaysOriginal) else { return }
        let s = min(r.width / image.size.width, r.height / image.size.height)
        let w = image.size.width * s, h = image.size.height * s
        image.draw(in: CGRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h))
    }
}
