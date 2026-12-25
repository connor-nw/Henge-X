import UIKit

/// Henge X's Settings as a window of the desk, laid out as macOS's System Settings (measured on a Mac, 2026-12-17): a
/// full-height sidebar under the traffic lights with a search field, Henge X's own row and the panes with their
/// icons; a toolbar with back and forward and the pane's name; the pane in rounded groups, General opening on a
/// header and rows that lead to sub-panes. The icons are the Mac's own panes' when the Mac copied them in
/// (DeskIcons.own("pane-…"), ~/Downloads/icones-mac.sh), a symbol otherwise. The desk draws it (BureauSettingsView)
/// and gives it its clicks, drags, scrolls and keys, in the window's points from its top left. What needs iOS (a
/// photo, a file, the JIT set-up, sharing the log) opens on the iPhone (BureauHub.phoneAction).
@MainActor
final class BureauSettings {
    enum Page: Int, CaseIterable {
        case general, appearance, wallpaper, apps, passwords, jit, memory, log
        /// General's sub-panes.
        case about, language

        static let sidebar: [[Page]] = [[.general, .appearance, .wallpaper], [.apps, .passwords, .jit], [.memory, .log]]

        var title: String {
            switch self {
            case .general: return DeskText.t("General")
            case .appearance: return DeskText.t("Appearance")
            case .wallpaper: return DeskText.t("Wallpaper")
            case .apps: return DeskText.t("Apps")
            case .passwords: return DeskText.t("Passwords")
            case .jit: return DeskText.t("JIT")
            case .memory: return DeskText.t("Memory")
            case .log: return DeskText.t("Log")
            case .about: return DeskText.t("About")
            case .language: return DeskText.t("Language & Region")
            }
        }

        /// The sidebar's pane a sub-pane belongs to.
        var parent: Page { self == .about || self == .language ? .general : self }

        /// Its icon: the Mac's own pane's that looks the part, else a symbol on a coloured rounded square.
        var pane: String {
            switch self {
            case .general: return "pane-general"
            case .appearance: return "pane-appearance"
            case .wallpaper: return "pane-wallpaper"
            case .apps: return "pane-desktop"
            case .passwords: return "pane-passwords"
            case .jit: return "pane-vpn"
            case .memory: return "pane-storage"
            case .log: return "pane-list"
            case .about: return "pane-about"
            case .language: return "pane-language"
            }
        }

        var symbol: (name: String, color: UIColor) {
            switch self {
            case .general: return ("gearshape.fill", UIColor(red: 0.55, green: 0.56, blue: 0.60, alpha: 1))
            case .appearance: return ("circle.lefthalf.filled", UIColor(white: 0.12, alpha: 1))
            case .wallpaper: return ("photo.fill", UIColor(red: 0.20, green: 0.62, blue: 0.96, alpha: 1))
            case .apps: return ("dock.rectangle", UIColor(white: 0.12, alpha: 1))
            case .passwords: return ("key.fill", UIColor(red: 0.55, green: 0.56, blue: 0.60, alpha: 1))
            case .jit: return ("network", UIColor(red: 0.20, green: 0.48, blue: 0.96, alpha: 1))
            case .memory: return ("internaldrive.fill", UIColor(red: 0.55, green: 0.56, blue: 0.60, alpha: 1))
            case .log: return ("list.bullet", UIColor(red: 0.55, green: 0.56, blue: 0.60, alpha: 1))
            case .about: return ("laptopcomputer", UIColor(red: 0.55, green: 0.56, blue: 0.60, alpha: 1))
            case .language: return ("globe", UIColor(red: 0.20, green: 0.48, blue: 0.96, alpha: 1))
            }
        }
    }

    enum Action {
        case page(Page), back, forward
        case language(String), appearance(DeskTheme.Appearance), glass
        case wallpaper(String), addPhoto
        case selectApp(Int), addApp, removeApp
        case setUpJIT, shareLog, deletePasswords
    }

    /// What the pane shows, in the window's points from its top left before scrolling.
    enum Item {
        case header(page: Page, title: String, text: String, frame: CGRect)
        case group(CGRect)
        case section(String, CGRect)
        case row(label: String, value: String?, icon: UIImage?, pane: Page?, checked: Bool, selected: Bool, chevron: Bool,
                 separator: Bool, frame: CGRect)
        case button(String, CGRect)
        case mode(DeskTheme.Appearance, selected: Bool, frame: CGRect)
        case glassPreview(CGRect)
        case slider(value: CGFloat, frame: CGRect)
        case tile(id: String, name: String, selected: Bool, frame: CGRect)
        case addTile(String, CGRect)
        case current(id: String, name: String, note: String?, frame: CGRect)
        case plusMinus(plus: CGRect, minus: CGRect, minusEnabled: Bool)
        case footnote(String, CGRect)
    }

    static let sidebarWidth: CGFloat = 250
    static let toolbarHeight: CGFloat = 52
    static let search = CGRect(x: 10, y: 46, width: sidebarWidth - 20, height: 28)
    static let account = CGRect(x: 10, y: 82, width: sidebarWidth - 20, height: 50)
    static let sidebarTop: CGFloat = 146
    static let sidebarRow: CGFloat = 32
    static let pad: CGFloat = 20

    private(set) var page: Page = .general
    private var history: [Page] = [.general]
    private var at = 0
    private(set) var scroll: CGFloat = 0
    /// The pane's height as last laid out, to scroll it no further.
    private var contentHeight: CGFloat = 0
    private(set) var selectedApp: Int?
    private var sliding: CGRect?
    /// The button that deletes the passwords' copy was pressed once: it says so, and the next press does it.
    private var deletingPasswords = false
    private var appIcons: [URL: UIImage] = [:]
    /// What is typed in the search field: the sidebar keeps the panes whose names have it.
    private(set) var query = ""
    var onChange: (() -> Void)?

    var canGoBack: Bool { at > 0 }
    var canGoForward: Bool { at < history.count - 1 }

    var macApps: [MacApp] { MacAppsStore.shared.apps.filter { $0.url.pathExtension.lowercased() == "app" } }

    /// A row of Settings › Apps: a Mac app brought in, or World of Warcraft when it is on this iPhone.
    enum AppRow {
        case mac(MacApp), game
        var name: String { if case .mac(let a) = self { return a.name } else { return "World of Warcraft" } }
        var sizeKey: String { if case .mac(let a) = self { return a.url.path } else { return "wow" } }
    }

    /// The Mac apps, then the game: everything in the Dock that can be taken off this iPhone.
    var appRows: [AppRow] { macApps.map(AppRow.mac) + (WoWFiles.installed ? [.game] : []) }

    private var gameIcon: UIImage?

    private func icon(_ url: URL) -> UIImage? {
        if let i = appIcons[url] { return i }
        let i = BureauUIView.appIcon(url)
        appIcons[url] = i
        return i
    }

    // MARK: layout

    /// The sidebar's panes (those the search keeps), with their rows: groups a little apart, as System Settings'.
    func sidebarRows() -> [(page: Page, frame: CGRect)] {
        var out: [(page: Page, frame: CGRect)] = []
        var y = Self.sidebarTop
        let q = query.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        for group in Page.sidebar {
            let kept = group.filter {
                q.isEmpty || $0.title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).contains(q)
            }
            guard !kept.isEmpty else { continue }
            for p in kept {
                out.append((page: p, frame: CGRect(x: 10, y: y, width: Self.sidebarWidth - 20, height: Self.sidebarRow)))
                y += Self.sidebarRow
            }
            y += 12
        }
        return out
    }

    static func backButton() -> CGRect { CGRect(x: sidebarWidth + 10, y: 9, width: 36, height: 34) }
    static func forwardButton() -> CGRect { CGRect(x: sidebarWidth + 46, y: 9, width: 36, height: 34) }

    private static func textHeight(_ text: String, size: CGFloat, width: CGFloat) -> CGFloat {
        ceil((text as NSString).boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                             options: [.usesLineFragmentOrigin],
                                             attributes: [.font: UIFont.systemFont(ofSize: size)], context: nil).height)
    }

    private typealias Row = (label: String, value: String?, pane: Page?, checked: Bool, chevron: Bool)

    /// The pane's items for a window of this size (y from the window's top, before scrolling).
    func items(size: CGSize) -> [Item] {
        let x = Self.sidebarWidth + Self.pad, w = max(size.width - x - Self.pad, 200)
        var y = Self.toolbarHeight + 10
        var out: [Item] = []

        func footnote(_ text: String) {
            let h = Self.textHeight(text, size: 11.5, width: w - 8)
            out.append(.footnote(text, CGRect(x: x + 4, y: y + 2, width: w - 8, height: h)))
            y += h + 16
        }
        func section(_ text: String) {
            out.append(.section(text, CGRect(x: x + 4, y: y, width: w, height: 20)))
            y += 26
        }
        func rows(_ list: [Row], height: CGFloat = 44) {
            let box = CGRect(x: x, y: y, width: w, height: CGFloat(max(list.count, 1)) * height)
            out.append(.group(box))
            for (i, r) in list.enumerated() {
                out.append(.row(label: r.label, value: r.value, icon: nil, pane: r.pane, checked: r.checked, selected: false,
                                chevron: r.chevron, separator: i < list.count - 1,
                                frame: CGRect(x: x, y: y + CGFloat(i) * height, width: w, height: height)))
            }
            y += box.height + 12
        }

        switch page {
        case .general:
            let text = DeskText.t("general.description")
            let th = Self.textHeight(text, size: 12.5, width: w - 74)
            let box = CGRect(x: x, y: y, width: w, height: 122 + th)
            out.append(.group(box))
            out.append(.header(page: .general, title: DeskText.t("General"), text: text, frame: box))
            y += box.height + 12
            rows([(label: DeskText.t("About"), value: nil, pane: .about, checked: false, chevron: true)])
            rows([(label: DeskText.t("Language & Region"), value: nil, pane: .language, checked: false, chevron: true)])

        case .about:
            let info = ProcessInfo.processInfo.operatingSystemVersion
            let version = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "–"
            let build = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? ""
            let ios = "\(info.majorVersion).\(info.minorVersion)" + (info.patchVersion > 0 ? ".\(info.patchVersion)" : "")
            rows([(label: "Zereth", value: build.isEmpty ? version : "\(version) (\(build))", pane: nil, checked: false, chevron: false),
                  (label: "iOS", value: ios, pane: nil, checked: false, chevron: false),
                  (label: DeskText.t("Model"), value: HengeLog.deviceModel, pane: nil, checked: false, chevron: false),
                  (label: DeskText.t("Memory limit"), value: ByteText.string(UInt64(Entitlements.memoryLimitAtLaunch)), pane: nil,
                   checked: false, chevron: false)])
            footnote(DeskText.t("about.credits"))

        case .language:
            section(DeskText.t("Language"))
            var list: [Row] = []
            for l in DeskText.languages {
                list.append((label: l.name, value: nil, pane: nil, checked: l.id == DeskText.language, chevron: false))
            }
            rows(list, height: 36)
            footnote(DeskText.t("language.note"))

        case .appearance:
            // The appearance mode, then Liquid Glass with its preview and slider, in one group, as macOS's.
            let modeH: CGFloat = 96, pw = min(380, w * 0.62)
            let preview = CGRect(x: x + w - pw - 14, y: y + modeH + 14, width: pw, height: 170)
            let box = CGRect(x: x, y: y, width: w, height: modeH + 14 + preview.height + 52)
            out.append(.group(box))
            out.append(.row(label: DeskText.t("Appearance mode"), value: nil, icon: nil, pane: nil, checked: false, selected: false,
                            chevron: false, separator: true, frame: CGRect(x: x, y: y, width: w, height: modeH)))
            for (i, a) in [DeskTheme.Appearance.light, .dark, .auto].enumerated() {
                let tw: CGFloat = 72
                let f = CGRect(x: x + w - 14 - CGFloat(3 - i) * (tw + 12) + 12, y: y + 12, width: tw, height: 72)
                out.append(.mode(a, selected: DeskTheme.appearance == a, frame: f))
            }
            out.append(.row(label: DeskText.t("Liquid Glass"), value: nil, icon: nil, pane: nil, checked: false, selected: false,
                            chevron: false, separator: false, frame: CGRect(x: x, y: y + modeH + 4, width: w * 0.3, height: 32)))
            out.append(.glassPreview(preview))
            out.append(.slider(value: DeskTheme.glass, frame: CGRect(x: preview.minX, y: preview.maxY + 12, width: preview.width, height: 28)))
            y += box.height + 6
            footnote(DeskText.t("glass.footnote") + " " + DeskText.t("appearance.auto.note"))

        case .wallpaper:
            let id = DeskTheme.currentID
            let name = id == DeskTheme.photoID ? DeskText.t("Photo") : id == DeskTheme.deviceID ? DeskText.t("iPhone") : DeskText.t(id)
            let top = CGRect(x: x, y: y, width: w, height: 112)
            out.append(.group(top))
            out.append(.current(id: id, name: name, note: id == DeskTheme.deviceID ? DeskText.t("wallpaper.iphone.note") : nil, frame: top))
            y += top.height + 18
            let cols = 4, gap: CGFloat = 14
            let tw = floor((w - CGFloat(cols - 1) * gap) / CGFloat(cols)), th = (tw * 10 / 16).rounded()
            func tiles(_ list: [(id: String, name: String)], add: String? = nil) {
                var n = 0
                for t in list {
                    let f = CGRect(x: x + CGFloat(n % cols) * (tw + gap), y: y + CGFloat(n / cols) * (th + 30), width: tw, height: th)
                    out.append(.tile(id: t.id, name: t.name, selected: t.id == id, frame: f))
                    n += 1
                }
                if let add {
                    let f = CGRect(x: x + CGFloat(n % cols) * (tw + gap), y: y + CGFloat(n / cols) * (th + 30), width: tw, height: th)
                    out.append(.addTile(add, f))
                    n += 1
                }
                y += CGFloat((n + cols - 1) / cols) * (th + 30) + 10
            }
            if DeskTheme.hasDevice {
                section(DeskText.t("iPhone"))
                tiles([(id: DeskTheme.deviceID, name: DeskText.t("iPhone"))])
            }
            section(DeskText.t("Zereth"))
            var bundled: [(id: String, name: String)] = []
            for wp in DeskTheme.wallpapers where wp.id != DeskTheme.deviceID { bundled.append((id: wp.id, name: DeskText.t(wp.id))) }
            tiles(bundled)
            section(DeskText.t("Your Photos"))
            let photo = FileManager.default.fileExists(atPath: DeskTheme.photoURL.path)
            tiles(photo ? [(id: DeskTheme.photoID, name: DeskText.t("Photo"))] : [], add: DeskText.t("Add Photo…"))
            footnote(DeskText.t("opens.iphone"))

        case .apps:
            section(DeskText.t("Apps in the Dock"))
            let apps = appRows
            let rowH: CGFloat = 44
            let listH = max(rowH, CGFloat(apps.count) * rowH)
            let box = CGRect(x: x, y: y, width: w, height: listH + 30)
            out.append(.group(box))
            if apps.isEmpty {
                out.append(.row(label: DeskText.t("No Mac apps"), value: nil, icon: nil, pane: nil, checked: false, selected: false,
                                chevron: false, separator: true, frame: CGRect(x: x, y: y, width: w, height: rowH)))
            }
            let sizes = MacAppsStore.shared.sizes
            for (i, a) in apps.enumerated() {
                let image: UIImage?
                switch a {
                case .mac(let m): image = icon(m.url)
                case .game:
                    if gameIcon == nil { gameIcon = BureauUIView.gameIcon() }
                    image = gameIcon
                }
                out.append(.row(label: a.name, value: sizes[a.sizeKey].map { ByteText.string($0) }, icon: image, pane: nil,
                                checked: false, selected: selectedApp == i, chevron: false, separator: true,
                                frame: CGRect(x: x, y: y + CGFloat(i) * rowH, width: w, height: rowH)))
            }
            out.append(.plusMinus(plus: CGRect(x: x + 8, y: y + listH + 4, width: 24, height: 22),
                                  minus: CGRect(x: x + 34, y: y + listH + 4, width: 24, height: 22),
                                  minusEnabled: selectedApp.map { $0 < apps.count } ?? false))
            y += box.height + 6
            var note = DeskText.t("apps.footnote") + " " + DeskText.t("opens.iphone")
            if let busy = MacAppsStore.shared.busy { note += "\n" + busy }
            if let problem = MacAppsStore.shared.problem { note += "\n" + problem }
            footnote(note)

        case .passwords:
            let store = BureauPasswords.shared, all = store.entries
            if let date = store.date, !all.isEmpty {
                rows([(label: DeskText.t("Logins"), value: "\(all.filter(\.hasPassword).count)", pane: nil, checked: false, chevron: false),
                      (label: DeskText.t("With a verification code"), value: "\(all.filter(\.hasCode).count)", pane: nil, checked: false, chevron: false),
                      (label: DeskText.t("Copied on"), value: date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: DeskText.locale)),
                       pane: nil, checked: false, chevron: false)])
                out.append(.button(DeskText.t(deletingPasswords ? "Click again to delete" : "Delete This Copy"),
                                   CGRect(x: x + w - 240, y: y, width: 240, height: 28)))
                y += 40
            } else {
                rows([(label: DeskText.t("No passwords"), value: nil, pane: nil, checked: false, chevron: false)])
            }
            footnote(DeskText.t("passwords.howto"))
            footnote(DeskText.t("passwords.footnote"))

        case .jit:
            let source: String
            if !JITPairingFileStore.exists {
                source = DeskText.t("None")
            } else if case .onDevice? = JITPairingFileStore.source {
                source = DeskText.t("Made on this iPhone")
            } else {
                source = DeskText.t("Imported")
            }
            rows([(label: DeskText.t("Pairing file"), value: source, pane: nil, checked: false, chevron: false)])
            out.append(.button(DeskText.t("Set Up JIT…"), CGRect(x: x + w - 160, y: y, width: 160, height: 28)))
            y += 40
            footnote(DeskText.t("jit.footnote") + " " + DeskText.t("opens.iphone"))

        case .memory:
            rows([(label: DeskText.t("Extended addressing"), value: DeskText.t(Entitlements.extendedAddressing ? "On" : "Off"),
                   pane: nil, checked: false, chevron: false),
                  (label: DeskText.t("Increased memory limit"), value: DeskText.t(Entitlements.increasedMemory ? "On" : "Off"),
                   pane: nil, checked: false, chevron: false),
                  (label: DeskText.t("Memory limit"), value: ByteText.string(UInt64(Entitlements.memoryLimitAtLaunch)),
                   pane: nil, checked: false, chevron: false)])
            footnote(DeskText.t("memory.footnote"))

        case .log:
            let size = (try? HengeLog.logFileURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            rows([(label: "henge.log", value: ByteText.string(UInt64(size)), pane: nil, checked: false, chevron: false)])
            out.append(.button(DeskText.t("Share henge.log…"), CGRect(x: x + w - 180, y: y, width: 180, height: 28)))
            y += 40
            footnote(DeskText.t("log.footnote") + " " + DeskText.t("opens.iphone"))
        }
        contentHeight = y + 10
        return out
    }

    // MARK: input

    private func action(at p: CGPoint, size: CGSize) -> (Action, CGRect)? {
        if p.x < Self.sidebarWidth {
            for r in sidebarRows() where r.frame.contains(p) { return (Action.page(r.page), CGRect.zero) }
            return nil
        }
        if p.y < Self.toolbarHeight {
            if Self.backButton().contains(p) { return (Action.back, CGRect.zero) }
            if Self.forwardButton().contains(p) { return (Action.forward, CGRect.zero) }
            return nil
        }
        let c = CGPoint(x: p.x, y: p.y + scroll)
        for item in items(size: size) {
            switch item {
            case .row(let label, _, _, let pane, _, _, _, _, let f) where f.contains(c):
                if let pane { return (Action.page(pane), f) }
                if page == .language, let l = DeskText.languages.first(where: { $0.name == label }) { return (Action.language(l.id), f) }
                if page == .apps, let i = appRows.firstIndex(where: { $0.name == label }) { return (Action.selectApp(i), f) }
            case .mode(let a, _, let f) where f.insetBy(dx: -4, dy: -4).contains(c): return (Action.appearance(a), f)
            case .slider(_, let f) where f.insetBy(dx: -6, dy: -6).contains(c): return (Action.glass, f)
            case .tile(let id, _, _, let f) where f.insetBy(dx: -3, dy: -3).contains(c): return (Action.wallpaper(id), f)
            case .addTile(_, let f) where f.contains(c): return (Action.addPhoto, f)
            case .plusMinus(let plus, let minus, _):
                if plus.contains(c) { return (Action.addApp, plus) }
                if minus.contains(c) { return (Action.removeApp, minus) }
            case .button(_, let f) where f.contains(c): return (page == .jit ? Action.setUpJIT : page == .passwords ? Action.deletePasswords : Action.shareLog, f)
            default: break
            }
        }
        return nil
    }

    /// A press, drag (type 6) or release in the window, from its top left (desk points).
    func mouse(_ type: Int32, at p: CGPoint, size: CGSize) {
        if type == 6 || type == 2 {
            if let f = sliding { setGlass(at: p.x, in: f) }
            if type == 2 { sliding = nil }
            return
        }
        guard type == 1, let hit = action(at: p, size: size) else { return }
        let (a, f) = hit
        switch a {
        case .page(let pg): go(pg)
        case .back:
            guard canGoBack else { return }
            at -= 1
            show(history[at])
        case .forward:
            guard canGoForward else { return }
            at += 1
            show(history[at])
        case .language(let id): DeskText.setLanguage(id)
        case .appearance(let mode): DeskTheme.setAppearance(mode)
        case .glass:
            sliding = f
            setGlass(at: p.x, in: f)
        case .wallpaper(let id): DeskTheme.setWallpaper(id)
        case .addPhoto: NotificationCenter.default.post(name: BureauHub.phoneAction, object: "photo")
        case .selectApp(let i): selectedApp = i
        case .addApp: NotificationCenter.default.post(name: BureauHub.phoneAction, object: "app")
        case .removeApp:
            let rows = appRows
            guard let i = selectedApp, i < rows.count else { return }
            switch rows[i] {
            case .mac(let app):
                BureauHub.log("Settings: removes \(app.name)")
                BureauHub.shared.quitApp(at: app.url) // it can't keep running from what is deleted
                MacAppsStore.shared.delete(app)
                selectedApp = nil
            case .game:
                // Tens of gigabytes to copy again from the Mac: the iPhone asks first.
                BureauHub.log("Settings: asks before removing World of Warcraft")
                NotificationCenter.default.post(name: BureauHub.phoneAction, object: "deleteGame")
            }
        case .setUpJIT: NotificationCenter.default.post(name: BureauHub.phoneAction, object: "jit")
        case .deletePasswords:
            if deletingPasswords { BureauPasswords.shared.delete() }
            deletingPasswords.toggle()
        case .shareLog: NotificationCenter.default.post(name: BureauHub.phoneAction, object: "log")
        }
        onChange?()
    }

    /// A key, while Settings is in front: it goes to the search field (delete, escape to empty it, return to open the
    /// first pane found).
    func key(_ down: Bool, code: UInt16, chars: String) {
        guard down else { return }
        switch code {
        case 51:
            if !query.isEmpty { query.removeLast() }
        case 53:
            query = ""
        case 36, 76:
            if !query.isEmpty, let first = sidebarRows().first { go(first.page) }
        default:
            let printable = String(chars.unicodeScalars.filter { $0.value >= 32 && $0.value != 127 && !(0xF700...0xF8FF).contains($0.value) })
            guard !printable.isEmpty else { return }
            query += printable
        }
        onChange?()
    }

    /// The slider's track runs between its two little icons.
    static func track(_ f: CGRect) -> CGRect { CGRect(x: f.minX + 30, y: f.midY - 2, width: f.width - 60, height: 4) }

    private func setGlass(at x: CGFloat, in f: CGRect) {
        let t = Self.track(f)
        let v = min(max((x - t.minX) / max(t.width, 1), 0), 1)
        DeskTheme.setGlass(Double((v * 20).rounded() / 20))
        onChange?()
    }

    func go(_ p: Page) {
        guard p != page else { return }
        history = Array(history.prefix(at + 1)) + [p]
        at = history.count - 1
        show(p)
    }

    private func show(_ p: Page) {
        page = p
        scroll = 0
        selectedApp = nil
        deletingPasswords = false
        if p == .apps { MacAppsStore.shared.reload(measuring: true) }
        onChange?()
    }

    func scroll(by dy: CGFloat, visible: CGFloat) {
        scroll = min(max(scroll + dy, 0), max(contentHeight - visible, 0))
        onChange?()
    }
}
