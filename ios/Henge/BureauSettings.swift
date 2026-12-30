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
        case wifi, battery, general, appearance, dock, wallpaper, displays, apps, passwords, keyboard
        /// General's sub-panes: a Mac's, then what is Zereth's own.
        case about, update, storage, language, jit, memory, log

        static let sidebar: [[Page]] = [[.wifi, .battery], [.general, .appearance, .dock, .displays, .wallpaper], [.apps, .passwords], [.keyboard]]

        var title: String {
            switch self {
            case .wifi: return "Wi-Fi"
            case .battery: return DeskText.t("Battery")
            case .general: return DeskText.t("General")
            case .appearance: return DeskText.t("Appearance")
            case .dock: return DeskText.t("Desktop & Dock")
            case .wallpaper: return DeskText.t("Wallpaper")
            case .displays: return DeskText.t("Displays")
            case .apps: return DeskText.t("Apps")
            case .passwords: return DeskText.t("Passwords")
            case .keyboard: return DeskText.t("Keyboard")
            case .about: return DeskText.t("About")
            case .update: return DeskText.t("Software Update")
            case .storage: return DeskText.t("Storage")
            case .language: return DeskText.t("Language & Region")
            case .jit: return DeskText.t("JIT")
            case .memory: return DeskText.t("Memory")
            case .log: return DeskText.t("Log")
            }
        }

        /// The sidebar's pane a sub-pane belongs to.
        var parent: Page { [.about, .update, .storage, .language, .jit, .memory, .log].contains(self) ? .general : self }

        /// Its icon: the Mac's own pane's (icones-mac.sh), else a symbol on a coloured tile.
        var pane: String {
            switch self {
            case .wifi: return "pane-wifi"
            case .battery: return "pane-energy" // a Mac has no file for it: drawn
            case .general: return "pane-general"
            case .appearance: return "pane-appearance"
            case .dock: return "pane-desktop"
            case .wallpaper: return "pane-wallpaper"
            case .displays: return "pane-displays"
            case .apps: return "pane-apps"
            case .passwords: return "pane-passwords"
            case .keyboard: return "pane-keyboard"
            case .about: return "pane-about"
            case .update: return "pane-update"
            case .storage: return "pane-storage"
            case .language: return "pane-language"
            case .jit: return "pane-vpn"
            case .memory: return "pane-memory"
            case .log: return "pane-list"
            }
        }

        var symbol: (name: String, color: UIColor) {
            let grey = UIColor(red: 0.55, green: 0.56, blue: 0.60, alpha: 1), blue = UIColor(red: 0.20, green: 0.48, blue: 0.96, alpha: 1)
            let black = UIColor(white: 0.12, alpha: 1)
            switch self {
            case .wifi: return ("wifi", blue)
            case .battery: return ("battery.100percent", UIColor(red: 0.20, green: 0.78, blue: 0.35, alpha: 1))
            case .general: return ("gearshape.fill", grey)
            case .appearance: return ("circle.lefthalf.filled", black)
            case .dock: return ("dock.rectangle", black)
            case .wallpaper: return ("photo.fill", UIColor(red: 0.20, green: 0.72, blue: 0.88, alpha: 1))
            case .displays: return ("sun.max.fill", blue)
            case .apps: return ("square.grid.3x3.fill", grey)
            case .passwords: return ("key.fill", grey)
            case .keyboard: return ("keyboard.fill", grey)
            case .about: return ("laptopcomputer", grey)
            case .update: return ("gear.badge", grey)
            case .storage: return ("internaldrive.fill", grey)
            case .language: return ("globe", blue)
            case .jit: return ("network", blue)
            case .memory: return ("memorychip", grey)
            case .log: return ("list.bullet", grey)
            }
        }
    }

    /// What a slider sets, and what a switch turns on.
    enum Slide { case glass, dockSize }
    enum Switch { case bounces, dots, swappedKeys }

    enum Action {
        case page(Page), back, forward
        case language(String), appearance(DeskTheme.Appearance), slide(Slide), flip(Switch), phone
        case wallpaper(String), addPhoto
        case selectApp(Int), addApp, removeApp
        case setUpJIT, shareLog, deletePasswords, update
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
        case slider(Slide, value: CGFloat, frame: CGRect)
        case toggle(Switch, on: Bool, frame: CGRect)
        /// A volume's bar: each part's share and colour.
        case bar([(share: CGFloat, color: UIColor, name: String)], CGRect)
        case tile(id: String, name: String, selected: Bool, frame: CGRect)
        case addTile(String, CGRect)
        case current(id: String, name: String, note: String?, frame: CGRect)
        case plusMinus(plus: CGRect, minus: CGRect, minusEnabled: Bool)
        case footnote(String, CGRect)
    }

    // Measured on a Mac (2026-12-27): the sidebar 271 points wide, the search field under the traffic lights, then the
    // account; rows of 32; the pane's groups 20 points in, 12 under the toolbar, corners of 12.
    static let sidebarWidth: CGFloat = 271
    static let toolbarHeight: CGFloat = 52
    static let search = CGRect(x: 10, y: 61, width: sidebarWidth - 21, height: 28)
    static let account = CGRect(x: 10, y: 98, width: sidebarWidth - 21, height: 46)
    static let sidebarTop: CGFloat = 158
    static let sidebarRow: CGFloat = 32
    static let pad: CGFloat = 20

    private(set) var page: Page = .general
    private var history: [Page] = [.general]
    private var at = 0
    private(set) var scroll: CGFloat = 0
    /// The pane's height as last laid out, to scroll it no further.
    private var contentHeight: CGFloat = 0
    private(set) var selectedApp: Int?
    private var sliding: (Slide, CGRect)?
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
                out.append((page: p, frame: CGRect(x: 10, y: y, width: Self.sidebarWidth - 21, height: Self.sidebarRow)))
                y += Self.sidebarRow
            }
            y += 13
        }
        return out
    }

    static func backButton() -> CGRect { CGRect(x: sidebarWidth + 8, y: 8, width: 36, height: 36) }
    static func forwardButton() -> CGRect { CGRect(x: sidebarWidth + 44, y: 8, width: 36, height: 36) }

    private static func textHeight(_ text: String, size: CGFloat, width: CGFloat) -> CGFloat {
        ceil((text as NSString).boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                             options: [.usesLineFragmentOrigin],
                                             attributes: [.font: UIFont.systemFont(ofSize: size)], context: nil).height)
    }

    private typealias Row = (label: String, value: String?, pane: Page?, checked: Bool, chevron: Bool)

    /// The pane's items for a window of this size (y from the window's top, before scrolling).
    func items(size: CGSize) -> [Item] {
        let x = Self.sidebarWidth + Self.pad, w = max(size.width - x - Self.pad, 200)
        var y = Self.toolbarHeight + 12
        var out: [Item] = []

        func footnote(_ text: String) {
            let h = Self.textHeight(text, size: 11.5, width: w - 8)
            out.append(.footnote(text, CGRect(x: x + 4, y: y + 2, width: w - 8, height: h)))
            y += h + 16
        }
        func section(_ text: String) {
            out.append(.section(text, CGRect(x: x + 10, y: y + 4, width: w, height: 20)))
            y += 30
        }
        func rows(_ list: [Row]) {
            let height: CGFloat = list.contains { $0.pane != nil } ? 49 : 40
            let box = CGRect(x: x, y: y, width: w, height: CGFloat(max(list.count, 1)) * height)
            out.append(.group(box))
            for (i, r) in list.enumerated() {
                out.append(.row(label: r.label, value: r.value, icon: nil, pane: r.pane, checked: r.checked, selected: false,
                                chevron: r.chevron, separator: i < list.count - 1,
                                frame: CGRect(x: x, y: y + CGFloat(i) * height, width: w, height: height)))
            }
            y += box.height + 10
        }
        /// Rows with a switch each.
        func toggles(_ list: [(String, Switch, Bool)]) {
            let box = CGRect(x: x, y: y, width: w, height: CGFloat(list.count) * 40)
            out.append(.group(box))
            for (i, r) in list.enumerated() {
                let f = CGRect(x: x, y: y + CGFloat(i) * 40, width: w, height: 40)
                out.append(.row(label: r.0, value: nil, icon: nil, pane: nil, checked: false, selected: false, chevron: false,
                                separator: i < list.count - 1, frame: f))
                out.append(.toggle(r.1, on: r.2, frame: CGRect(x: f.maxX - 10 - 36, y: f.midY - 8, width: 36, height: 16)))
            }
            y += box.height + 10
        }
        func row(_ label: String, _ value: String?) -> Row { (label: label, value: value, pane: nil, checked: false, chevron: false) }

        switch page {
        case .wifi:
            rows([row("Wi-Fi", DeskText.t(DeskTheme.network.wifi ? "Connected" : "Not Connected"))])
            out.append(.button(DeskText.t("iPhone Settings…"), CGRect(x: x + w - 190, y: y, width: 190, height: 28)))
            y += 40
            footnote(DeskText.t("wifi.footnote"))

        case .battery:
            let level = UIDevice.current.batteryLevel, state = UIDevice.current.batteryState
            let power = state == .charging ? "Charging" : state == .full ? "Charged" : "On battery"
            rows([row(DeskText.t("Battery Level"), level < 0 ? "–" : "\(Int((level * 100).rounded())) %"),
                  row(DeskText.t("Power Source"), DeskText.t(power)),
                  row(DeskText.t("Low Power Mode"), DeskText.t(ProcessInfo.processInfo.isLowPowerModeEnabled ? "On" : "Off"))])

        case .displays:
            let hub = BureauHub.shared, screen = hub.display
            let px = hub.external ? (screen?.currentMode?.size ?? screen?.nativeBounds.size ?? .zero) : (screen?.nativeBounds.size ?? .zero)
            rows([row(DeskText.t("Display"), DeskText.t(hub.external ? "External Display" : "iPhone")),
                  row(DeskText.t("Resolution"), "\(Int(max(px.width, px.height))) × \(Int(min(px.width, px.height)))"),
                  row(DeskText.t("Looks like"), "\(Int(hub.size.width)) × \(Int(hub.size.height))"),
                  row(DeskText.t("Refresh Rate"), "\(screen?.maximumFramesPerSecond ?? 60) Hz")])

        case .dock:
            section("Dock")
            let size = CGRect(x: x, y: y, width: w, height: 70)
            out.append(.group(size))
            out.append(.row(label: DeskText.t("Size"), value: nil, icon: nil, pane: nil, checked: false, selected: false, chevron: false,
                            separator: false, frame: CGRect(x: x, y: y + 2, width: w * 0.3, height: 32)))
            let all = DeskTheme.dockSizes
            out.append(.slider(.dockSize, value: (DeskTheme.dockSize - all.lowerBound) / (all.upperBound - all.lowerBound),
                               frame: CGRect(x: x + 10, y: y + 28, width: w - 20, height: 20)))
            y += size.height + 10
            toggles([(DeskText.t("Animate opening applications"), .bounces, DeskTheme.dockBounces),
                     (DeskText.t("Show indicators for open applications"), .dots, DeskTheme.dockDots)])

        case .keyboard:
            toggles([(DeskText.t("keys.swapped"), .swappedKeys, DeskKeys.swapped)])
            footnote(DeskText.t("keys.footnote"))

        case .storage:
            let home = URL(fileURLWithPath: NSHomeDirectory())
            let v = try? home.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
            let total = Double(v?.volumeTotalCapacity ?? 0), free = Double(v?.volumeAvailableCapacityForImportantUsage ?? 0)
            let sizes = MacAppsStore.shared.sizes, apps = appRows.compactMap { sizes[$0.sizeKey] }.reduce(0) { $0 + Double($1) }
            let used = max(total - free, 0)
            let box = CGRect(x: x, y: y, width: w, height: 96)
            out.append(.group(box))
            out.append(.row(label: "iPhone", value: DeskText.t("storage.used").replacingOccurrences(of: "%a", with: ByteText.string(UInt64(used)))
                                .replacingOccurrences(of: "%b", with: ByteText.string(UInt64(total))),
                            icon: nil, pane: nil, checked: false, selected: false, chevron: false, separator: false,
                            frame: CGRect(x: x, y: y + 2, width: w, height: 32)))
            if total > 0 {
                out.append(.bar([(CGFloat(apps / total), UIColor(red: 0.98, green: 0.35, blue: 0.32, alpha: 1), DeskText.t("Apps")),
                                 (CGFloat(max(used - apps, 0) / total), UIColor(white: 0.55, alpha: 1), "iPhone")],
                                CGRect(x: x + 10, y: y + 38, width: w - 20, height: 20)))
            }
            y += box.height + 10
            rows(appRows.map { a in row(a.name, sizes[a.sizeKey].map { ByteText.string($0) } ?? "…") })

        case .general:
            let text = DeskText.t("general.description")
            let th = Self.textHeight(text, size: 12, width: w - 30)
            let box = CGRect(x: x, y: y, width: w, height: 134 + th)
            out.append(.group(box))
            out.append(.header(page: .general, title: DeskText.t("General"), text: text, frame: box))
            y += box.height + 10
            func to(_ p: Page) -> Row { (label: p.title, value: nil, pane: p, checked: false, chevron: true) }
            rows([to(.about), to(.update), to(.storage)])
            rows([to(.language)])
            rows([to(.jit), to(.memory), to(.log)])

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

        case .update:
            let u = ZerethUpdate.shared
            func day(_ d: Date?) -> String {
                d.map { $0.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: DeskText.locale)) } ?? "–"
            }
            var list = [row("Zereth", day(ZerethUpdate.built))]
            var button: String?, note: String?
            switch u.phase {
            case .idle, .checking: list.append(row(DeskText.t("Latest version"), DeskText.t("Checking…")))
            case .unreachable:
                list.append(row(DeskText.t("Latest version"), "–"))
                note = DeskText.t("update.unreachable")
                button = "Check Again"
            case .upToDate:
                list.append(row(DeskText.t("Latest version"), DeskText.t("Zereth is up to date")))
                button = "Check Again"
            case .available(let r):
                list.append(row(DeskText.t("Latest version"), "\(day(r.date)) · \(ByteText.string(UInt64(max(r.size, 0))))"))
                button = "Update Now"
            case .working: list.append(row(DeskText.t("Latest version"), day(u.release?.date)))
            case .failed(let why, let vpn):
                list.append(row(DeskText.t("Latest version"), day(u.release?.date)))
                note = why
                button = vpn ? "Connect LocalDevVPN" : "Try Again"
            }
            let fixes = ZerethPatch.shared
            if fixes.waiting > 0 {
                list.append(row(DeskText.t("Quick fix"), DeskText.t(fixes.busy ? "Installing…" : "Ready")))
                button = fixes.busy ? nil : "Apply Now"
                note = fixes.failure ?? DeskText.t("update.fix")
            } else if !fixes.loaded.isEmpty {
                list.append(row(DeskText.t("Quick fixes in use"), "\(fixes.loaded.count)"))
            }
            rows(list)
            if case .working(let step, let part) = u.phase {
                let box = CGRect(x: x, y: y, width: w, height: 70)
                let name: String
                switch step {
                case .connecting: name = "Connecting…"
                case .downloading: name = "Downloading…"
                case .signing: name = "Signing…"
                case .sending: name = "Preparing…"
                case .installing: name = "Installing…"
                }
                out.append(.group(box))
                out.append(.bar([(CGFloat(part), UIColor(red: 0.20, green: 0.48, blue: 0.96, alpha: 1), DeskText.t(name))],
                                CGRect(x: x + 10, y: y + 14, width: w - 20, height: 14)))
                y += box.height + 10
                if step == .downloading { button = "Stop" }
            }
            if let button {
                out.append(.button(DeskText.t(button), CGRect(x: x + w - 200, y: y, width: 200, height: 28)))
                y += 40
            }
            if let note { footnote(note) }
            rows([row(DeskText.t("Signing certificate"), DeskText.t(ZerethIdentity.present ? "On this iPhone" : "Missing")),
                  row(DeskText.t("Valid until"), ZerethUpdate.profileEnd?.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: DeskText.locale)) ?? "–")])
            footnote(DeskText.t("update.footnote"))

        case .language:
            section(DeskText.t("Language"))
            var list: [Row] = []
            for l in DeskText.languages {
                list.append((label: l.name, value: nil, pane: nil, checked: l.id == DeskText.language, chevron: false))
            }
            rows(list)
            footnote(DeskText.t("language.note"))

        case .appearance:
            // The appearance mode, then Liquid Glass with its preview and slider, in one group, as macOS's.
            let modeH: CGFloat = 88, pw = min(285, w * 0.55)
            let preview = CGRect(x: x + w - pw - 2, y: y + modeH + 11, width: pw, height: 180)
            let box = CGRect(x: x, y: y, width: w, height: modeH + 11 + preview.height + 42)
            out.append(.group(box))
            out.append(.row(label: DeskText.t("Appearance mode"), value: nil, icon: nil, pane: nil, checked: false, selected: false,
                            chevron: false, separator: false, frame: CGRect(x: x, y: y, width: w, height: 38)))
            out.append(.row(label: "", value: nil, icon: nil, pane: nil, checked: false, selected: false, chevron: false, separator: true,
                            frame: CGRect(x: x, y: y, width: w, height: modeH)))
            for (i, a) in [DeskTheme.Appearance.light, .dark, .auto].enumerated() {
                let tw: CGFloat = 68
                let f = CGRect(x: x + w - 13 - CGFloat(3 - i) * (tw + 14) + 14, y: y + 13, width: tw, height: 64)
                out.append(.mode(a, selected: DeskTheme.appearance == a, frame: f))
            }
            out.append(.row(label: DeskText.t("Liquid Glass"), value: nil, icon: nil, pane: nil, checked: false, selected: false,
                            chevron: false, separator: false, frame: CGRect(x: x, y: y + modeH + 4, width: w * 0.3, height: 32)))
            out.append(.glassPreview(preview))
            out.append(.slider(.glass, value: DeskTheme.glass, frame: CGRect(x: preview.minX + 8, y: preview.maxY + 9, width: preview.width - 16, height: 24)))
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
            let rowH: CGFloat = 49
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
            if Self.account.contains(p) { return (Action.page(.about), CGRect.zero) }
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
            case .slider(let what, _, let f) where f.insetBy(dx: -6, dy: -6).contains(c): return (Action.slide(what), f)
            case .toggle(let what, _, let f) where f.insetBy(dx: -6, dy: -8).contains(c): return (Action.flip(what), f)
            case .tile(let id, _, _, let f) where f.insetBy(dx: -3, dy: -3).contains(c): return (Action.wallpaper(id), f)
            case .addTile(_, let f) where f.contains(c): return (Action.addPhoto, f)
            case .plusMinus(let plus, let minus, _):
                if plus.contains(c) { return (Action.addApp, plus) }
                if minus.contains(c) { return (Action.removeApp, minus) }
            case .button(_, let f) where f.contains(c):
                switch page {
                case .jit: return (Action.setUpJIT, f)
                case .passwords: return (Action.deletePasswords, f)
                case .update: return (Action.update, f)
                case .wifi: return (Action.phone, f)
                default: return (Action.shareLog, f)
                }
            default: break
            }
        }
        return nil
    }

    /// A press, drag (type 6) or release in the window, from its top left (desk points).
    func mouse(_ type: Int32, at p: CGPoint, size: CGSize) {
        if type == 6 || type == 2 {
            if let (what, f) = sliding { slide(what, at: p.x, in: f) }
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
        case .slide(let what):
            sliding = (what, f)
            slide(what, at: p.x, in: f)
        case .flip(.swappedKeys): DeskKeys.setSwapped(!DeskKeys.swapped)
        case .flip(let what):
            let key = what == .bounces ? DeskTheme.dockBouncesKey : DeskTheme.dockDotsKey
            UserDefaults.standard.set(!(what == .bounces ? DeskTheme.dockBounces : DeskTheme.dockDots), forKey: key)
            NotificationCenter.default.post(name: DeskTheme.changed, object: nil)
        case .phone:
            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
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
        case .update: ZerethUpdate.shared.press()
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

    /// The slider's track: between its two little icons for the glass, the whole width for the Dock.
    static func track(_ what: Slide, _ f: CGRect) -> CGRect {
        what == .glass ? CGRect(x: f.minX + 24, y: f.midY - 3, width: f.width - 48, height: 6) : CGRect(x: f.minX, y: f.midY - 3, width: f.width, height: 6)
    }

    private func slide(_ what: Slide, at x: CGFloat, in f: CGRect) {
        let t = Self.track(what, f)
        let v = min(max((x - t.minX) / max(t.width, 1), 0), 1)
        switch what {
        case .glass: DeskTheme.setGlass(Double((v * 20).rounded() / 20))
        case .dockSize:
            let all = DeskTheme.dockSizes, size = (all.lowerBound + v * (all.upperBound - all.lowerBound)).rounded()
            if size != DeskTheme.dockSize { DeskTheme.setDockSize(size) }
        }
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
        if p == .update { ZerethUpdate.shared.shown() }
        if p == .apps || p == .storage { MacAppsStore.shared.reload(measuring: true) }
        onChange?()
    }

    func scroll(by dy: CGFloat, visible: CGFloat) {
        scroll = min(max(scroll + dy, 0), max(contentHeight - visible, 0))
        onChange?()
    }
}
