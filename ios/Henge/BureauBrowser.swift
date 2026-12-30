// SPDX-License-Identifier: GPL-2.0-or-later
import GameController
import AVFoundation
import UIKit
import WebKit

/// The desk's browser (2026-12-17): laid out and working as Safari on a Mac, on WebKit, Safari's own engine (WKWebView,
/// asking for sites' desktop versions). Safari's "Separate" layout, as on the Mac it copies: a toolbar with the sidebar
/// button, back and forward, the address field in the middle (the site's name, the page's progress, reload) and share,
/// new tab and the tabs' overview; below it, the tab bar once there are two tabs; the Start Page (Favorites, Frequently
/// Visited) in a new tab. Henge X draws the window (BureauBrowserView) and gives it the pointer's clicks, scrolls and
/// keys in the window's points from its top left, as Settings'. In the pages, the pointer is a finger (HengeTouch: a
/// touch for WebKit, so links, fields and videos answer as to a finger); in touch mode on the phone, fingers reach the
/// page itself (BureauUIView.touchTarget).
@MainActor
final class BureauBrowser: NSObject {
    static let toolbarHeight: CGFloat = 52
    static let tabBarHeight: CGFloat = 36
    static let searchPrefix = "https://www.google.com/search?q="

    /// The app's name: the Mac's browser's when the Mac copied its icon in (as Finder and Settings), Henge X's own
    /// otherwise.
    static var appName: String { DeskIcons.own("safari") != nil ? "Safari" : DeskText.t("Browser") }

    final class Tab {
        var webView: BureauWebView?
        var title = ""
        var url: URL?
        var loading = false
        var progress: Double = 0
        var observers: [NSKeyValueObservation] = []
        /// Its picture for the tabs' overview.
        var thumbnail: UIImage?
        /// A new tab: the Start Page until something is opened in it.
        var start: Bool { url == nil && webView?.url == nil }
    }

    struct Suggestion {
        enum Kind { case search, site, history }
        let kind: Kind
        let title: String
        let detail: String
        let target: String
    }

    /// A sign-in's field in front in the page, and the logins kept for its site (BureauPasswords), offered under it.
    struct Fill {
        let code: Bool
        /// The page asks for a password too, not a user name alone (which needs no Face ID).
        let secret: Bool
        let host: String
        let frame: WKFrameInfo
        /// The field in the page's view; nil in a frame of the page, whose place isn't known.
        let field: CGRect?
        let logins: [BureauPasswords.Entry]
    }

    /// A page's alert, confirmation or prompt (window.alert/confirm/prompt), shown as Safari's sheet.
    struct Dialog {
        enum Kind { case alert, confirm, prompt }
        let kind: Kind
        let message: String
        let host: String
        var text: String
        /// The buttons' words (DeskText), OK and Cancel without.
        var ok = "OK", cancel = "Cancel"
        let done: (Bool, String?) -> Void
    }

    /// A page asked for a file, on a display: the newest ones in Downloads, and the iPhone's own photos and files.
    struct FileChoice {
        enum Row { case file(BureauFiles.Item), photos, files, cancel }
        let rows: [Row]
        let done: ([URL]?) -> Void
    }

    private(set) var tabs: [Tab] = []
    private(set) var active = 0
    let isPrivate: Bool
    /// The site this window is an app of (BureauWebApps): a title bar in place of Safari's toolbar, its links to other
    /// sites opened in the browser, nothing kept in the browser's tabs or history.
    let app: BureauWebApp?
    /// Opens another site's link of a web app in the browser (the hub does).
    var onExternal: ((URL) -> Void)?
    /// The height of what is over the page and moves the window.
    var barHeight: CGFloat { app == nil ? Self.toolbarHeight : BureauHub.titleHeight }
    var onChange: (() -> Void)?
    /// The view's points per desk point (the view sets it): for the pages, which are UIKit views.
    var k: CGFloat = 1
    /// The window's size in desk points, as last laid out.
    var size = CGSize(width: 900, height: 600)

    /// The address field: being typed into, what is in it, all of it selected (typing replaces it).
    private(set) var editing = false
    private(set) var text = ""
    private(set) var allSelected = false
    private(set) var suggestions: [Suggestion] = []
    private(set) var highlighted = 0
    private(set) var dialog: Dialog?
    private(set) var fill: Fill?
    private(set) var choice: FileChoice?
    /// The sidebar (Favorites, the recent History), the tabs' overview, and Find in the page (⌘F).
    private(set) var sidebarShown = false
    private(set) var overview = false
    private(set) var finding = false
    private(set) var findText = ""
    private(set) var findCount = 0
    private(set) var findIndex = 0
    /// ⌘N and ⇧⌘N: a new window, private or not (the hub opens it).
    var onNewWindow: ((Bool) -> Void)?
    static let sidebarWidth: CGFloat = 250
    static let findHeight: CGFloat = 36
    /// The pointer's finger in the page, from a press to its release, or a scroll's.
    private var touch: HengeTouch?
    private var touchFrom = CGPoint.zero, touchMoved: CGFloat = 0
    private var scrollTouch: HengeTouch?, scrollAt = CGPoint.zero, scrollMoved: CGFloat = 0
    private var pressAt: CGPoint?
    /// The phone's keyboard came up for the address field (touch mode, no keyboard paired): it goes when typing ends.
    private var raisedKeyboard = false

    var current: Tab? { tabs.indices.contains(active) ? tabs[active] : nil }

    /// `reopening`: the pages a window had when Zereth last closed (BureauSession), the one shown first.
    init(private: Bool = false, url: URL? = nil, restore: Bool = true, app: BureauWebApp? = nil, reopening: (pages: [URL], active: Int)? = nil) {
        isPrivate = `private`
        self.app = app
        let url = reopening == nil ? app?.url ?? url : nil
        super.init()
        _ = Self.touchReport
        let restored = reopening?.pages ?? (url == nil && !`private` && restore ? BureauBrowserStore.shared.session : [])
        if restored.isEmpty {
            tabs = [Tab()]
            if let url { load(url, in: tabs[0]) }
        } else {
            for u in restored {
                let t = Tab()
                tabs.append(t)
                load(u, in: t)
            }
            active = min(max(reopening?.active ?? BureauBrowserStore.shared.sessionActive, 0), tabs.count - 1)
        }
        if tabs.count == 1 && current?.start == true { beginEditing() }
    }

    static func log(_ message: String) { HengeLog.log("browser", message) }

    /// Once: whether the pointer clicks in pages as a finger (HengeTouch) or by the page's script.
    private static let touchReport: Void = {
        log(HengeTouch.available() ? "the pointer touches pages as a finger" : "the pointer clicks in pages by script (iOS lacks: \(HengeTouch.missing()))")
    }()

    // MARK: layout, in the window's points from its top left

    struct Layout {
        var sidebar = CGRect.zero, back = CGRect.zero, forward = CGRect.zero, field = CGRect.zero, reload = CGRect.zero
        var share = CGRect.zero, dock = CGRect.zero, plus = CGRect.zero, overview = CGRect.zero
        var leftGroup = CGRect.zero, rightGroup = CGRect.zero
        var tabBar: CGRect?
        var tabs: [CGRect] = []
        var close: CGRect?
        var content = CGRect.zero
        var panel: CGRect?
        var rows: [CGRect] = []
        var fill: CGRect?
        var fillRows: [CGRect] = []
        var choice: CGRect?
        var choiceTitle = CGRect.zero
        var choiceRows: [CGRect] = []
        var sheet: CGRect?
        var sheetField: CGRect?
        var ok: CGRect?
        var cancel: CGRect?
        var favorites: [CGRect] = []
        var frequent: [CGRect] = []
        var favoritesTitle: CGRect?
        var frequentTitle: CGRect?
        var side: CGRect?
        var sideTitles: [CGRect] = []
        var sideRows: [CGRect] = []
        var findBar: CGRect?
        var findField = CGRect.zero, findPrev = CGRect.zero, findNext = CGRect.zero, findDone = CGRect.zero
        var thumbs: [CGRect] = []
        var thumbCloses: [CGRect] = []
    }

    /// The sidebar's rows: Favorites, then the pages visited last.
    var sidebarItems: (favorites: [BureauBrowserStore.Favorite], recent: [BureauBrowserStore.Visit]) {
        (BureauBrowserStore.shared.favorites, isPrivate ? [] : BureauBrowserStore.shared.recent(limit: 14))
    }

    var showsTabBar: Bool { tabs.count > 1 }

    func layout(_ size: CGSize) -> Layout {
        var l = Layout()
        let t = barHeight, h: CGFloat = 36, y = ((t - h) / 2).rounded()
        if app != nil {
            // An app's title bar: only a way back, when the page has one.
            if current?.webView?.canGoBack == true { l.back = CGRect(x: 80, y: 2, width: 26, height: t - 4) }
        } else {
            l.sidebar = CGRect(x: 97, y: y, width: 50, height: h)
            l.back = CGRect(x: l.sidebar.maxX + 8, y: y, width: 36, height: h)
            l.forward = CGRect(x: l.back.maxX, y: y, width: 36, height: h)
            l.leftGroup = l.back.union(l.forward)
            let right = CGRect(x: size.width - 12 - 4 * 34 - 8, y: y, width: 4 * 34 + 8, height: h)
            l.rightGroup = right
            l.share = CGRect(x: right.minX + 4, y: y, width: 34, height: h)
            l.dock = CGRect(x: l.share.maxX, y: y, width: 34, height: h)
            l.plus = CGRect(x: l.dock.maxX, y: y, width: 34, height: h)
            l.overview = CGRect(x: l.plus.maxX, y: y, width: 34, height: h)
            let minX = l.forward.maxX + 12, maxX = right.minX - 12
            let w = min(max(maxX - minX, 120), max(320, (size.width * 0.46).rounded()))
            let x = min(max(((size.width - w) / 2).rounded(), minX), maxX - w)
            l.field = CGRect(x: x, y: y, width: w, height: h)
            l.reload = CGRect(x: l.field.maxX - 28, y: y, width: 28, height: h)
        }
        var top = t
        let left: CGFloat = sidebarShown ? Self.sidebarWidth : 0
        if sidebarShown {
            let side = CGRect(x: 0, y: t, width: left, height: max(size.height - t, 0))
            l.side = side
            let items = sidebarItems
            var y = side.minY + 12
            l.sideTitles.append(CGRect(x: 16, y: y, width: left - 32, height: 22))
            y += 26
            for _ in items.favorites { l.sideRows.append(CGRect(x: 8, y: y, width: left - 16, height: 28)); y += 28 }
            if !items.recent.isEmpty {
                y += 12
                l.sideTitles.append(CGRect(x: 16, y: y, width: left - 32, height: 22))
                y += 26
                for _ in items.recent where y + 28 <= side.maxY { l.sideRows.append(CGRect(x: 8, y: y, width: left - 16, height: 28)); y += 28 }
            }
        }
        if showsTabBar {
            let bar = CGRect(x: left, y: t, width: size.width - left, height: Self.tabBarHeight)
            l.tabBar = bar
            let n = CGFloat(tabs.count), x0: CGFloat = left + 8, tw = (size.width - left - 16) / n
            l.tabs = tabs.indices.map { CGRect(x: (x0 + CGFloat($0) * tw).rounded(), y: t + 4, width: (tw - 2).rounded(), height: 28) }
            if let a = l.tabs[safe: active] { l.close = CGRect(x: a.minX + 4, y: a.minY + 4, width: 20, height: 20) }
            top += Self.tabBarHeight
        }
        if finding {
            let bar = CGRect(x: left, y: top, width: size.width - left, height: Self.findHeight)
            l.findBar = bar
            l.findDone = CGRect(x: bar.maxX - 12 - 70, y: bar.minY + 5, width: 70, height: 26)
            l.findNext = CGRect(x: l.findDone.minX - 10 - 30, y: bar.minY + 5, width: 30, height: 26)
            l.findPrev = CGRect(x: l.findNext.minX - 30, y: bar.minY + 5, width: 30, height: 26)
            l.findField = CGRect(x: l.findPrev.minX - 10 - 260, y: bar.minY + 5, width: 260, height: 26)
            top += Self.findHeight
        }
        l.content = CGRect(x: left, y: top, width: size.width - left, height: max(size.height - top, 0))
        if overview {
            let c = l.content, tw: CGFloat = 240, th: CGFloat = 150, gap: CGFloat = 26
            let cols = max(1, Int((c.width - 40 + gap) / (tw + gap)))
            let gridW = CGFloat(cols) * tw + CGFloat(cols - 1) * gap, x0 = (c.midX - gridW / 2).rounded()
            for i in tabs.indices {
                let r = CGRect(x: x0 + CGFloat(i % cols) * (tw + gap), y: c.minY + 28 + CGFloat(i / cols) * (th + 26 + gap), width: tw, height: th)
                l.thumbs.append(r)
                l.thumbCloses.append(CGRect(x: r.minX - 8, y: r.minY - 8, width: 22, height: 22))
            }
        }
        if editing && !suggestions.isEmpty {
            let rowH: CGFloat = 36
            let panel = CGRect(x: l.field.minX, y: l.field.maxY + 6, width: l.field.width,
                               height: CGFloat(suggestions.count) * rowH + 12)
            l.panel = panel
            l.rows = suggestions.indices.map { CGRect(x: panel.minX + 6, y: panel.minY + 6 + CGFloat($0) * rowH, width: panel.width - 12, height: rowH) }
        }
        if let f = fill, dialog == nil, !editing, !overview {
            let c = l.content, rowH: CGFloat = 40, w: CGFloat = 300, h = CGFloat(f.logins.count) * rowH + 12
            var at = CGPoint(x: c.midX - w / 2, y: c.minY + 12)
            if let r = f.field {
                // Under the field, or over it when there is no room.
                let s = pageScale / max(k, 0.01)
                at = CGPoint(x: c.minX + r.minX * s, y: c.minY + r.maxY * s + 6)
                if at.y + h > c.maxY - 4 { at.y = c.minY + r.minY * s - h - 6 }
            }
            let panel = CGRect(x: min(max(at.x, c.minX + 8), max(c.maxX - w - 8, c.minX)).rounded(),
                               y: min(max(at.y, c.minY + 4), max(c.maxY - h - 4, c.minY)).rounded(), width: w, height: h)
            l.fill = panel
            l.fillRows = f.logins.indices.map { CGRect(x: panel.minX + 6, y: panel.minY + 6 + CGFloat($0) * rowH, width: w - 12, height: rowH) }
        }
        if let f = choice, dialog == nil {
            let c = l.content, w: CGFloat = 400, rowH: CGFloat = 38, h = 44 + CGFloat(f.rows.count) * rowH + 8
            let panel = CGRect(x: (c.midX - w / 2).rounded(), y: c.minY + 24, width: w, height: h)
            l.choice = panel
            l.choiceTitle = CGRect(x: panel.minX + 18, y: panel.minY + 8, width: w - 36, height: 32)
            l.choiceRows = f.rows.indices.map { CGRect(x: panel.minX + 8, y: panel.minY + 44 + CGFloat($0) * rowH, width: w - 16, height: rowH) }
        }
        if let d = dialog {
            let w: CGFloat = 360, c = l.content
            let fieldH: CGFloat = d.kind == .prompt ? 36 : 0
            let lines = CGFloat(max(1, min(8, d.message.count / 44 + 1)))
            let sh = 78 + lines * 18 + fieldH + 44
            let sheet = CGRect(x: (c.midX - w / 2).rounded(), y: c.minY + 24, width: w, height: sh)
            l.sheet = sheet
            if d.kind == .prompt { l.sheetField = CGRect(x: sheet.minX + 20, y: sheet.maxY - 52 - 40, width: w - 40, height: 28) }
            let bw: CGFloat = d.ok == "OK" ? 96 : 120
            l.ok = CGRect(x: sheet.maxX - 20 - bw, y: sheet.maxY - 44, width: bw, height: 28)
            if d.kind != .alert { l.cancel = CGRect(x: sheet.maxX - 20 - 2 * bw - 10, y: sheet.maxY - 44, width: bw, height: 28) }
        }
        if current?.start == true && !overview { startLayout(&l) }
        return l
    }

    static let tile = CGSize(width: 84, height: 96)

    /// The Start Page: Favorites, then Frequently Visited, in a centred column of tiles.
    private func startLayout(_ l: inout Layout) {
        let c = l.content, colW = min(c.width - 60, 760)
        let cols = max(1, Int((colW + 16) / (Self.tile.width + 16)))
        let gridW = CGFloat(cols) * Self.tile.width + CGFloat(cols - 1) * 16
        let x0 = (c.midX - gridW / 2).rounded()
        var y = c.minY + 34
        func grid(_ n: Int) -> [CGRect] {
            var out: [CGRect] = []
            for i in 0..<n {
                out.append(CGRect(x: x0 + CGFloat(i % cols) * (Self.tile.width + 16), y: y + CGFloat(i / cols) * (Self.tile.height + 10),
                                  width: Self.tile.width, height: Self.tile.height))
            }
            if n > 0 { y += CGFloat((n + cols - 1) / cols) * (Self.tile.height + 10) }
            return out
        }
        let favs = BureauBrowserStore.shared.favorites
        l.favoritesTitle = CGRect(x: x0, y: y, width: gridW, height: 24)
        y += 34
        l.favorites = grid(favs.count)
        let freq = BureauBrowserStore.shared.frequent(limit: cols * 2)
        if !freq.isEmpty {
            y += 18
            l.frequentTitle = CGRect(x: x0, y: y, width: gridW, height: 24)
            y += 34
            l.frequent = grid(freq.count)
        }
    }

    /// The parts of the toolbar that are buttons, the tab bar and what floats over the page: not where the window is
    /// moved from.
    func isControl(at p: CGPoint) -> Bool {
        let l = layout(size)
        if p.y >= barHeight { return true }
        if app != nil { return l.back.contains(p) }
        for r in [l.sidebar, l.leftGroup, l.field, l.rightGroup] where r.insetBy(dx: -3, dy: -3).contains(p) { return true }
        if let panel = l.panel, panel.contains(p) { return true }
        return false
    }

    /// The page itself is at this point (no sheet or suggestions over it): a finger there is the page's.
    func pageArea(at p: CGPoint) -> Bool {
        let l = layout(size)
        guard dialog == nil, choice == nil, !overview, current?.webView != nil, current?.start == false, l.content.contains(p) else { return false }
        if let panel = l.panel, panel.contains(p) { return false }
        if let panel = l.fill, panel.contains(p) { return false }
        return true
    }

    /// A point of the window in the page's view (its points).
    private func pagePoint(_ p: CGPoint) -> CGPoint {
        let c = layout(size).content
        return CGPoint(x: (p.x - c.minX) * k / pageScale, y: (p.y - c.minY) * k / pageScale)
    }

    // MARK: the pointer

    func mouse(_ type: Int32, at p: CGPoint) {
        switch type {
        case 1: press(p)
        case 6:
            if let t = touch {
                touchMoved = max(touchMoved, hypot(p.x - touchFrom.x, p.y - touchFrom.y))
                t.move(to: pagePoint(p))
            }
        case 2:
            if let t = touch {
                t.end()
                touch = nil
                afterPageTouch()
            } else if let from = pressAt, hypot(p.x - from.x, p.y - from.y) < 4, pageArea(at: p), !HengeTouch.available() {
                clickByScript(at: pagePoint(p))
            }
            pressAt = nil
        default: break
        }
    }

    private func press(_ p: CGPoint) {
        let l = layout(size)
        if dialog != nil {
            if let ok = l.ok, ok.contains(p) { finishDialog(true) }
            else if let cancel = l.cancel, cancel.contains(p) { finishDialog(false) }
            return
        }
        if choice != nil, p.y >= barHeight {
            if let i = l.choiceRows.firstIndex(where: { $0.contains(p) }) { choose(row: i) }
            return
        }
        if let panel = l.panel, panel.contains(p) {
            if let i = l.rows.firstIndex(where: { $0.contains(p) }) { choose(suggestions[i]) }
            return
        }
        if let panel = l.fill, panel.contains(p) {
            if let i = l.fillRows.firstIndex(where: { $0.contains(p) }) { fillIn(i) }
            return
        }
        if let bar = l.findBar, bar.contains(p) {
            if editing { endEditing() }
            if l.findPrev.contains(p) { findAgain(backwards: true) }
            else if l.findNext.contains(p) { findAgain(backwards: false) }
            else if l.findDone.contains(p) { endFind() }
            return
        }
        if let side = l.side, side.contains(p) {
            if editing { endEditing() }
            let items = sidebarItems
            if let i = l.sideRows.firstIndex(where: { $0.contains(p) }) {
                if i < items.favorites.count { go(items.favorites[i].url) }
                else if let v = items.recent[safe: i - items.favorites.count] { go(v.url) }
            }
            return
        }
        if overview, p.y >= barHeight {
            if let i = l.thumbCloses.firstIndex(where: { $0.contains(p) }) { closeTab(i); return }
            if let i = l.thumbs.firstIndex(where: { $0.insetBy(dx: 0, dy: -4).union($0.offsetBy(dx: 0, dy: 26)).contains(p) }) {
                select(i)
                setOverview(false)
            }
            return
        }
        if l.field.contains(p) {
            if l.reload.contains(p), !editing, current?.start == false { reloadOrStop(); return }
            if !editing { beginEditing() }
            return
        }
        if editing { endEditing() }
        if l.sidebar.contains(p) { toggleSidebar(); return }
        if l.back.contains(p) { current?.webView?.goBack(); return }
        if l.forward.contains(p) { current?.webView?.goForward(); return }
        if l.share.contains(p) { share(); return }
        if l.dock.contains(p) { toggleDock(); return }
        if l.plus.contains(p) { newTab(); return }
        if l.overview.contains(p) { setOverview(!overview); return }
        if let close = l.close, close.insetBy(dx: -2, dy: -2).contains(p) { closeTab(active); return }
        if let i = l.tabs.firstIndex(where: { $0.contains(p) }) { select(i); return }
        if current?.start == true {
            if let i = l.favorites.firstIndex(where: { $0.contains(p) }), let f = BureauBrowserStore.shared.favorites[safe: i] {
                go(f.url)
            } else if let i = l.frequent.firstIndex(where: { $0.contains(p) }),
                      let f = BureauBrowserStore.shared.frequent(limit: 99)[safe: i] {
                go(f.url)
            }
            return
        }
        guard pageArea(at: p), let web = current?.webView else { return }
        pressAt = p
        if HengeTouch.available() {
            touch = HengeTouch.touchAt(pagePoint(p), in: web)
            touchFrom = p
            touchMoved = 0
            if touch == nil { Self.log("the pointer's touch couldn't be made: clicks by script") }
        }
    }

    /// After a finger on the page: the page may have put a field in front (the keyboard then goes to it).
    private func afterPageTouch() {
        onChange?()
    }

    /// No touch on this iOS: a click made in the page's script, at the element under the point.
    private func clickByScript(at viewPoint: CGPoint) {
        guard let web = current?.webView else { return }
        let z = max(web.scrollView.zoomScale, 0.01)
        let x = viewPoint.x / z, y = viewPoint.y / z
        let js = """
        (function(x,y){var e=document.elementFromPoint(x,y);if(!e)return 'none';
        var o={bubbles:true,cancelable:true,clientX:x,clientY:y,view:window};
        e.dispatchEvent(new PointerEvent('pointerdown',o));e.dispatchEvent(new MouseEvent('mousedown',o));
        if(e.focus)e.focus();
        e.dispatchEvent(new PointerEvent('pointerup',o));e.dispatchEvent(new MouseEvent('mouseup',o));e.click();
        return e.tagName;})(\(x),\(y))
        """
        web.evaluateJavaScript(js) { r, _ in Self.log("click by script: \(r as? String ?? "?")") }
    }

    /// The pointer's scrolling over the page: a finger's drag (momentum included) for a trackpad's, which has phases;
    /// the page moved for a mouse's wheel.
    func scroll(at p: CGPoint, dx: CGFloat, dy: CGFloat, phase: Int32) {
        if current?.start == true || dialog != nil { return }
        guard pageArea(at: p) || scrollTouch != nil, let web = current?.webView else { return }
        if phase == 0 {
            let s = web.scrollView
            let maxY = max(s.contentSize.height - s.bounds.height + s.adjustedContentInset.bottom, -s.adjustedContentInset.top)
            let maxX = max(s.contentSize.width - s.bounds.width, 0)
            let y = min(max(s.contentOffset.y - dy * k / pageScale, -s.adjustedContentInset.top), maxY)
            let x = min(max(s.contentOffset.x - dx * k / pageScale, 0), maxX)
            s.setContentOffset(CGPoint(x: x, y: y), animated: false)
            return
        }
        if scrollTouch == nil, dx != 0 || dy != 0, HengeTouch.available() {
            scrollAt = pagePoint(p)
            scrollMoved = 0
            scrollTouch = HengeTouch.touchAt(scrollAt, in: web)
        }
        if let t = scrollTouch, dx != 0 || dy != 0 {
            scrollAt = CGPoint(x: scrollAt.x + dx * k / pageScale, y: scrollAt.y + dy * k / pageScale)
            scrollMoved += hypot(dx, dy)
            t.move(to: scrollAt)
        }
        if phase == 8 || phase == 16, let t = scrollTouch {
            // A drag too short to scroll would be a tap: it is called off instead.
            if scrollMoved < 12 { t.cancel() } else { t.end() }
            scrollTouch = nil
        }
        if !HengeTouch.available() { scroll(at: p, dx: dx, dy: dy, phase: 0) }
    }

    // MARK: the keyboard

    static let shift: UInt = 1 << 17, control: UInt = 1 << 18, option: UInt = 1 << 19, command: UInt = 1 << 20

    /// A key from the desk (a keyboard, the phone's, Henge X's remote). True when the browser used it.
    @discardableResult
    func key(_ down: Bool, code: UInt16, chars: String, flags: UInt) -> Bool {
        guard down else { return true }
        if dialog != nil { return dialogKey(code: code, chars: chars, flags: flags) }
        if overview, flags & Self.command == 0 {
            if code == 53 || code == 36 || code == 76 { setOverview(false) }
            return true
        }
        if choice != nil, code == 53 { finishChoice(nil); return true }
        if fill != nil, code == 53 { fill = nil; onChange?(); return true }
        if flags & Self.command != 0, shortcut(code: code, flags: flags) { return true }
        if editing { return fieldKey(code: code, chars: chars, flags: flags) }
        if finding { return findKey(code: code, chars: chars, flags: flags) }
        typeIntoPage(code: code, chars: chars, flags: flags)
        return true
    }

    /// Safari's shortcuts.
    func shortcut(code: UInt16, flags: UInt) -> Bool {
        let shifted = flags & Self.shift != 0
        // A web app has no address, tabs, sidebar or Favorites of its own.
        if app != nil, [37, 45, 42, 17, 2, 18, 19, 20, 21, 23, 22, 26, 28, 25].contains(Int(code)) { return false }
        switch code {
        case 37:                                                 // ⌘L the address, ⇧⌘L the sidebar
            if shifted { toggleSidebar() } else { beginEditing() }
        case 3: beginFind()                                      // ⌘F
        case 5: findAgain(backwards: shifted)                    // ⌘G, ⇧⌘G
        case 45: onNewWindow?(shifted)                           // ⌘N, ⇧⌘N private
        case 42 where shifted: setOverview(!overview)           // ⇧⌘\ the tabs' overview
        case 17: newTab()                                        // ⌘T
        case 13: closeTab(active)                                // ⌘W
        case 15: current?.webView?.reload()                      // ⌘R
        case 33:                                                 // ⌘[ back, ⇧⌘[ the tab before
            if shifted { select((active + tabs.count - 1) % max(tabs.count, 1)) } else { current?.webView?.goBack() }
        case 30:                                                 // ⌘] forward, ⇧⌘] the next tab
            if shifted { select((active + 1) % max(tabs.count, 1)) } else { current?.webView?.goForward() }
        case 24: zoom(by: 1.1)                                   // ⌘=
        case 27: zoom(by: 1 / 1.1)                               // ⌘-
        case 29: zoom(to: 1)                                     // ⌘0
        case 2: toggleFavorite()                                 // ⌘D
        case 9:
            if editing { paste() } else { return false }         // ⌘V
        case 0:
            if editing { allSelected = true; onChange?() } else { return false } // ⌘A
        case 8:
            if editing { UIPasteboard.general.string = text } else { return false } // ⌘C
        case 18, 19, 20, 21, 23, 22, 26, 28, 25:                 // ⌘1…⌘9
            let i = [18, 19, 20, 21, 23, 22, 26, 28, 25].firstIndex(of: Int(code)) ?? 0
            select(i == 8 ? tabs.count - 1 : min(i, tabs.count - 1))
        default: return false
        }
        return true
    }

    private func fieldKey(code: UInt16, chars: String, flags: UInt) -> Bool {
        switch code {
        case 36, 76:
            if suggestions.indices.contains(highlighted), highlighted > 0 { choose(suggestions[highlighted]) } else { go(text) }
        case 53: endEditing()
        case 51:
            if allSelected { text = "" } else if !text.isEmpty { text.removeLast() }
            allSelected = false
            textChanged()
        case 125: highlighted = min(highlighted + 1, max(suggestions.count - 1, 0)); onChange?()
        case 126: highlighted = max(highlighted - 1, 0); onChange?()
        case 123, 124: allSelected = false; onChange?()
        case 48: break
        default:
            guard flags & (Self.command | Self.control) == 0, let ch = chars.first, !ch.isNewline,
                  chars.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value != 127 }) else { return true }
            text = allSelected ? chars : text + chars
            allSelected = false
            textChanged()
        }
        return true
    }

    private func paste() {
        guard let s = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return }
        text = allSelected ? s : text + s
        allSelected = false
        textChanged()
    }

    /// A key for the page: into the field it has in front (as the phone's keyboard types: UIKit's own text input when
    /// WebKit holds it, the page's editing commands otherwise), or the page scrolled by space and the arrows.
    private func typeIntoPage(code: UInt16, chars: String, flags: UInt) {
        guard let web = current?.webView else { return }
        if let input = web.textInput {
            switch code {
            case 51: input.deleteBackward()
            case 36, 76: returnKey(web, input, shift: flags & Self.shift != 0)
            default:
                if flags & (Self.command | Self.control) == 0, !chars.isEmpty,
                   chars.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value != 127 }) {
                    input.insertText(chars)
                }
            }
            return
        }
        let s = chars.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
        let js: String
        switch code {
        case 51: js = "document.execCommand('delete')"
        case 36, 76:
            js = """
            (function(){var a=document.activeElement;if(!a)return;var o={key:'Enter',code:'Enter',keyCode:13,which:13,bubbles:true,cancelable:true};
            var go=a.dispatchEvent(new KeyboardEvent('keydown',o));a.dispatchEvent(new KeyboardEvent('keypress',o));a.dispatchEvent(new KeyboardEvent('keyup',o));
            if(go&&a.form&&a.tagName==='INPUT'){a.form.requestSubmit?a.form.requestSubmit():a.form.submit();}})()
            """
        default:
            guard flags & (Self.command | Self.control) == 0, !chars.isEmpty,
                  chars.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value != 127 }) else { return }
            js = """
            (function(s){var a=document.activeElement;var editable=a&&(a.isContentEditable||/^(INPUT|TEXTAREA)$/.test(a.tagName));
            if(editable){if(!document.execCommand('insertText',false,s)&&'value' in a){a.setRangeText(s,a.selectionStart,a.selectionEnd,'end');
            a.dispatchEvent(new InputEvent('input',{bubbles:true,data:s,inputType:'insertText'}));}return 'typed';}
            if(s===' '){window.scrollBy(0,window.innerHeight*0.8);return 'page';}
            var o={key:s,bubbles:true,cancelable:true};(a||document).dispatchEvent(new KeyboardEvent('keydown',o));
            (a||document).dispatchEvent(new KeyboardEvent('keypress',o));(a||document).dispatchEvent(new KeyboardEvent('keyup',o));return 'key';})('\(s)')
            """
        }
        if [123, 124, 125, 126, 116, 121].contains(Int(code)) {
            let step: CGFloat = code == 125 ? 60 : code == 126 ? -60 : code == 121 ? web.scrollView.bounds.height * 0.8
                : code == 116 ? -web.scrollView.bounds.height * 0.8 : 0
            if step != 0 { scroll(at: CGPoint(x: 1, y: layout(size).content.midY), dx: 0, dy: -step / max(k, 0.01), phase: 0) }
            return
        }
        web.evaluateJavaScript(js, completionHandler: nil)
    }

    /// Return in a field of the page: the page hears the key first (a chat sends its message with it, which the text
    /// alone doesn't tell it), and it goes into the field if the page leaves it to it.
    private func returnKey(_ web: BureauWebView, _ input: UIKeyInput, shift: Bool) {
        let js = """
        (function(s){var a=document.activeElement;while(a&&a.shadowRoot&&a.shadowRoot.activeElement)a=a.shadowRoot.activeElement;if(!a)return true;
        var o={key:'Enter',code:'Enter',keyCode:13,which:13,shiftKey:s,bubbles:true,cancelable:true,composed:true};
        var go=a.dispatchEvent(new KeyboardEvent('keydown',o));a.dispatchEvent(new KeyboardEvent('keyup',o));return go;})(\(shift))
        """
        web.evaluateJavaScript(js) { go, _ in
            MainActor.assumeIsolated { if go as? Bool ?? true { input.insertText("\n") } }
        }
    }

    private func dialogKey(code: UInt16, chars: String, flags: UInt) -> Bool {
        guard var d = dialog else { return true }
        switch code {
        case 36, 76: finishDialog(true)
        case 53: finishDialog(d.kind == .alert)
        case 51:
            if d.kind == .prompt, !d.text.isEmpty { d.text.removeLast(); dialog = d; onChange?() }
        default:
            if d.kind == .prompt, flags & (Self.command | Self.control) == 0, !chars.isEmpty,
               chars.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value != 127 }) {
                d.text += chars
                dialog = d
                onChange?()
            }
        }
        return true
    }

    // MARK: the address field

    func beginEditing() {
        editing = true
        text = current?.url?.absoluteString ?? ""
        allSelected = !text.isEmpty
        highlighted = 0
        suggestions = []
        // The keyboard comes to the desk, which gives this field its keys; on the phone in touch mode with no keyboard
        // paired, the phone's keyboard comes up, as for Safari's field.
        current?.webView?.endEditing(true)
        let screen = MacScreenHub.shared.view
        let softWanted = !UserDefaults.standard.bool(forKey: MacScreenUIView.trackpadKey) && GCKeyboard.coalesced == nil
        screen?.takeKeyboard(soft: softWanted)
        raisedKeyboard = softWanted
        onChange?()
    }

    func endEditing() {
        guard editing else { return }
        editing = false
        suggestions = []
        allSelected = false
        if raisedKeyboard {
            raisedKeyboard = false
            MacScreenHub.shared.view?.takeKeyboard(soft: false)
        }
        onChange?()
    }

    private func textChanged() {
        highlighted = 0
        suggestions = makeSuggestions(text)
        onChange?()
    }

    private func makeSuggestions(_ typed: String) -> [Suggestion] {
        let q = typed.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        var out: [Suggestion] = []
        if let url = Self.url(from: q) {
            out.append(Suggestion(kind: .site, title: url.host ?? q, detail: url.absoluteString, target: url.absoluteString))
        }
        out.append(Suggestion(kind: .search, title: DeskText.t("browser.searchFor").replacingOccurrences(of: "%@", with: q),
                              detail: "", target: Self.searchPrefix + (q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? q)))
        for v in BureauBrowserStore.shared.matches(q, limit: 4) where !out.contains(where: { $0.target == v.url.absoluteString }) {
            out.append(Suggestion(kind: .history, title: v.title.isEmpty ? (v.url.host ?? v.url.absoluteString) : v.title,
                                  detail: v.url.absoluteString, target: v.url.absoluteString))
        }
        return Array(out.prefix(6))
    }

    private func choose(_ s: Suggestion) {
        endEditing()
        if let url = URL(string: s.target) { go(url) }
    }

    /// What was typed: an address (a scheme, or a name with a dot and no space), else a search.
    static func url(from typed: String) -> URL? {
        let s = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !s.contains(" ") else { return nil }
        if let u = URL(string: s), let scheme = u.scheme?.lowercased(), ["http", "https", "about", "data", "file"].contains(scheme) {
            return u
        }
        let host = s.split(separator: "/").first.map(String.init) ?? s
        if host.contains("."), !host.hasPrefix("."), !host.hasSuffix(".") || host == "localhost" {
            return URL(string: "https://" + s)
        }
        if host.hasPrefix("localhost") { return URL(string: "http://" + s) }
        return nil
    }

    func go(_ typed: String) {
        let q = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        endEditing()
        if let url = Self.url(from: q) {
            go(url)
        } else if let url = URL(string: Self.searchPrefix + (q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? q)) {
            go(url)
        }
    }

    func go(_ url: URL) {
        endEditing()
        guard let t = current else { return }
        load(url, in: t)
        onChange?()
    }

    // MARK: tabs

    func newTab(_ url: URL? = nil) {
        let t = Tab()
        tabs.insert(t, at: min(active + 1, tabs.count))
        active = min(active + 1, tabs.count - 1)
        if let url { load(url, in: t) } else { beginEditing() }
        saveSession()
        onChange?()
    }

    func select(_ i: Int) {
        guard tabs.indices.contains(i), i != active else { return }
        if editing { endEditing() }
        fill = nil
        active = i
        saveSession()
        onChange?()
    }

    /// Closing the last tab closes the window, as Safari does (the hub closes it).
    var onEmpty: (() -> Void)?

    func closeTab(_ i: Int) {
        guard tabs.indices.contains(i) else { return }
        fill = nil
        let t = tabs.remove(at: i)
        t.observers.forEach { $0.invalidate() }
        t.webView?.stopLoading()
        t.webView?.removeFromSuperview()
        if tabs.isEmpty {
            saveSession()
            onEmpty?()
            return
        }
        if active >= i { active = max(active - 1, 0) }
        if active >= tabs.count { active = tabs.count - 1 }
        saveSession()
        onChange?()
    }

    func reloadOrStop() {
        guard let web = current?.webView else { return }
        if web.isLoading { web.stopLoading() } else { web.reload() }
    }

    /// ⌘+ and ⌘-.
    private(set) var zoom: CGFloat = 1
    /// How large the page's view is drawn: laid out in a larger view and scaled down where the desk itself is (the
    /// folded phone draws it at half), so a site has the width it has on a Mac. Never under 70 %, where text can't be
    /// read. WebKit's own pageZoom keeps the narrow layout on iOS: the page filled 70 % of its window (25/12/2026).
    /// On an external display, 1x to iOS, the page has the width it has on a Mac too, and is drawn at two pixels per
    /// point (BureauWebView.sharpen), as on a Mac's screen: at one, its text and pictures came out in steps on the 4K
    /// display (2026-12-27).
    var pageScale: CGFloat { (sharp ? max(fold, 0.7) : min(max(fold, 0.7), 1)) / fold * zoom }
    /// What the desk is scaled by on its screen (the view sets it).
    var fold: CGFloat = 1
    /// The pages are drawn at twice the display's points (the view says so).
    var sharp = false

    private func zoom(by f: CGFloat) { zoom(to: zoom * f) }
    private func zoom(to z: CGFloat) {
        zoom = min(max(z, 0.5), 3)
        Self.log("page zoom \(Int(zoom * 100)) %")
        onChange?()
    }

    private func toggleFavorite() {
        guard let t = current, let url = t.url else { return }
        BureauBrowserStore.shared.toggleFavorite(url: url, title: t.title)
        onChange?()
    }

    /// The share button: the page's address to the phone's share sheet.
    private func share() {
        guard let url = current?.url else { return }
        NotificationCenter.default.post(name: BureauHub.phoneAction, object: "share", userInfo: ["url": url])
    }

    /// The site as an app in the Dock, or taken off it when it is there: Safari's "Add to Dock".
    private func toggleDock() {
        guard let t = current, let url = t.url, let web = t.webView, !t.start else { return }
        if let known = BureauWebApps.shared.app(for: url) {
            BureauWebApps.shared.remove(known)
            onChange?()
            return
        }
        // The name the site gives its app, else its own, else the page's title.
        let js = """
        (function(){function m(q){var e=document.querySelector(q);return e&&e.content||'';}
        return m('meta[name="apple-mobile-web-app-title"]')||m('meta[name="application-name"]')||m('meta[property="og:site_name"]')||'';})()
        """
        web.evaluateJavaScript(js) { [weak self] name, _ in
            MainActor.assumeIsolated {
                let given = (name as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                BureauWebApps.shared.add(url, name: String((given.isEmpty ? t.title : given).prefix(40)))
                self?.onChange?()
            }
        }
    }

    // MARK: passwords

    /// The page says whether a sign-in's field has the caret (BureauPasswords.script).
    func signInField(_ kind: String, secret: Bool, at field: CGRect?, frame: WKFrameInfo, in web: WKWebView?) {
        guard let web, web === current?.webView else { return }
        let host = frame.securityOrigin.host
        var new: Fill?
        if !kind.isEmpty, frame.securityOrigin.protocol == "https", !host.isEmpty {
            let logins = Array(BureauPasswords.shared.logins(for: host, code: kind == "code").prefix(5))
            if !logins.isEmpty {
                new = Fill(code: kind == "code", secret: secret, host: host, frame: frame, field: field, logins: logins)
            }
        }
        if new == nil && fill == nil { return }
        fill = new
        onChange?()
    }

    private func fillIn(_ i: Int) {
        guard let f = fill, let login = f.logins[safe: i], let web = current?.webView else { return }
        fill = nil
        onChange?()
        Task {
            var password = "", code = ""
            if f.secret || f.code {
                guard let s = await BureauPasswords.shared.secret(of: login) else {
                    Self.log("a login wasn't unlocked")
                    return
                }
                password = s.password
                code = s.code?.now() ?? ""
            }
            let values: [String: Any] = ["host": f.host, "user": login.user, "password": password, "code": code]
            let done = try? await web.callAsyncJavaScript(BureauPasswords.fill, arguments: values, in: f.frame, contentWorld: BureauPasswords.world)
            Self.log("a login on \(f.host): \(done as? String ?? "the page didn't answer")")
        }
    }

    // MARK: pages

    private lazy var configuration: WKWebViewConfiguration = {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = isPrivate ? .nonPersistent() : .default()
        c.defaultWebpagePreferences.preferredContentMode = .desktop
        c.allowsInlineMediaPlayback = true
        c.allowsPictureInPictureMediaPlayback = true
        c.mediaTypesRequiringUserActionForPlayback = []
        c.preferences.isElementFullscreenEnabled = true
        c.preferences.javaScriptCanOpenWindowsAutomatically = false
        // WebKit names itself as Safari does, which it is the engine of: without it sites take it for an unknown browser.
        let v = UIDevice.current.systemVersion.split(separator: ".").prefix(2).joined(separator: ".")
        c.applicationNameForUserAgent = "Version/\(v) Safari/605.1.15"
        c.userContentController.addUserScript(WKUserScript(source: BureauPasswords.script, injectionTime: .atDocumentEnd,
                                                           forMainFrameOnly: false, in: BureauPasswords.world))
        c.userContentController.add(BureauPasswords.Messages(self), contentWorld: BureauPasswords.world, name: BureauPasswords.handler)
        if let app {
            c.preferences.javaScriptCanOpenWindowsAutomatically = true // a sign-in's window
            c.userContentController.addUserScript(WKUserScript(source: BureauWebApps.script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
            c.userContentController.add(BureauWebApps.Messages(app), name: "zerethApp")
        }
        return c
    }()

    nonisolated override func responds(to selector: Selector!) -> Bool {
        if selector == NSSelectorFromString("webView:runOpenPanelWithParameters:initiatedByFrame:completionHandler:") {
            return Thread.isMainThread && MainActor.assumeIsolated { BureauHub.shared.external }
        }
        return super.responds(to: selector)
    }

    private func makeWebView(_ config: WKWebViewConfiguration? = nil) -> BureauWebView {
        let web = BureauWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: config ?? configuration)
        web.browser = self
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        web.isInspectable = true
        web.scrollView.contentInsetAdjustmentBehavior = .never
        return web
    }

    private func attach(_ web: BureauWebView, to t: Tab) {
        t.webView = web
        t.observers = [
            web.observe(\.title, options: .new) { [weak self, weak t] w, _ in
                MainActor.assumeIsolated { t?.title = w.title ?? ""; self?.onChange?() }
            },
            web.observe(\.url, options: .new) { [weak self, weak t] w, _ in
                MainActor.assumeIsolated {
                    if let u = w.url { t?.url = u }
                    self?.saveSession()
                    self?.onChange?()
                }
            },
            web.observe(\.estimatedProgress, options: .new) { [weak self, weak t] w, _ in
                MainActor.assumeIsolated { t?.progress = w.estimatedProgress; self?.onChange?() }
            },
            web.observe(\.isLoading, options: .new) { [weak self, weak t] w, _ in
                MainActor.assumeIsolated { t?.loading = w.isLoading; self?.onChange?() }
            },
            web.observe(\.themeColor, options: .new) { [weak self] _, _ in MainActor.assumeIsolated { self?.onChange?() } },
            web.observe(\.underPageBackgroundColor, options: .new) { [weak self] _, _ in MainActor.assumeIsolated { self?.onChange?() } },
            web.observe(\.canGoBack, options: .new) { [weak self] _, _ in MainActor.assumeIsolated { self?.onChange?() } },
            web.observe(\.canGoForward, options: .new) { [weak self] _, _ in MainActor.assumeIsolated { self?.onChange?() } },
        ]
    }

    private func load(_ url: URL, in t: Tab) {
        if t.webView == nil { attach(makeWebView(), to: t) }
        t.url = url
        t.webView?.load(URLRequest(url: url))
        Self.log("open \(url.host ?? url.absoluteString)")
    }

    private func tab(of web: WKWebView) -> Tab? { tabs.first { $0.webView === web } }

    private func saveSession() {
        guard !isPrivate, app == nil else { return }
        BureauBrowserStore.shared.saveSession(tabs.compactMap { $0.url }, active: active)
    }

    private func finishDialog(_ ok: Bool) {
        guard let d = dialog else { return }
        dialog = nil
        d.done(ok, d.kind == .prompt && ok ? d.text : nil)
        onChange?()
    }

    // MARK: the sidebar, the tabs' overview, Find

    func toggleSidebar() {
        sidebarShown.toggle()
        Self.log("sidebar \(sidebarShown ? "shown" : "hidden")")
        onChange?()
    }

    func setOverview(_ on: Bool) {
        guard on != overview else { return }
        if editing { endEditing() }
        overview = on
        if on {
            for t in tabs {
                guard let web = t.webView, !t.start else { continue }
                web.takeSnapshot(with: nil) { [weak self, weak t] image, _ in
                    MainActor.assumeIsolated {
                        if let image { t?.thumbnail = image }
                        self?.onChange?()
                    }
                }
            }
        }
        onChange?()
    }

    func beginFind() {
        guard current?.start == false else { return }
        if editing { endEditing() }
        finding = true
        MacScreenHub.shared.view?.takeKeyboard(soft: false)
        onChange?()
    }

    func endFind() {
        finding = false
        findText = ""
        findCount = 0
        findIndex = 0
        current?.webView?.evaluateJavaScript("window.getSelection&&window.getSelection().removeAllRanges()", completionHandler: nil)
        onChange?()
    }

    private func findKey(code: UInt16, chars: String, flags: UInt) -> Bool {
        switch code {
        case 53: endFind()
        case 36, 76: findAgain(backwards: flags & Self.shift != 0)
        case 51:
            if !findText.isEmpty { findText.removeLast() }
            search()
        default:
            guard flags & (Self.command | Self.control) == 0, !chars.isEmpty,
                  chars.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value != 127 }) else { return true }
            findText += chars
            search()
        }
        return true
    }

    /// The text found in the page from the top, WebKit's own find (it selects and scrolls to it), with how many
    /// times the page has it.
    private func search() {
        findIndex = 0
        findCount = 0
        guard let web = current?.webView, !findText.isEmpty else { onChange?(); return }
        web.evaluateJavaScript("window.getSelection&&window.getSelection().removeAllRanges()", completionHandler: nil)
        findAgain(backwards: false)
        let q = findText.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
        let js = """
        (function(q){var t=document.body?document.body.innerText:'';q=q.toLowerCase();t=t.toLowerCase();var n=0,i=0;
        while(q.length&&(i=t.indexOf(q,i))>=0){n++;i+=q.length;}return n;})('\(q)')
        """
        web.evaluateJavaScript(js) { [weak self] n, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.findCount = (n as? Int) ?? 0
                if self.findCount > 0 && self.findIndex == 0 { self.findIndex = 1 }
                self.onChange?()
            }
        }
    }

    private func findAgain(backwards: Bool) {
        guard let web = current?.webView, !findText.isEmpty else { return }
        let c = WKFindConfiguration()
        c.backwards = backwards
        c.wraps = true
        c.caseSensitive = false
        web.find(findText, configuration: c) { [weak self] result in
            MainActor.assumeIsolated {
                guard let self else { return }
                if result.matchFound, self.findCount > 0 {
                    self.findIndex = backwards ? (self.findIndex <= 1 ? self.findCount : self.findIndex - 1)
                        : (self.findIndex >= self.findCount ? 1 : self.findIndex + 1)
                }
                self.onChange?()
            }
        }
    }

    func closeAll() {
        for t in tabs {
            t.observers.forEach { $0.invalidate() }
            t.webView?.stopLoading()
            t.webView?.removeFromSuperview()
        }
        if let d = dialog { d.done(false, nil) }
        dialog = nil
        finishChoice(nil)
    }

    /// The desk moved to another display: WebKit asks again what this answers there (a file, on a display only).
    func displayChanged() {
        for t in tabs {
            t.webView?.uiDelegate = nil
            t.webView?.uiDelegate = self
        }
    }

    // MARK: a file for the page

    private func finishChoice(_ urls: [URL]?) {
        guard let c = choice else { return }
        choice = nil
        c.done(urls)
        onChange?()
    }

    private func choose(row i: Int) {
        guard let c = choice, let row = c.rows[safe: i] else { return }
        switch row {
        case .file(let f): finishChoice([f.url])
        case .cancel: finishChoice(nil)
        case .photos, .files:
            choice = nil
            var photo = false
            if case .photos = row { photo = true }
            // What is on the desk meanwhile; its button calls the iPhone's picker off.
            var answered = false
            show(.alert, DeskText.t("browser.chooseOnPhone"), host: "", ok: "Cancel") { _, _ in
                if !answered { BureauHub.shared.cancelAttachment() }
            }
            BureauHub.shared.attach(photo: photo) { [weak self] urls in
                answered = true
                self?.dismissDialog()
                Self.log("a file for the page from the iPhone: \(urls == nil ? "none" : "\(urls!.count)")")
                c.done(urls)
            }
        }
    }

    /// Puts down a dialog that was only waiting.
    private func dismissDialog() {
        guard let d = dialog else { return }
        dialog = nil
        d.done(true, nil)
        onChange?()
    }

    // MARK: the microphone and the camera

    /// The sites allowed this time; a web app of the Dock is allowed for good (until it leaves the Dock).
    private static var allowedMedia: Set<String> = []
    static let mediaKey = "henge.webapps.media"

    private func remembers(_ key: String) -> Bool {
        Self.allowedMedia.contains(key) || (UserDefaults.standard.stringArray(forKey: Self.mediaKey) ?? []).contains(key)
    }

    private func remember(_ key: String, host: String) {
        Self.allowedMedia.insert(key)
        guard let app, URL(string: "https://" + host).map(app.owns) == true else { return }
        let all = UserDefaults.standard.stringArray(forKey: Self.mediaKey) ?? []
        if !all.contains(key) { UserDefaults.standard.set(all + [key], forKey: Self.mediaKey) }
    }

    /// iOS's own answer for the app, asked on the iPhone the first time.
    private func openMedia(_ media: [AVMediaType], _ decide: @escaping (WKPermissionDecision) -> Void) {
        let unasked = media.filter { AVCaptureDevice.authorizationStatus(for: $0) == .notDetermined }
        guard !unasked.isEmpty else { decide(.grant); return }
        show(.alert, DeskText.t("browser.answerOnPhone"), host: "", ok: "OK") { _, _ in }
        Task { @MainActor in
            var all = true
            for m in unasked where all { all = await AVCaptureDevice.requestAccess(for: m) }
            Self.log("iOS \(all ? "opens" : "refuses") it to Zereth")
            dismissDialog()
            decide(all ? .grant : .deny)
        }
    }
}

// MARK: - WebKit's questions

extension BureauBrowser: WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        if let url = action.request.url, let scheme = url.scheme?.lowercased(),
           !["http", "https", "about", "data", "blob", "file", "javascript"].contains(scheme) {
            // mailto:, tel:, an app's link: iOS opens it.
            UIApplication.shared.open(url)
            decisionHandler(.cancel)
            return
        }
        if let app, action.navigationType == .linkActivated, action.targetFrame?.isMainFrame == true, !app.owns(action.request.url),
           let url = action.request.url {
            onExternal?(url)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(action.shouldPerformDownload ? .download : .allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void) {
        let attachment = (response.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")?
            .lowercased().hasPrefix("attachment") ?? false
        decisionHandler(response.canShowMIMEType && !attachment ? .allow : .download)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if webView === current?.webView, fill != nil {
            fill = nil
            onChange?()
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let t = tab(of: webView), let url = webView.url else { return }
        if !isPrivate, app == nil { BureauBrowserStore.shared.visit(url, title: webView.title ?? "") }
        BureauBrowserStore.shared.fetchIcon(for: url, from: webView) { [weak self] in self?.onChange?() }
        t.loading = false
        onChange?()
        if sharp {
            webView.evaluateJavaScript("devicePixelRatio+' pixels per point, '+innerWidth+' points wide'") { said, _ in
                MainActor.assumeIsolated { Self.log("the page on the display: \(said as? String ?? "no answer")") }
            }
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let e = error as NSError
        guard e.code != NSURLErrorCancelled, e.domain != "WebKitErrorDomain" || e.code != 102 else { return }
        Self.log("couldn't open: \(e.localizedDescription)")
        let page = """
        <html><head><meta name=viewport content="width=device-width"><style>body{font:-apple-system-body;font-family:-apple-system;
        color:#86868b;display:flex;align-items:center;justify-content:center;height:90vh;text-align:center}h1{font-size:22px;color:#6e6e73;font-weight:600}
        @media(prefers-color-scheme:dark){h1{color:#c7c7cc}body{background:#1e1e1e}}</style></head><body><div><h1>\(DeskText.t("browser.error"))</h1>
        <p>\(e.localizedDescription.replacingOccurrences(of: "<", with: "&lt;"))</p></div></body></html>
        """
        webView.loadHTMLString(page, baseURL: (e.userInfo[NSURLErrorFailingURLErrorKey] as? URL))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Self.log("a page's process ended: reloaded")
        webView.reload()
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // A web app's link to another site goes to the browser; a window its page opens (a sign-in) stays with it.
        if let app, let url = action.request.url, action.navigationType == .linkActivated, !app.owns(url) {
            onExternal?(url)
            return nil
        }
        // A link for a new window (target=_blank, window.open): a new tab, as Safari opens them.
        let t = Tab()
        let web = makeWebView(configuration)
        attach(web, to: t)
        t.url = action.request.url
        tabs.insert(t, at: min(active + 1, tabs.count))
        active = min(active + 1, tabs.count - 1)
        saveSession()
        onChange?()
        return web
    }

    func webViewDidClose(_ webView: WKWebView) {
        if let i = tabs.firstIndex(where: { $0.webView === webView }) { closeTab(i) }
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor @Sendable () -> Void) {
        show(.alert, message, frame, text: "") { _, _ in completionHandler() }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor @Sendable (Bool) -> Void) {
        show(.confirm, message, frame, text: "") { ok, _ in completionHandler(ok) }
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable (String?) -> Void) {
        show(.prompt, prompt, frame, text: defaultText ?? "") { ok, text in completionHandler(ok ? text : nil) }
    }

    /// A file for the page. WebKit asks here on a display only (`responds`): on the phone its own menu does it, which a
    /// display shows where nothing can be touched, with pickers in processes of their own the pointer can't reach.
    @available(iOS 18.4, *)
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor @Sendable ([URL]?) -> Void) {
        finishChoice(nil)
        let files = BureauHub.shared.recentDownloads().filter { !$0.folder }.prefix(6)
        choice = FileChoice(rows: files.map { .file($0) } + [.photos, .files, .cancel]) { completionHandler($0) }
        Self.log("\(frame.securityOrigin.host) asks for a file: \(files.count) of Downloads offered")
        onChange?()
    }

    /// The microphone or the camera, for a call or dictation. Asked on the desk: iOS's own question for the site would
    /// come over it, in the app's window, where a display has no fingers.
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
                 type: WKMediaCaptureType, decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void) {
        Self.log("\(origin.host) asks for \(type == .camera ? "the camera" : type == .microphone ? "the microphone" : "the camera and microphone")")
        let media: [AVMediaType] = type == .camera ? [.video] : type == .microphone ? [.audio] : [.video, .audio]
        let shut = media.contains { [.denied, .restricted].contains(AVCaptureDevice.authorizationStatus(for: $0)) }
        if shut {
            decisionHandler(.deny)
            show(.alert, DeskText.t("browser.mediaOff"), host: origin.host, ok: "OK") { _, _ in }
            return
        }
        let name = type == .camera ? "camera" : type == .microphone ? "microphone" : "both", key = origin.host + " " + name
        if remembers(key) {
            openMedia(media) { decisionHandler($0) }
            return
        }
        let ask = DeskText.t("browser.ask." + name)
        show(.confirm, ask, host: origin.host, ok: "Allow", cancel: "Don’t Allow") { [weak self] ok, _ in
            guard ok, let self else { decisionHandler(.deny); return }
            self.remember(key, host: origin.host)
            // Once this dialog is down: iOS's answer may need another.
            DispatchQueue.main.async { self.openMedia(media) { decisionHandler($0) } }
        }
    }

    private func show(_ kind: Dialog.Kind, _ message: String, _ frame: WKFrameInfo, text: String, done: @escaping (Bool, String?) -> Void) {
        show(kind, message, host: frame.securityOrigin.host, text: text, done: done)
    }

    private func show(_ kind: Dialog.Kind, _ message: String, host: String, text: String = "", ok: String = "OK", cancel: String = "Cancel",
                      done: @escaping (Bool, String?) -> Void) {
        if let old = dialog { old.done(false, nil) }
        dialog = Dialog(kind: kind, message: message, host: host, text: text, ok: ok, cancel: cancel, done: done)
        onChange?()
    }

    // Downloads go to the desk's Downloads, which its Dock stack shows.
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                  completionHandler: @escaping @MainActor @Sendable (URL?) -> Void) {
        guard let folder = BureauHub.shared.downloads else { completionHandler(nil); return }
        let name = suggestedFilename.isEmpty ? "download" : suggestedFilename
        var url = folder.appendingPathComponent(name)
        let base = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        Self.log("download: \(url.lastPathComponent)")
        completionHandler(url)
    }

    func downloadDidFinish(_ download: WKDownload) {
        Self.log("download finished")
        BureauHub.shared.downloadFinished()
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        Self.log("download failed: \(error.localizedDescription)")
    }
}

/// A page's view: Safari's shortcuts while WebKit holds the keyboard (a field of the page in front), and the field it
/// types into for the desk's keys.
final class BureauWebView: WKWebView {
    weak var browser: BureauBrowser?

    /// Drawn at `scale` pixels per point of the page instead of the display's, which the site is told too
    /// (devicePixelRatio): WebKit's own setting for it. False when this iOS has none.
    func sharpen(_ scale: CGFloat) -> Bool {
        let set = NSSelectorFromString("_setOverrideDeviceScaleFactor:")
        guard responds(to: set), let imp = method(for: set) else { return false }
        if asked != scale {
            asked = scale
            typealias Setter = @convention(c) (AnyObject, Selector, CGFloat) -> Void
            unsafeBitCast(imp, to: Setter.self)(self, set, scale)
            BureauBrowser.log("pages drawn at \(scale)x")
        }
        return true
    }
    private var asked: CGFloat = 0

    /// WebKit's own text input while a field of the page has the keyboard: what the phone's keyboard types into.
    var textInput: UIKeyInput? {
        func find(_ v: UIView) -> UIView? {
            if v.isFirstResponder { return v }
            for s in v.subviews { if let f = find(s) { return f } }
            return nil
        }
        return find(self) as? UIKeyInput
    }

    /// While a field of the page has the keyboard, the desk hears nothing of its keys but these: Safari's shortcuts, the
    /// desk's own (⌘H, ⌘M, ⌘Q, ⌘Tab, ⌘Space) and, with Command and Control exchanged (DeskKeys), the text's and the
    /// page's, which WebKit then takes for Control's.
    override var keyCommands: [UIKeyCommand]? {
        let cmd = DeskKeys.command, shift: UIKeyModifierFlags = [cmd, .shift]
        func make(_ list: [(String, UIKeyModifierFlags)], _ action: Selector) -> [UIKeyCommand] {
            list.map { input, flags in
                let c = UIKeyCommand(input: input, modifierFlags: flags, action: action)
                c.wantsPriorityOverSystemBehavior = true
                return c
            }
        }
        var out = make([("l", cmd), ("t", cmd), ("w", cmd), ("r", cmd), ("[", cmd), ("]", cmd), ("[", shift), ("]", shift),
                        ("=", cmd), ("-", cmd), ("0", cmd), ("d", cmd), ("h", cmd), ("m", cmd), ("q", cmd), (",", cmd),
                        ("f", cmd), ("g", cmd), ("g", shift), ("n", cmd), ("n", shift), ("\t", cmd), ("\t", shift), (" ", cmd)],
                       #selector(shortcut(_:)))
        if DeskKeys.swapped {
            out += make([("c", cmd), ("x", cmd), ("v", cmd), ("a", cmd), ("z", cmd), ("z", shift), ("b", cmd), ("i", cmd), ("u", cmd)],
                        #selector(edit(_:)))
            out += [UIKeyCommand.inputLeftArrow, UIKeyCommand.inputRightArrow, UIKeyCommand.inputUpArrow, UIKeyCommand.inputDownArrow]
                .flatMap { make([($0, cmd), ($0, shift)], #selector(moveCaret(_:))) }
            out += make([("\u{8}", cmd)], #selector(deleteLine(_:)))
            out += make([("k", cmd), ("/", cmd), (".", cmd), ("j", cmd), ("e", cmd), ("k", shift), ("\r", cmd)], #selector(tellPage(_:)))
        }
        return (super.keyCommands ?? []) + out
    }

    @objc private func shortcut(_ c: UIKeyCommand) {
        let codes: [String: UInt16] = ["l": 37, "t": 17, "w": 13, "r": 15, "[": 33, "]": 30, "=": 24, "-": 27, "0": 29, "d": 2,
                                       "h": 4, "m": 46, "q": 12, ",": 43, "f": 3, "g": 5, "n": 45, "\t": 48, " ": 49]
        guard let input = c.input, let code = codes[input] else { return }
        var flags = BureauBrowser.command
        if c.modifierFlags.contains(.shift) { flags |= BureauBrowser.shift }
        BureauHub.shared.key(true, code, input, flags)
        BureauHub.shared.key(false, code, input, flags)
    }

    @objc private func edit(_ c: UIKeyCommand) {
        let shifted = c.modifierFlags.contains(.shift)
        let action: Selector
        switch c.input {
        case "c": action = #selector(UIResponderStandardEditActions.copy(_:))
        case "x": action = #selector(UIResponderStandardEditActions.cut(_:))
        case "v": action = #selector(UIResponderStandardEditActions.paste(_:))
        case "a": action = #selector(UIResponderStandardEditActions.selectAll(_:))
        case "b": action = #selector(UIResponderStandardEditActions.toggleBoldface(_:))
        case "i": action = #selector(UIResponderStandardEditActions.toggleItalics(_:))
        case "u": action = #selector(UIResponderStandardEditActions.toggleUnderline(_:))
        default:
            let undo = (textInput as? UIResponder)?.undoManager ?? undoManager
            if shifted { if undo?.canRedo == true { undo?.redo() } } else if undo?.canUndo == true { undo?.undo() }
            return
        }
        if !UIApplication.shared.sendAction(action, to: nil, from: c, for: nil) {
            BureauBrowser.log("⌘\(c.input?.uppercased() ?? "") found no field to act on")
        }
    }

    @objc private func moveCaret(_ c: UIKeyCommand) {
        let back = c.input == UIKeyCommand.inputLeftArrow || c.input == UIKeyCommand.inputUpArrow
        let line = c.input == UIKeyCommand.inputLeftArrow || c.input == UIKeyCommand.inputRightArrow
        evaluateJavaScript("getSelection().modify('\(c.modifierFlags.contains(.shift) ? "extend" : "move")','\(back ? "backward" : "forward")','\(line ? "line" : "document")boundary')",
                           completionHandler: nil)
    }

    @objc private func deleteLine(_ c: UIKeyCommand) {
        evaluateJavaScript("(function(){var s=getSelection();if(s.isCollapsed||document.activeElement.selectionStart===document.activeElement.selectionEnd)s.modify('extend','backward','lineboundary');document.execCommand('delete')})()",
                           completionHandler: nil)
    }

    /// ⌘K and the like, for the page: with the Command key, as on a Mac.
    @objc private func tellPage(_ c: UIKeyCommand) {
        let names: [String: (String, String, Int)] = ["k": ("k", "KeyK", 75), "/": ("/", "Slash", 191), ".": (".", "Period", 190),
                                                      "j": ("j", "KeyJ", 74), "e": ("e", "KeyE", 69), "\r": ("Enter", "Enter", 13)]
        guard let n = c.input.flatMap({ names[$0] }) else { return }
        evaluateJavaScript("""
        (function(){var a=document.activeElement||document.body,o={key:'\(n.0)',code:'\(n.1)',keyCode:\(n.2),which:\(n.2),metaKey:true,
        shiftKey:\(c.modifierFlags.contains(.shift)),bubbles:true,cancelable:true,composed:true};
        a.dispatchEvent(new KeyboardEvent('keydown',o));a.dispatchEvent(new KeyboardEvent('keyup',o));})()
        """, completionHandler: nil)
    }
}

// MARK: - History, Favorites, the open tabs

/// What the browser keeps between launches, in Library/Application Support/Browser: the pages visited (for the
/// address field's suggestions and Frequently Visited), Favorites, the tabs open, and the sites' icons.
@MainActor
final class BureauBrowserStore {
    static let shared = BureauBrowserStore()
    /// A site's icon arrived (the views show it).
    static let iconsChanged = Notification.Name("HengeBrowserIconsChanged")

    struct Visit: Codable {
        var url: URL
        var title: String
        var date: Date
        var count: Int
    }

    struct Favorite: Codable {
        var url: URL
        var title: String
    }

    private(set) var history: [Visit] = []
    private(set) var favorites: [Favorite] = []
    private(set) var session: [URL] = []
    private(set) var sessionActive = 0
    private var icons: [String: UIImage] = [:]
    private var fetching: Set<String> = []

    private let folder: URL = {
        let f = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Browser", isDirectory: true)
        try? FileManager.default.createDirectory(at: f.appendingPathComponent("Icons"), withIntermediateDirectories: true)
        return f
    }()

    private init() {
        let d = JSONDecoder()
        history = (try? d.decode([Visit].self, from: Data(contentsOf: folder.appendingPathComponent("history.json")))) ?? []
        favorites = (try? d.decode([Favorite].self, from: Data(contentsOf: folder.appendingPathComponent("favorites.json")))) ?? Self.defaults
        if let s = try? d.decode([String: [String]].self, from: Data(contentsOf: folder.appendingPathComponent("session.json"))) {
            session = (s["tabs"] ?? []).compactMap(URL.init(string:))
            sessionActive = Int(s["active"]?.first ?? "0") ?? 0
        }
    }

    /// The first Favorites, until some are added (⌘D on a page adds it, or takes it off).
    private static let defaults: [Favorite] = [
        ("https://www.google.com/", "Google"), ("https://www.youtube.com/", "YouTube"), ("https://fr.wikipedia.org/", "Wikipédia"),
        ("https://github.com/", "GitHub"),
    ].compactMap { u, t in URL(string: u).map { Favorite(url: $0, title: t) } }

    private func save<T: Encodable>(_ value: T, _ name: String) {
        let url = folder.appendingPathComponent(name)
        DispatchQueue.global(qos: .utility).async {
            if let data = try? JSONEncoder().encode(value) { try? data.write(to: url, options: .atomic) }
        }
    }

    func visit(_ url: URL, title: String) {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        if let i = history.firstIndex(where: { $0.url == url }) {
            history[i].count += 1
            history[i].date = Date()
            if !title.isEmpty { history[i].title = title }
        } else {
            history.append(Visit(url: url, title: title, date: Date(), count: 1))
        }
        if history.count > 3000 { history = Array(history.sorted { $0.date > $1.date }.prefix(2500)) }
        save(history, "history.json")
    }

    func matches(_ q: String, limit: Int) -> [Visit] {
        let s = q.lowercased()
        return history.filter { $0.url.absoluteString.lowercased().contains(s) || $0.title.lowercased().contains(s) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.date > $1.date }
            .prefix(limit).map { $0 }
    }

    /// The pages visited last, one per address.
    func recent(limit: Int) -> [Visit] {
        Array(history.sorted { $0.date > $1.date }.prefix(limit))
    }

    /// The sites visited most, one page per site (its last), Favorites left out.
    func frequent(limit: Int) -> [Visit] {
        var bySite: [String: Visit] = [:]
        for v in history {
            guard let host = v.url.host, !favorites.contains(where: { $0.url.host == host }) else { continue }
            if var known = bySite[host] {
                known.count += v.count
                if v.date > known.date { known.url = v.url; known.title = v.title; known.date = v.date }
                bySite[host] = known
            } else {
                bySite[host] = v
            }
        }
        return bySite.values.sorted { $0.count > $1.count }.prefix(limit).map { $0 }
    }

    func toggleFavorite(url: URL, title: String) {
        if let i = favorites.firstIndex(where: { $0.url == url }) {
            favorites.remove(at: i)
            BureauBrowser.log("favorite removed: \(url.host ?? "")")
        } else {
            favorites.append(Favorite(url: url, title: title.isEmpty ? (url.host ?? url.absoluteString) : title))
            BureauBrowser.log("favorite added: \(url.host ?? "")")
        }
        save(favorites, "favorites.json")
    }

    func saveSession(_ urls: [URL], active: Int) {
        session = urls
        sessionActive = active
        save(["tabs": urls.map(\.absoluteString), "active": ["\(active)"]], "session.json")
    }

    // MARK: icons

    private func iconFile(_ host: String) -> URL { folder.appendingPathComponent("Icons/\(host).png") }

    /// A site's icon (its touch icon, else its favicon), from the disk or fetched once.
    func icon(for url: URL?) -> UIImage? {
        guard let host = url?.host else { return nil }
        if let i = icons[host] { return i }
        if let i = UIImage(contentsOfFile: iconFile(host).path) {
            icons[host] = i
            return i
        }
        if let url { fetchIcon(for: url, from: nil, done: nil) }
        return nil
    }

    func fetchIcon(for url: URL, from web: WKWebView?, done: (() -> Void)?) {
        guard let host = url.host, icons[host] == nil, !fetching.contains(host) else { return }
        fetching.insert(host)
        let fallback = [URL(string: "https://\(host)/apple-touch-icon.png"), URL(string: "https://\(host)/favicon.ico")].compactMap { $0 }
        func tryFetch(_ candidates: [URL]) {
            guard let first = candidates.first else { fetching.remove(host); return }
            URLSession.shared.dataTask(with: first) { data, response, _ in
                let ok = (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false
                let image = ok ? data.flatMap(UIImage.init(data:)) : nil
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        if let image, image.size.width >= 16 {
                            self.icons[host] = image
                            if let png = image.pngData() { try? png.write(to: self.iconFile(host)) }
                            self.fetching.remove(host)
                            done?()
                            NotificationCenter.default.post(name: Self.iconsChanged, object: nil)
                        } else {
                            tryFetch(Array(candidates.dropFirst()))
                        }
                    }
                }
            }.resume()
        }
        guard let web else { tryFetch(fallback); return }
        // The page's own declared icons first, the largest touch icon before the favicon.
        let js = """
        (function(){var b=null,bs=0;document.querySelectorAll('link[rel~="icon"],link[rel="apple-touch-icon"],link[rel="apple-touch-icon-precomposed"]').forEach(function(l){
        var s=parseInt((l.sizes&&l.sizes.value||'').split('x')[0])||(l.rel.indexOf('apple')>=0?180:32);if(s>bs&&!/\\.svg/.test(l.href)){b=l.href;bs=s;}});return b;})()
        """
        web.evaluateJavaScript(js) { result, _ in
            MainActor.assumeIsolated {
                let declared = (result as? String).flatMap(URL.init(string:))
                tryFetch((declared.map { [$0] } ?? []) + fallback)
            }
        }
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { i >= 0 && i < count ? self[i] : nil }
}
