// SPDX-License-Identifier: GPL-2.0-or-later
import UIKit

/// The browser's window, drawn as Safari's on a Mac (BureauBrowser has its layout and state): the toolbar's capsules,
/// the address field, the tab bar, the page or the Start Page, the address field's suggestions and a page's sheet.
/// Its parts are UIKit views in the window's points (`k` of them per desk point); the desk gives the clicks to
/// BureauBrowser, and in touch mode the fingers on the page to the page itself.
final class BureauBrowserView: UIView {
    let browser: BureauBrowser
    var k: CGFloat = 1 {
        didSet { if k != oldValue { setNeedsLayout() } }
    }

    /// What the desk itself is scaled by (BureauUIView.fold).
    var fold: CGFloat = 1 {
        didSet { if fold != oldValue { setNeedsLayout() } }
    }

    private let sidebarCapsule = UIView(), navCapsule = UIView(), rightCapsule = UIView()
    private let sidebarIcon = UIImageView(), sidebarChevron = UIImageView()
    private let backIcon = UIImageView(), forwardIcon = UIImageView(), navLine = UIView()
    private let field = UIView(), fieldIcon = UIImageView(), fieldLabel = UILabel(), reloadIcon = UIImageView()
    private let progressBar = UIView(), selection = UIView(), caret = UIView()
    private let shareIcon = UIImageView(), dockIcon = UIImageView(), plusIcon = UIImageView(), overviewIcon = UIImageView()
    private let toolbarLine = UIView()
    /// A web app's title bar: a way back when there is one, and the page's title.
    private let appBack = UIImageView(), appTitle = UILabel()
    private let tabBar = UIView(), tabBarLine = UIView()
    private var tabViews: [TabView] = []
    private let contentHost = UIView()
    private let startView = UIView()
    private var startTiles: [UIView] = []
    private let panel = UIView()
    private var rowViews: [RowView] = []
    /// The logins offered under a sign-in's field.
    private let fillPanel = UIView()
    private var fillViews: [RowView] = []
    /// The files offered to a page that asked for one.
    private let choicePanel = UIView()
    private let choiceTitle = UILabel()
    private var choiceViews: [RowView] = []
    private let dim = UIView(), sheet = UIView(), sheetTitle = UILabel(), sheetMessage = UILabel(), sheetField = UILabel()
    private let okButton = UILabel(), cancelButton = UILabel()
    private let sideView = UIView(), sideLine = UIView()
    private var sideLabels: [UIView] = []
    private let findBar = UIView(), findField = UIView(), findText = UILabel(), findCount = UILabel(), findIcon = UIImageView()
    private let findPrev = UIImageView(), findNext = UIImageView(), findDone = UILabel(), findLine = UIView()
    private let overviewView = UIView()
    private var thumbViews: [UIView] = []
    private var blinkTimer: Timer?

    static let blue = UIColor(red: 0.0, green: 0.478, blue: 1.0, alpha: 1)

    init(browser: BureauBrowser) {
        self.browser = browser
        super.init(frame: .zero)
        clipsToBounds = true
        contentHost.clipsToBounds = true
        addSubview(contentHost)
        contentHost.addSubview(startView)
        contentHost.addSubview(overviewView)
        addSubview(sideView)
        sideView.addSubview(sideLine)
        addSubview(findBar)
        for v in [findLine, findField, findPrev, findNext, findDone] { findBar.addSubview(v) }
        for v in [findIcon, findText, findCount] { findField.addSubview(v) }
        findIcon.contentMode = .center
        findPrev.contentMode = .center
        findNext.contentMode = .center
        findField.clipsToBounds = true
        findDone.textAlignment = .center
        findDone.clipsToBounds = true
        findCount.textAlignment = .right
        addSubview(tabBar)
        tabBar.addSubview(tabBarLine)
        addSubview(toolbarLine)
        for v in [sidebarCapsule, navCapsule, rightCapsule, field] { addSubview(v) }
        appTitle.textAlignment = .center
        for v in [appBack, appTitle] as [UIView] {
            v.isHidden = browser.app == nil
            addSubview(v)
        }
        sidebarCapsule.addSubview(sidebarIcon)
        sidebarCapsule.addSubview(sidebarChevron)
        for v in [backIcon, forwardIcon, navLine] { navCapsule.addSubview(v) }
        for v in [shareIcon, dockIcon, plusIcon, overviewIcon] { rightCapsule.addSubview(v) }
        for v in [progressBar, selection, fieldIcon, fieldLabel, caret, reloadIcon] { field.addSubview(v) }
        // Symbols at their own size, centred in their place, as a toolbar's.
        for v in [sidebarIcon, sidebarChevron, backIcon, forwardIcon, shareIcon, dockIcon, plusIcon, overviewIcon, fieldIcon, reloadIcon, appBack] {
            v.contentMode = .center
        }
        NotificationCenter.default.addObserver(self, selector: #selector(iconsArrived), name: BureauBrowserStore.iconsChanged, object: nil)
        field.clipsToBounds = true
        panel.isHidden = true
        addSubview(panel)
        fillPanel.isHidden = true
        addSubview(fillPanel)
        choicePanel.isHidden = true
        choicePanel.addSubview(choiceTitle)
        addSubview(choicePanel)
        dim.isHidden = true
        addSubview(dim)
        sheet.isHidden = true
        addSubview(sheet)
        for v in [sheetTitle, sheetMessage, sheetField, cancelButton, okButton] { sheet.addSubview(v) }
        sheetMessage.numberOfLines = 0
        for b in [okButton, cancelButton] {
            b.textAlignment = .center
            b.clipsToBounds = true
        }
        // The address field's caret blinks while it is typed into, as a text field's.
        blinkTimer = Timer.scheduledTimer(withTimeInterval: 0.53, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.browser.editing, !self.browser.allSelected else { return }
                self.caret.isHidden.toggle()
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { blinkTimer?.invalidate() }

    /// A site's icon came: the tabs and the Start Page show it.
    @objc private func iconsArrived() { setNeedsLayout() }

    override func layoutSubviews() {
        super.layoutSubviews()
        refresh()
    }

    /// The screen's own pixels per point: 1 on an external display.
    private var shownScale: CGFloat { max(window?.windowScene?.screen.scale ?? traitCollection.displayScale, 1) }

    /// On whole pixels, as the desk's own (BureauUIView.rect).
    private func R(_ r: CGRect) -> CGRect {
        let s = shownScale * fold
        func snap(_ v: CGFloat) -> CGFloat { (v * k * s).rounded() / s }
        return CGRect(x: snap(r.minX), y: snap(r.minY), width: snap(r.maxX) - snap(r.minX), height: snap(r.maxY) - snap(r.minY))
    }

    private static func symbol(_ name: String, _ size: CGFloat, _ weight: UIImage.SymbolWeight = .regular) -> UIImage? {
        UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: weight))
    }

    private var dark: Bool { DeskPalette.dark }
    private var ink: UIColor { DeskPalette.ink }
    private var grey: UIColor { DeskPalette.grey }

    private func styleCapsule(_ v: UIView, _ r: CGRect) {
        v.frame = R(r)
        v.layer.cornerRadius = v.bounds.height / 2
        v.layer.cornerCurve = .continuous
        v.backgroundColor = DeskPalette.capsule
        v.layer.borderWidth = max(0.5, 0.5 * k)
        v.layer.borderColor = DeskPalette.capsuleRim.cgColor
        v.layer.shadowColor = UIColor.black.cgColor
        v.layer.shadowOpacity = dark ? 0 : 0.08
        v.layer.shadowRadius = 2 * k
        v.layer.shadowOffset = CGSize(width: 0, height: 0.5 * k)
    }

    private func place(_ icon: UIImageView, _ name: String, in r: CGRect, size: CGFloat, color: UIColor, weight: UIImage.SymbolWeight = .regular) {
        icon.image = Self.symbol(name, size * k, weight)
        icon.tintColor = color
        icon.frame = r
    }

    func refresh() {
        guard bounds.width > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let b = browser
        b.k = k
        b.size = CGSize(width: bounds.width / k, height: bounds.height / k)
        let l = b.layout(b.size)
        backgroundColor = DeskPalette.window
        let tab = b.current
        if b.app != nil { layoutAppBar(l, tab) } else { layoutToolbar(l, tab) }
        layoutTabs(l)
        layoutPage(l, tab)
        layoutOverview(l)
        layoutSide(l)
        layoutFind(l)
        layoutPanel(l)
        layoutFill(l)
        layoutChoice(l)
        layoutSheet(l)
    }

    /// A web app's title bar takes the page's own colour, as Safari's web apps do on a Mac.
    private func layoutAppBar(_ l: BureauBrowser.Layout, _ tab: BureauBrowser.Tab?) {
        for v in [sidebarCapsule, navCapsule, rightCapsule, field, toolbarLine] { v.isHidden = true }
        let color = (tab?.webView?.themeColor ?? tab?.webView?.underPageBackgroundColor ?? DeskPalette.window).resolvedColor(with: traitCollection)
        backgroundColor = color
        var r: CGFloat = 0, g: CGFloat = 0, bl: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &bl, alpha: &a)
        let words = 0.299 * r + 0.587 * g + 0.114 * bl > 0.55 ? UIColor(white: 0.15, alpha: 1) : UIColor(white: 0.92, alpha: 1)
        appBack.isHidden = l.back.isEmpty
        if !l.back.isEmpty { place(appBack, "chevron.left", in: R(l.back), size: 12.5, color: words.withAlphaComponent(0.75), weight: .semibold) }
        appTitle.text = (tab?.title).flatMap { $0.isEmpty ? nil : $0 } ?? browser.app?.name
        appTitle.textColor = words.withAlphaComponent(0.85)
        appTitle.font = .systemFont(ofSize: 13 * k, weight: .semibold)
        appTitle.frame = CGRect(x: 104 * k, y: 0, width: max(bounds.width - 208 * k, 0), height: browser.barHeight * k)
    }

    private func layoutToolbar(_ l: BureauBrowser.Layout, _ tab: BureauBrowser.Tab?) {
        // The toolbar's capsules.
        styleCapsule(sidebarCapsule, l.sidebar)
        let sb = sidebarCapsule.bounds
        place(sidebarIcon, "sidebar.left", in: CGRect(x: 7 * k, y: 0, width: 24 * k, height: sb.height), size: 15, color: ink.withAlphaComponent(0.78), weight: .medium)
        place(sidebarChevron, "chevron.down", in: CGRect(x: 32 * k, y: 0, width: 12 * k, height: sb.height), size: 8, color: ink.withAlphaComponent(0.55), weight: .bold)
        styleCapsule(navCapsule, l.leftGroup)
        let nb = navCapsule.bounds, half = nb.width / 2
        let web = tab?.webView
        place(backIcon, "chevron.left", in: CGRect(x: 0, y: 0, width: half, height: nb.height), size: 16,
              color: ink.withAlphaComponent(web?.canGoBack == true ? 0.78 : 0.25), weight: .medium)
        place(forwardIcon, "chevron.right", in: CGRect(x: half, y: 0, width: half, height: nb.height), size: 16,
              color: ink.withAlphaComponent(web?.canGoForward == true ? 0.78 : 0.25), weight: .medium)
        navLine.frame = CGRect(x: half - 0.25 * k, y: nb.height * 0.28, width: max(0.5, 0.5 * k), height: nb.height * 0.44)
        navLine.backgroundColor = ink.withAlphaComponent(0.12)
        styleCapsule(rightCapsule, l.rightGroup)
        let rb = rightCapsule.bounds, cell = 34 * k
        place(shareIcon, "square.and.arrow.up", in: CGRect(x: 4 * k, y: -1 * k, width: cell, height: rb.height), size: 15,
              color: ink.withAlphaComponent(tab?.url == nil ? 0.25 : 0.78), weight: .medium)
        let inDock = BureauWebApps.shared.app(for: tab?.url) != nil
        place(dockIcon, inDock ? "dock.arrow.up.rectangle" : "dock.arrow.down.rectangle",
              in: CGRect(x: 4 * k + cell, y: 0, width: cell, height: rb.height), size: 14,
              color: ink.withAlphaComponent(tab?.url == nil ? 0.25 : 0.78), weight: .medium)
        place(plusIcon, "plus", in: CGRect(x: 4 * k + 2 * cell, y: 0, width: cell, height: rb.height), size: 15,
              color: ink.withAlphaComponent(0.78), weight: .medium)
        place(overviewIcon, "square.on.square", in: CGRect(x: 4 * k + 3 * cell, y: 0, width: cell, height: rb.height), size: 14,
              color: ink.withAlphaComponent(0.78), weight: .medium)
        layoutField(l, tab)
        toolbarLine.frame = CGRect(x: 0, y: BureauBrowser.toolbarHeight * k - max(0.5, 0.5 * k), width: bounds.width, height: max(0.5, 0.5 * k))
        toolbarLine.backgroundColor = DeskPalette.titleLine
        toolbarLine.isHidden = l.tabBar != nil
    }

    /// The page, or the Start Page.
    private func layoutPage(_ l: BureauBrowser.Layout, _ tab: BureauBrowser.Tab?) {
        let b = browser
        contentHost.frame = R(l.content)
        let start = tab?.start ?? true
        for v in contentHost.subviews where v is BureauWebView && v !== tab?.webView { v.removeFromSuperview() }
        if let web = tab?.webView, !start, !b.overview {
            if web.superview !== contentHost { contentHost.addSubview(web) }
            // A 1x display: twice the pixels, scaled down.
            b.fold = fold
            b.sharp = shownScale < 2 && fold > 1 && web.sharpen(max(2, (fold * b.zoom).rounded(.up)))
            let h = contentHost.bounds, z = b.pageScale
            web.transform = .identity
            web.bounds = CGRect(x: 0, y: 0, width: (h.width / z).rounded(), height: (h.height / z).rounded())
            web.center = CGPoint(x: h.midX, y: h.midY)
            web.transform = z == 1 ? .identity : CGAffineTransform(scaleX: h.width / max(web.bounds.width, 1), y: h.height / max(web.bounds.height, 1))
        } else {
            tab?.webView?.removeFromSuperview()
        }
        startView.isHidden = !start || b.overview
        if start && !b.overview { layoutStart(l) }
    }

    private func layoutField(_ l: BureauBrowser.Layout, _ tab: BureauBrowser.Tab?) {
        let b = browser
        field.frame = R(l.field)
        field.layer.cornerRadius = field.bounds.height / 2
        field.layer.cornerCurve = .continuous
        let fb = field.bounds
        if b.editing {
            field.backgroundColor = dark ? UIColor(white: 0.12, alpha: 1) : .white
            field.layer.borderWidth = 2.5 * k
            field.layer.borderColor = Self.blue.withAlphaComponent(0.55).cgColor
        } else if b.isPrivate {
            field.backgroundColor = UIColor(white: 0.24, alpha: 1)
            field.layer.borderWidth = 0
        } else {
            field.backgroundColor = dark ? UIColor(white: 1, alpha: 0.07) : UIColor(white: 0, alpha: 0.045)
            field.layer.borderWidth = 0
        }
        let font = UIFont.systemFont(ofSize: 13 * k)
        fieldLabel.font = font
        if b.editing {
            fieldIcon.isHidden = false
            place(fieldIcon, "magnifyingglass", in: CGRect(x: 8 * k, y: 0, width: 18 * k, height: fb.height), size: 12, color: grey)
            fieldLabel.text = b.text
            fieldLabel.textColor = b.allSelected ? (dark ? .white : ink) : ink
            fieldLabel.textAlignment = .left
            let textW = (b.text as NSString).size(withAttributes: [.font: font]).width
            let x0 = 30 * k, room = fb.width - x0 - 12 * k
            // The end of a long address stays in view while it is typed.
            let shift = max(0, textW - room)
            fieldLabel.frame = CGRect(x: x0 - shift, y: 0, width: textW + 4 * k, height: fb.height)
            selection.isHidden = !b.allSelected || b.text.isEmpty
            selection.frame = CGRect(x: x0 - shift - 1 * k, y: fb.height * 0.2, width: min(textW, room + shift) + 2 * k, height: fb.height * 0.6)
            selection.backgroundColor = Self.blue.withAlphaComponent(dark ? 0.55 : 0.28)
            selection.layer.cornerRadius = 2 * k
            caret.backgroundColor = Self.blue
            caret.frame = CGRect(x: min(x0 - shift + textW + 1 * k, fb.width - 10 * k), y: fb.height * 0.22, width: max(1.5, 1.5 * k), height: fb.height * 0.56)
            caret.isHidden = b.allSelected
            reloadIcon.isHidden = true
            progressBar.isHidden = true
            if b.text.isEmpty {
                fieldLabel.text = DeskText.t(b.isPrivate ? "browser.private" : "browser.search")
                fieldLabel.textColor = grey
                fieldLabel.frame = CGRect(x: x0 + 2 * k, y: 0, width: room, height: fb.height)
            }
            return
        }
        selection.isHidden = true
        caret.isHidden = true
        fieldLabel.textAlignment = .center
        if let url = tab?.url, tab?.start == false {
            var host = url.host ?? url.absoluteString
            if host.hasPrefix("www.") { host.removeFirst(4) }
            fieldLabel.text = host
            fieldLabel.textColor = b.isPrivate ? .white : ink
            fieldIcon.isHidden = false
            let secure = url.scheme == "https"
            place(fieldIcon, secure ? "text.page" : "exclamationmark.triangle", in: CGRect(x: 8 * k, y: 0, width: 18 * k, height: fb.height),
                  size: 12, color: secure ? grey : UIColor.systemOrange)
            if fieldIcon.image == nil { fieldIcon.image = Self.symbol("doc.plaintext", 12 * k) }
            reloadIcon.isHidden = false
            place(reloadIcon, tab?.loading == true ? "xmark" : "arrow.clockwise", in: R(l.reload).offsetBy(dx: -field.frame.minX, dy: -field.frame.minY),
                  size: 12, color: grey, weight: .medium)
        } else {
            fieldLabel.text = b.isPrivate ? DeskText.t("browser.private") : DeskText.t("browser.search")
            fieldLabel.textColor = b.isPrivate ? UIColor(white: 1, alpha: 0.7) : grey
            fieldIcon.isHidden = false
            place(fieldIcon, b.isPrivate ? "hand.raised.fill" : "magnifyingglass", in: CGRect(x: 8 * k, y: 0, width: 18 * k, height: fb.height), size: 12, color: grey)
            reloadIcon.isHidden = true
        }
        fieldLabel.frame = CGRect(x: 30 * k, y: 0, width: fb.width - 60 * k, height: fb.height)
        let loading = tab?.loading == true && tab?.start == false
        progressBar.isHidden = !loading
        progressBar.backgroundColor = Self.blue
        progressBar.frame = CGRect(x: 0, y: fb.height - 2.5 * k, width: fb.width * CGFloat(max(tab?.progress ?? 0, 0.06)), height: 2.5 * k)
    }

    private func layoutTabs(_ l: BureauBrowser.Layout) {
        guard let bar = l.tabBar else {
            tabBar.isHidden = true
            return
        }
        tabBar.isHidden = false
        tabBar.frame = R(bar)
        tabBar.backgroundColor = dark ? UIColor(white: 0.12, alpha: 1) : UIColor(red: 0.925, green: 0.929, blue: 0.937, alpha: 1)
        tabBarLine.frame = CGRect(x: 0, y: tabBar.bounds.height - max(0.5, 0.5 * k), width: tabBar.bounds.width, height: max(0.5, 0.5 * k))
        tabBarLine.backgroundColor = DeskPalette.titleLine
        while tabViews.count < l.tabs.count {
            let v = TabView()
            tabBar.addSubview(v)
            tabViews.append(v)
        }
        while tabViews.count > l.tabs.count { tabViews.removeLast().removeFromSuperview() }
        for (i, v) in tabViews.enumerated() {
            let t = browser.tabs[i]
            var f = R(l.tabs[i])
            f.origin.y -= tabBar.frame.minY
            v.frame = f
            let title = t.start ? DeskText.t("Start Page") : (t.title.isEmpty ? (t.url?.host ?? DeskText.t("Untitled")) : t.title)
            v.set(title: title, icon: BureauBrowserStore.shared.icon(for: t.url), active: i == browser.active,
                  separator: i > 0 && i != browser.active && i - 1 != browser.active, k: k)
        }
    }

    private func layoutStart(_ l: BureauBrowser.Layout) {
        startView.frame = contentHost.bounds
        startView.backgroundColor = dark ? UIColor(white: 0.14, alpha: 1) : UIColor(red: 0.965, green: 0.965, blue: 0.972, alpha: 1)
        startTiles.forEach { $0.removeFromSuperview() }
        startTiles = []
        let origin = l.content.origin
        func local(_ r: CGRect) -> CGRect { R(r.offsetBy(dx: -origin.x, dy: -origin.y)) }
        func heading(_ text: String, _ r: CGRect?) {
            guard let r else { return }
            let label = UILabel()
            label.text = text
            label.font = .systemFont(ofSize: 17 * k, weight: .bold)
            label.textColor = ink
            label.frame = local(r)
            startView.addSubview(label)
            startTiles.append(label)
        }
        heading(DeskText.t("Favorites"), l.favoritesTitle)
        let favs = BureauBrowserStore.shared.favorites
        for (i, r) in l.favorites.enumerated() where i < favs.count {
            let tile = TileView(title: favs[i].title, url: favs[i].url, k: k)
            tile.frame = local(r)
            startView.addSubview(tile)
            startTiles.append(tile)
        }
        heading(DeskText.t("Frequently Visited"), l.frequentTitle)
        let freq = BureauBrowserStore.shared.frequent(limit: 99)
        for (i, r) in l.frequent.enumerated() where i < freq.count {
            let tile = TileView(title: freq[i].title.isEmpty ? (freq[i].url.host ?? "") : freq[i].title, url: freq[i].url, k: k)
            tile.frame = local(r)
            startView.addSubview(tile)
            startTiles.append(tile)
        }
    }

    /// A panel over the page.
    private func float(_ panel: UIView, _ p: CGRect) {
        panel.isHidden = false
        bringSubviewToFront(panel)
        panel.frame = R(p)
        panel.backgroundColor = dark ? UIColor(white: 0.18, alpha: 1) : .white
        panel.layer.cornerRadius = 12 * k
        panel.layer.cornerCurve = .continuous
        panel.layer.borderWidth = max(0.5, 0.5 * k)
        panel.layer.borderColor = (dark ? UIColor(white: 1, alpha: 0.12) : UIColor(white: 0, alpha: 0.12)).cgColor
        panel.layer.shadowColor = UIColor.black.cgColor
        panel.layer.shadowOpacity = 0.22
        panel.layer.shadowRadius = 18 * k
        panel.layer.shadowOffset = CGSize(width: 0, height: 8 * k)
    }

    /// The logins kept for the page's site, with a key each, as Safari offers them.
    private func layoutFill(_ l: BureauBrowser.Layout) {
        guard let p = l.fill, let f = browser.fill else {
            fillPanel.isHidden = true
            return
        }
        float(fillPanel, p)
        while fillViews.count < l.fillRows.count {
            let r = RowView()
            fillPanel.addSubview(r)
            fillViews.append(r)
        }
        while fillViews.count > l.fillRows.count { fillViews.removeLast().removeFromSuperview() }
        for (i, rv) in fillViews.enumerated() {
            rv.frame = R(l.fillRows[i].offsetBy(dx: -p.minX, dy: -p.minY))
            let e = f.logins[i]
            rv.set(symbol: f.code ? "number" : "key.fill", title: e.user.isEmpty ? e.title : e.user, detail: e.hosts.first ?? "",
                   highlighted: false, k: k)
        }
    }

    /// Downloads' newest files, the iPhone's photos and files, and a way out.
    private func layoutChoice(_ l: BureauBrowser.Layout) {
        guard let p = l.choice, let c = browser.choice else {
            choicePanel.isHidden = true
            return
        }
        float(choicePanel, p)
        choiceTitle.text = DeskText.t("Choose a File")
        choiceTitle.font = .systemFont(ofSize: 13 * k, weight: .bold)
        choiceTitle.textColor = ink
        choiceTitle.frame = R(l.choiceTitle.offsetBy(dx: -p.minX, dy: -p.minY))
        while choiceViews.count < l.choiceRows.count {
            let r = RowView()
            choicePanel.addSubview(r)
            choiceViews.append(r)
        }
        while choiceViews.count > l.choiceRows.count { choiceViews.removeLast().removeFromSuperview() }
        for (i, rv) in choiceViews.enumerated() {
            rv.frame = R(l.choiceRows[i].offsetBy(dx: -p.minX, dy: -p.minY))
            switch c.rows[i] {
            case .file(let f): rv.set(symbol: "doc", title: f.name, detail: DeskText.t("Downloads"), highlighted: false, k: k)
            case .photos: rv.set(symbol: "photo.on.rectangle", title: DeskText.t("iPhone’s Photos…"), detail: "", highlighted: false, k: k)
            case .files: rv.set(symbol: "folder", title: DeskText.t("iPhone’s Files…"), detail: "", highlighted: false, k: k)
            case .cancel: rv.set(symbol: "xmark", title: DeskText.t("Cancel"), detail: "", highlighted: false, k: k)
            }
        }
    }

    private func layoutPanel(_ l: BureauBrowser.Layout) {
        guard let p = l.panel else {
            panel.isHidden = true
            return
        }
        float(panel, p)
        while rowViews.count < l.rows.count {
            let r = RowView()
            panel.addSubview(r)
            rowViews.append(r)
        }
        while rowViews.count > l.rows.count { rowViews.removeLast().removeFromSuperview() }
        for (i, rv) in rowViews.enumerated() {
            rv.frame = R(l.rows[i].offsetBy(dx: -p.minX, dy: -p.minY))
            let s = browser.suggestions[i]
            let symbol = s.kind == .search ? "magnifyingglass" : s.kind == .site ? "globe" : "clock"
            rv.set(symbol: symbol, title: s.title, detail: s.detail, highlighted: i == browser.highlighted, k: k)
        }
    }

    private func layoutSheet(_ l: BureauBrowser.Layout) {
        guard let d = browser.dialog, let s = l.sheet else {
            dim.isHidden = true
            sheet.isHidden = true
            return
        }
        dim.isHidden = false
        sheet.isHidden = false
        bringSubviewToFront(dim)
        bringSubviewToFront(sheet)
        dim.frame = R(l.content)
        dim.backgroundColor = UIColor(white: 0, alpha: 0.18)
        sheet.frame = R(s)
        sheet.backgroundColor = dark ? UIColor(white: 0.2, alpha: 1) : .white
        sheet.layer.cornerRadius = 14 * k
        sheet.layer.cornerCurve = .continuous
        sheet.layer.shadowColor = UIColor.black.cgColor
        sheet.layer.shadowOpacity = 0.3
        sheet.layer.shadowRadius = 24 * k
        sheet.layer.shadowOffset = CGSize(width: 0, height: 10 * k)
        let w = sheet.bounds.width
        sheetTitle.text = d.host.isEmpty ? "" : d.host
        sheetTitle.font = .systemFont(ofSize: 13 * k, weight: .bold)
        sheetTitle.textColor = ink
        sheetTitle.frame = CGRect(x: 20 * k, y: 18 * k, width: w - 40 * k, height: 18 * k)
        sheetMessage.text = d.message
        sheetMessage.font = .systemFont(ofSize: 13 * k)
        sheetMessage.textColor = ink
        let msgBottom = (l.sheetField ?? l.ok ?? s).minY - s.minY - 12
        sheetMessage.frame = CGRect(x: 20 * k, y: 42 * k, width: w - 40 * k, height: max(msgBottom - 42, 18) * k)
        sheetField.isHidden = d.kind != .prompt
        if let f = l.sheetField {
            sheetField.frame = R(f.offsetBy(dx: -s.minX, dy: -s.minY))
            sheetField.text = "  " + d.text
            sheetField.font = .systemFont(ofSize: 13 * k)
            sheetField.textColor = ink
            sheetField.layer.borderWidth = 2 * k
            sheetField.layer.borderColor = Self.blue.withAlphaComponent(0.5).cgColor
            sheetField.layer.cornerRadius = 6 * k
        }
        if let ok = l.ok {
            okButton.frame = R(ok.offsetBy(dx: -s.minX, dy: -s.minY))
            okButton.text = DeskText.t(d.ok)
            okButton.font = .systemFont(ofSize: 13 * k, weight: .medium)
            okButton.textColor = .white
            okButton.backgroundColor = Self.blue
            okButton.layer.cornerRadius = okButton.bounds.height / 2
        }
        cancelButton.isHidden = l.cancel == nil
        if let c = l.cancel {
            cancelButton.frame = R(c.offsetBy(dx: -s.minX, dy: -s.minY))
            cancelButton.text = DeskText.t(d.cancel)
            cancelButton.font = .systemFont(ofSize: 13 * k, weight: .medium)
            cancelButton.textColor = ink
            cancelButton.backgroundColor = dark ? UIColor(white: 1, alpha: 0.12) : UIColor(white: 0, alpha: 0.07)
            cancelButton.layer.cornerRadius = cancelButton.bounds.height / 2
        }
    }

    /// The sidebar: Favorites, then the pages visited last, as Safari's sidebar lists bookmarks.
    private func layoutSide(_ l: BureauBrowser.Layout) {
        guard let side = l.side else {
            sideView.isHidden = true
            return
        }
        sideView.isHidden = false
        sideView.frame = R(side)
        sideView.backgroundColor = dark ? UIColor(white: 0.17, alpha: 1) : UIColor(red: 0.937, green: 0.937, blue: 0.945, alpha: 1)
        sideLine.frame = CGRect(x: sideView.bounds.width - max(0.5, 0.5 * k), y: 0, width: max(0.5, 0.5 * k), height: sideView.bounds.height)
        sideLine.backgroundColor = DeskPalette.titleLine
        sideLabels.forEach { $0.removeFromSuperview() }
        sideLabels = []
        func local(_ r: CGRect) -> CGRect { R(r.offsetBy(dx: -side.minX, dy: -side.minY)) }
        let titles = [DeskText.t("Favorites"), DeskText.t("browser.history")]
        for (i, r) in l.sideTitles.enumerated() {
            let t = UILabel(frame: local(r))
            t.text = titles[safe: i]
            t.font = .systemFont(ofSize: 11 * k, weight: .bold)
            t.textColor = grey
            sideView.addSubview(t)
            sideLabels.append(t)
        }
        let items = browser.sidebarItems
        let rows: [(String, URL)] = items.favorites.map { ($0.title, $0.url) }
            + items.recent.map { ($0.title.isEmpty ? ($0.url.host ?? $0.url.absoluteString) : $0.title, $0.url) }
        for (i, r) in l.sideRows.enumerated() where i < rows.count {
            let row = UIView(frame: local(r))
            let icon = UIImageView(frame: CGRect(x: 8 * k, y: (row.bounds.height - 16 * k) / 2, width: 16 * k, height: 16 * k))
            icon.image = BureauBrowserStore.shared.icon(for: rows[i].1)
                ?? UIImage(systemName: i < items.favorites.count ? "star" : "clock",
                           withConfiguration: UIImage.SymbolConfiguration(pointSize: 11 * k))
            icon.tintColor = grey
            icon.contentMode = icon.image?.isSymbolImage == true ? .center : .scaleAspectFit
            icon.layer.cornerRadius = 3 * k
            icon.clipsToBounds = true
            let label = UILabel(frame: CGRect(x: 32 * k, y: 0, width: row.bounds.width - 40 * k, height: row.bounds.height))
            label.text = rows[i].0
            label.font = .systemFont(ofSize: 13 * k)
            label.textColor = ink
            label.lineBreakMode = .byTruncatingTail
            row.addSubview(icon)
            row.addSubview(label)
            sideView.addSubview(row)
            sideLabels.append(row)
        }
    }

    /// Find in the page: the bar under the toolbar, its field, how many times the page has the text, previous and next.
    private func layoutFind(_ l: BureauBrowser.Layout) {
        guard let bar = l.findBar else {
            findBar.isHidden = true
            return
        }
        findBar.isHidden = false
        findBar.frame = R(bar)
        findBar.backgroundColor = dark ? UIColor(white: 0.19, alpha: 1) : UIColor(red: 0.957, green: 0.957, blue: 0.961, alpha: 1)
        findLine.frame = CGRect(x: 0, y: findBar.bounds.height - max(0.5, 0.5 * k), width: findBar.bounds.width, height: max(0.5, 0.5 * k))
        findLine.backgroundColor = DeskPalette.titleLine
        func local(_ r: CGRect) -> CGRect { R(r.offsetBy(dx: -bar.minX, dy: -bar.minY)) }
        findField.frame = local(l.findField)
        findField.backgroundColor = dark ? UIColor(white: 0.12, alpha: 1) : .white
        findField.layer.cornerRadius = 7 * k
        findField.layer.borderWidth = 2 * k
        findField.layer.borderColor = Self.blue.withAlphaComponent(0.5).cgColor
        let fb = findField.bounds
        findIcon.image = Self.symbol("magnifyingglass", 11 * k)
        findIcon.tintColor = grey
        findIcon.frame = CGRect(x: 4 * k, y: 0, width: 20 * k, height: fb.height)
        findText.text = browser.findText
        findText.font = .systemFont(ofSize: 13 * k)
        findText.textColor = ink
        findText.frame = CGRect(x: 26 * k, y: 0, width: fb.width - 100 * k, height: fb.height)
        findCount.font = .systemFont(ofSize: 11.5 * k)
        findCount.textColor = grey
        findCount.text = browser.findText.isEmpty ? "" : DeskText.t("browser.matches")
            .replacingOccurrences(of: "%1", with: "\(browser.findIndex)").replacingOccurrences(of: "%2", with: "\(browser.findCount)")
        findCount.frame = CGRect(x: fb.width - 78 * k, y: 0, width: 70 * k, height: fb.height)
        findPrev.image = Self.symbol("chevron.left", 12 * k, .semibold)
        findNext.image = Self.symbol("chevron.right", 12 * k, .semibold)
        findPrev.tintColor = ink.withAlphaComponent(0.7)
        findNext.tintColor = ink.withAlphaComponent(0.7)
        findPrev.frame = local(l.findPrev)
        findNext.frame = local(l.findNext)
        findDone.frame = local(l.findDone)
        findDone.text = DeskText.t("Done")
        findDone.font = .systemFont(ofSize: 13 * k, weight: .medium)
        findDone.textColor = ink
        findDone.backgroundColor = dark ? UIColor(white: 1, alpha: 0.12) : .white
        findDone.layer.cornerRadius = findDone.bounds.height / 2
        findDone.layer.borderWidth = max(0.5, 0.5 * k)
        findDone.layer.borderColor = UIColor(white: 0, alpha: 0.1).cgColor
    }

    /// The tabs' overview: a picture of each tab with its title, the one shown outlined in blue.
    private func layoutOverview(_ l: BureauBrowser.Layout) {
        guard browser.overview else {
            overviewView.isHidden = true
            return
        }
        overviewView.isHidden = false
        overviewView.frame = contentHost.bounds
        overviewView.backgroundColor = dark ? UIColor(white: 0.12, alpha: 1) : UIColor(red: 0.925, green: 0.929, blue: 0.937, alpha: 1)
        contentHost.bringSubviewToFront(overviewView)
        thumbViews.forEach { $0.removeFromSuperview() }
        thumbViews = []
        let origin = l.content.origin
        func local(_ r: CGRect) -> CGRect { R(r.offsetBy(dx: -origin.x, dy: -origin.y)) }
        for (i, r) in l.thumbs.enumerated() where i < browser.tabs.count {
            let t = browser.tabs[i]
            let box = UIView(frame: local(r))
            box.backgroundColor = .white
            box.layer.cornerRadius = 10 * k
            box.layer.cornerCurve = .continuous
            box.layer.borderWidth = i == browser.active ? 3 * k : max(0.5, 0.5 * k)
            box.layer.borderColor = (i == browser.active ? Self.blue : UIColor(white: 0, alpha: 0.15)).cgColor
            box.layer.shadowColor = UIColor.black.cgColor
            box.layer.shadowOpacity = 0.15
            box.layer.shadowRadius = 8 * k
            box.layer.shadowOffset = CGSize(width: 0, height: 3 * k)
            let pic = UIImageView(frame: box.bounds.insetBy(dx: box.layer.borderWidth, dy: box.layer.borderWidth))
            pic.contentMode = .scaleAspectFill
            pic.layer.cornerRadius = 8 * k
            pic.clipsToBounds = true
            pic.image = t.start ? nil : t.thumbnail
            pic.backgroundColor = UIColor(red: 0.965, green: 0.965, blue: 0.972, alpha: 1)
            box.addSubview(pic)
            let title = UILabel(frame: CGRect(x: box.frame.minX, y: box.frame.maxY + 6 * k, width: box.frame.width, height: 18 * k))
            title.text = t.start ? DeskText.t("Start Page") : (t.title.isEmpty ? (t.url?.host ?? DeskText.t("Untitled")) : t.title)
            title.font = .systemFont(ofSize: 12 * k, weight: .medium)
            title.textColor = ink
            title.textAlignment = .center
            title.lineBreakMode = .byTruncatingTail
            let close = UIImageView(frame: local(l.thumbCloses[i]))
            close.image = Self.symbol("xmark.circle.fill", 15 * k)
            close.tintColor = UIColor(white: 0.35, alpha: 1)
            close.backgroundColor = .white
            close.layer.cornerRadius = close.bounds.width / 2
            close.contentMode = .center
            for v in [box, title, close] {
                overviewView.addSubview(v)
                thumbViews.append(v)
            }
        }
    }

    /// A tab of the tab bar: the one shown raised and with its close button, the others flat with a line between.
    private final class TabView: UIView {
        private let icon = UIImageView(), label = UILabel(), close = UIImageView(), line = UIView()

        override init(frame: CGRect) {
            super.init(frame: frame)
            icon.contentMode = .scaleAspectFit
            icon.clipsToBounds = true
            close.contentMode = .scaleAspectFit
            for v in [line, icon, label, close] { addSubview(v) }
        }

        required init?(coder: NSCoder) { fatalError() }

        func set(title: String, icon image: UIImage?, active: Bool, separator: Bool, k: CGFloat) {
            let dark = DeskPalette.dark, h = bounds.height
            backgroundColor = active ? (dark ? UIColor(white: 0.26, alpha: 1) : .white) : .clear
            layer.cornerRadius = 8 * k
            layer.cornerCurve = .continuous
            layer.shadowColor = UIColor.black.cgColor
            layer.shadowOpacity = active && !dark ? 0.12 : 0
            layer.shadowRadius = 1.5 * k
            layer.shadowOffset = CGSize(width: 0, height: 0.5 * k)
            label.text = title
            label.font = .systemFont(ofSize: 12 * k, weight: active ? .medium : .regular)
            label.textColor = active ? DeskPalette.ink : DeskPalette.grey
            label.lineBreakMode = .byTruncatingTail
            let titleW = min((title as NSString).size(withAttributes: [.font: label.font as Any]).width, bounds.width - 64 * k)
            let iconS = 16 * k, total = iconS + 6 * k + max(titleW, 0)
            let x0 = max((bounds.width - total) / 2, 28 * k)
            icon.image = image ?? UIImage(systemName: "globe", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11 * k))
            icon.tintColor = DeskPalette.grey
            icon.layer.cornerRadius = 3 * k
            icon.frame = CGRect(x: x0, y: (h - iconS) / 2, width: iconS, height: iconS)
            label.frame = CGRect(x: icon.frame.maxX + 6 * k, y: 0, width: max(titleW, 0) + 2 * k, height: h)
            close.isHidden = !active
            close.contentMode = .center
            close.image = UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 9 * k, weight: .semibold))
            close.tintColor = DeskPalette.grey
            close.frame = CGRect(x: 8 * k, y: (h - 12 * k) / 2, width: 12 * k, height: 12 * k)
            line.isHidden = !separator
            line.backgroundColor = DeskPalette.ink.withAlphaComponent(0.13)
            line.frame = CGRect(x: -1.5 * k, y: h * 0.25, width: max(0.5, 0.5 * k), height: h * 0.5)
        }
    }

    /// A Favorites or Frequently Visited tile: the site's icon (a letter on a colour without one) and its name.
    private final class TileView: UIView {
        init(title: String, url: URL, k: CGFloat) {
            super.init(frame: .zero)
            let box = UIView(), label = UILabel()
            addSubview(box)
            addSubview(label)
            let s = 64 * k
            box.frame = CGRect(x: (BureauBrowser.tile.width * k - s) / 2, y: 0, width: s, height: s)
            box.layer.cornerRadius = 14 * k
            box.layer.cornerCurve = .continuous
            box.clipsToBounds = true
            if let image = BureauBrowserStore.shared.icon(for: url) {
                box.backgroundColor = .white
                let iv = UIImageView(image: image)
                iv.contentMode = .scaleAspectFit
                let inset = image.size.width >= 120 ? 0 : 12 * k
                iv.frame = box.bounds.insetBy(dx: inset, dy: inset)
                box.addSubview(iv)
                box.layer.borderWidth = max(0.5, 0.5 * k)
                box.layer.borderColor = UIColor(white: 0, alpha: 0.08).cgColor
            } else {
                // A colour of its own for each site, the same at every launch.
                let hue = CGFloat((url.host ?? title).unicodeScalars.reduce(0) { ($0 * 31 + Int($1.value)) % 3600 } % 360) / 360
                box.backgroundColor = UIColor(hue: hue, saturation: 0.45, brightness: 0.72, alpha: 1)
                let letter = UILabel(frame: box.bounds)
                letter.text = String((title.first ?? "?")).uppercased()
                letter.textAlignment = .center
                letter.font = .systemFont(ofSize: 28 * k, weight: .semibold)
                letter.textColor = .white
                box.addSubview(letter)
            }
            label.text = title
            label.numberOfLines = 2
            label.textAlignment = .center
            label.font = .systemFont(ofSize: 11.5 * k)
            label.textColor = DeskPalette.ink
            label.frame = CGRect(x: -6 * k, y: s + 5 * k, width: BureauBrowser.tile.width * k + 12 * k, height: 28 * k)
        }

        required init?(coder: NSCoder) { fatalError() }
    }

    /// A suggestion under the address field: its symbol, its title and its address; the one chosen in blue.
    private final class RowView: UIView {
        private let icon = UIImageView(), title = UILabel(), detail = UILabel()

        override init(frame: CGRect) {
            super.init(frame: frame)
            icon.contentMode = .scaleAspectFit
            for v in [icon, title, detail] { addSubview(v) }
        }

        required init?(coder: NSCoder) { fatalError() }

        func set(symbol: String, title t: String, detail d: String, highlighted: Bool, k: CGFloat) {
            let h = bounds.height
            backgroundColor = highlighted ? BureauBrowserView.blue : .clear
            layer.cornerRadius = 7 * k
            let fg: UIColor = highlighted ? .white : DeskPalette.ink
            icon.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 13 * k))
            icon.tintColor = highlighted ? .white : DeskPalette.grey
            icon.frame = CGRect(x: 10 * k, y: 0, width: 20 * k, height: h)
            title.text = t
            title.font = .systemFont(ofSize: 13 * k, weight: .medium)
            title.textColor = fg
            title.lineBreakMode = .byTruncatingTail
            detail.text = d
            detail.font = .systemFont(ofSize: 12 * k)
            detail.textColor = highlighted ? UIColor(white: 1, alpha: 0.8) : DeskPalette.grey
            detail.lineBreakMode = .byTruncatingMiddle
            icon.contentMode = .center
            let room = bounds.width - 46 * k
            let tw = min((t as NSString).size(withAttributes: [.font: title.font as Any]).width + 4 * k, d.isEmpty ? room : room * 0.62)
            title.frame = CGRect(x: 38 * k, y: 0, width: tw, height: h)
            detail.frame = CGRect(x: title.frame.maxX + 8 * k, y: 0, width: max(bounds.width - title.frame.maxX - 16 * k, 0), height: h)
        }
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { i >= 0 && i < count ? self[i] : nil }
}

