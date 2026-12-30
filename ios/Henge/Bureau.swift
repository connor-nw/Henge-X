// SPDX-License-Identifier: GPL-2.0-or-later
import ImageIO
import PhotosUI
import QuartzCore
import SwiftUI
import GameController
import UIKit
import UniformTypeIdentifiers
import WebKit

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
    enum Kind { case mac, wow, files, settings, browser, store, photos, calendar }
    let kind: Kind
    /// What the Dock knows it by: an app's path, "wow" or "files".
    let key: String
    let name: String
    var process: MacProcess?
    /// The browser's tabs and state, for a browser window.
    var browser: BureauBrowser?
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
    /// Zoomed by a double click on its title bar (a window Henge X draws): its frame before, to go back to.
    var zoomSaved: CGRect?
    /// The same for a Mac app's windows, by their index in the process's windows.
    var macZoom: [Int: CGRect] = [:]

    init(_ kind: Kind, key: String, name: String) {
        self.kind = kind
        self.key = key
        self.name = name
    }

    /// The title bar's height: Files has a Mac's unified toolbar (its sidebar and tools in it), the game a title bar.
    var barHeight: CGFloat {
        switch kind {
        case .files: return BureauFiles.toolbarHeight
        case .settings: return BureauSettings.toolbarHeight
        case .browser: return browser?.barHeight ?? BureauBrowser.toolbarHeight
        case .store: return BureauStore.toolbarHeight
        case .photos: return BureauPhotos.toolbarHeight
        case .calendar: return BureauCalendar.toolbarHeight
        default: return BureauHub.titleHeight
        }
    }

    /// Files and Settings draw their toolbars themselves (a Mac's unified toolbar): their content is the whole window.
    var unified: Bool { kind == .files || kind == .settings || kind == .browser || kind == .store || kind == .photos || kind == .calendar }

    /// The name shown (the menu bar, the window list), in the desk's language.
    var displayName: String {
        switch kind {
        case .files: return DeskText.finder
        case .settings: return DeskText.t("System Settings")
        case .browser: return browser?.app.map { DeskText.t($0.name) } ?? BureauBrowser.appName
        case .store: return DeskText.t("Store")
        case .photos: return DeskText.t("Photos")
        case .calendar: return DeskText.t("Calendar")
        default: return name
        }
    }

    /// Its line in the Window menu.
    var windowTitle: String {
        if kind == .files { return BureauHub.shared.files.title }
        if let t = browser?.current?.title, !t.isEmpty { return t }
        return displayName
    }

    /// Below the title bar (full screen: all of it; the title bar comes over it when the pointer goes to the top).
    /// Files draws its toolbar itself, so its content is the whole window.
    var content: CGRect {
        isFull || unified ? frame : CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height - barHeight)
    }
    var titleBar: CGRect {
        CGRect(x: frame.minX, y: frame.maxY - barHeight, width: frame.width, height: barHeight)
    }
    var closeButton: CGRect { BureauHub.light(0, in: titleBar) }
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
    /// macOS 27's own, measured on a Mac (2026-12-27): a 30-point menu bar, a 32-point title bar.
    static let menuHeight: CGFloat = 30
    static let titleHeight: CGFloat = 32
    /// The title bar the desk draws over each of a Mac app's own windows (the app draws none of its own here: Helium's
    /// window had nothing to move it by, 2026-12-15). The app's windows stay below the menu bar with room for it.
    static let macBar: CGFloat = 32
    /// The Dock's tiles touch, as a Mac's: a Mac icon's own margin (about a tenth of it) spaces them, and the glass
    /// keeps as close round them.
    static var dockIcon: CGFloat { DeskTheme.dockSize }
    static let dockPad: CGFloat = 7
    static let dockGap: CGFloat = 2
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
    /// On the phone, how far the menu bar's ends keep from the screen's rounded corners (desk points); none on a
    /// display, whose corners are square.
    private(set) var cornerMargin: CGFloat = 0
    /// Back to front.
    private(set) var entries: [BureauEntry] = []
    private(set) var focused: BureauEntry?
    private(set) var cursor = CGPoint(x: 1280, y: 720)
    private(set) var dock: [BureauDockItem] = []
    let files = BureauFiles()
    let settings = BureauSettings()
    let store = BureauStore()
    /// ⌘Tab's apps and ⌘Space's search (DeskKeys.swift).
    let switcher = BureauSwitcher()
    let spotlight = BureauSpotlight()
    let photos = BureauPhotos()
    let calendar = BureauCalendar()
    private(set) lazy var menus = BureauMenus(self)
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

    /// What is at a point of a window: its content, its title bar and buttons (0 close, 1 minimize, 2 full screen), or an
    /// edge it is resized by.
    enum Part {
        case content, titleBar, light(Int), resize(Edges)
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
    static func light(_ i: Int, in bar: CGRect) -> CGRect {
        CGRect(x: bar.minX + lightInset(bar.height) + CGFloat(i) * lightPitch - (lightPitch - lightSize) / 2, y: bar.midY - 12,
               width: lightPitch, height: 24)
    }
    /// The traffic lights as macOS 27 has them, measured on a Mac: 14 points, 23 apart, 19 from the edge in a window with
    /// a toolbar and 9 in one with a plain title bar, on the bar's middle.
    static let lightSize: CGFloat = 14
    static let lightPitch: CGFloat = 23
    static func lightInset(_ barHeight: CGFloat) -> CGFloat { barHeight > 40 ? 19 : 9 }
    /// Its windows' corners.
    static let windowRadius: CGFloat = 16
    private var dockPressed: Int?
    /// The window whose traffic lights the pointer is on.
    private weak var lightsUnder: BureauEntry?
    private var wheel: CGFloat = 0

    // MARK: the desk's button (keyboard, and its menu)

    /// Posted when what the phone's button shows may have changed (the pointer's mode, a window full screen).
    static let stateChanged = Notification.Name("HengeDeskStateChanged")
    /// The phone's button, in its window's points (BureauScreen measures it): the pointer clicks it there too.
    var phoneButton: CGRect? {
        didSet { if phoneButton != oldValue { view?.controlChanged() } }
    }
    static let controlSize: CGFloat = 40
    /// The button where the pointer clicks it: drawn by the desk on a display (bottom right), the phone's own on the
    /// phone. A click opens or closes the keyboard; held half a second, or a right click, it opens its menu.
    var controlButton: CGRect? {
        if external {
            let c = externalDrag ?? externalCenter(DeskControlPlace.get(DeskControlPlace.externalKey))
            return CGRect(x: c.x - Self.controlSize / 2, y: c.y - Self.controlSize / 2, width: Self.controlSize, height: Self.controlSize)
        }
        guard let r = phoneButton, let v = view else { return nil }
        return v.deskRect(fromWindow: r)
    }
    /// Where the button's centre may go on a display: the desk less its edges and the menu bar.
    private var externalRange: CGRect {
        let m = 14 + Self.controlSize / 2
        return CGRect(x: m, y: m, width: max(0, size.width - 2 * m), height: max(0, size.height - Self.menuHeight - 2 * m))
    }
    /// Its centre from its fractions (y from the top, as on the phone).
    private func externalCenter(_ f: CGPoint) -> CGPoint {
        let r = externalRange
        return CGPoint(x: r.minX + f.x * r.width, y: r.maxY - f.y * r.height)
    }
    private var externalDrag: CGPoint?
    private var externalFrom: CGPoint = .zero
    private var controlFrom: CGPoint = .zero
    private var controlDragging = false

    /// The pointer drags the button: the desk's own on a display, the phone's on the phone.
    private func dragControl(by d: CGPoint) {
        if external {
            let r = externalRange
            externalDrag = CGPoint(x: min(max(externalFrom.x + d.x, r.minX), r.maxX), y: min(max(externalFrom.y + d.y, r.minY), r.maxY))
            view?.controlChanged()
        } else if let v = view {
            DeskControlView.shared?.drag(by: v.windowDistance(d))
        }
    }

    private func endControlDrag() {
        if external, let c = externalDrag {
            let r = externalRange
            let f = CGPoint(x: r.width > 0 ? (c.x - r.minX) / r.width : 1, y: r.height > 0 ? (r.maxY - c.y) / r.height : 1)
            DeskControlPlace.set(f, DeskControlPlace.externalKey)
            externalDrag = nil
            view?.controlChanged()
            Self.log("the desk's button: moved by the pointer to \(String(format: "%.2f", f.x)), \(String(format: "%.2f", f.y)) on the display")
        } else {
            DeskControlView.shared?.end(how: "the pointer")
        }
    }

    // MARK: the game's keyboard and touch stick (World of Warcraft)

    /// The game's text box with focus, in desk points, while it has one (the game's SPKeyboard addon says so).
    private var gameBox: CGRect?
    /// The phone's keyboard came up for that box: it goes when the box loses focus (Return sent the line, Escape).
    private var keyboardForGame = false
    /// The top of the phone's keyboard in the window's points while it's up (DeskControlView measures it).
    var keyboardTop: CGFloat? {
        didSet { if keyboardTop != oldValue { updateLift() } }
    }
    /// How far the desk goes up on the phone, so that the box the keyboard types in stays above the keyboard.
    private(set) var lift: CGFloat = 0

    func gameKeyboard(_ e: BureauEntry, _ f: CGRect?) {
        guard let f else {
            gameBox = nil
            if keyboardForGame {
                keyboardForGame = false
                MacScreenHub.shared.view?.takeKeyboard(soft: false)
                Self.log("World of Warcraft: no box has focus, the keyboard goes")
            }
            updateLift()
            return
        }
        guard e === focused, !e.minimized else { return }
        let c = e.content
        gameBox = CGRect(x: c.minX + f.minX * c.width, y: c.minY + f.minY * c.height, width: f.width * c.width, height: f.height * c.height)
        // A hardware keyboard types for itself.
        if GCKeyboard.coalesced == nil {
            keyboardForGame = true
            MacScreenHub.shared.view?.takeKeyboard(soft: true)
            Self.log("World of Warcraft: a box has focus, the keyboard comes")
        }
        updateLift()
    }

    private func updateLift() {
        var l: CGFloat = 0
        if !external, let box = gameBox, let top = keyboardTop, let v = view {
            // Where the box is with the desk in its place (the window's rect counts the lift it has now).
            let r = v.windowRect(fromDesk: box)
            l = max(0, r.maxY + lift + 6 - top)
        }
        guard abs(l - lift) > 0.5 else { return }
        lift = l
        Self.log("the desk goes up \(Int(l)) pt above the keyboard")
        // The window's content as a whole (the desk and the touches over it), by a transform: through SwiftUI (an
        // offset, a state that changed) the desk was laid out again in the keyboard's smaller space, and shrank
        // (17/12/2026). The desk's controls sit on the window itself and don't move.
        if let root = MacScreenHub.shared.view?.window?.rootViewController?.view {
            UIView.animate(withDuration: 0.25, delay: 0, options: [.beginFromCurrentState, .curveEaseOut]) {
                root.transform = l > 0 ? CGAffineTransform(translationX: 0, y: -l) : .identity
            }
        }
    }

    /// The touch stick: on the phone, in touch mode, with the game in front and no gamepad (which moves it itself).
    var wantsStick: Bool {
        guard !external, let f = focused, f.kind == .wow, !f.minimized, f.process?.running == true else { return false }
        return !UserDefaults.standard.bool(forKey: MacScreenUIView.trackpadKey) && GCController.controllers().isEmpty
    }

    /// The stick's position, x and y from -1 to 1 (y up), to the game's virtual gamepad.
    func stick(_ x: CGFloat, _ y: CGFloat) {
        guard let e = entries.first(where: { $0.kind == .wow }) else { return }
        e.process?.send(String(format: "stick %.3f %.3f", x, y))
    }

    enum ControlItem { case touch, mouse, exitFullScreen }
    var controlItems: [ControlItem] { [.touch, .mouse] + (chromeHidden ? [.exitFullScreen] : []) }
    private(set) var controlMenuOpen = false
    private var controlDown = false, controlLong = false, controlSwallow = false

    /// The menu above the button, and its rows from the top.
    func controlMenu() -> (panel: CGRect, rows: [CGRect])? {
        guard controlMenuOpen, let b = controlButton else { return nil }
        let w: CGFloat = 240, rowH: CGFloat = 30, n = CGFloat(controlItems.count)
        let h = n * rowH + 12, top = size.height - Self.menuHeight - 8
        let y = b.maxY + 8 + h <= top ? b.maxY + 8 : max(8, b.minY - 8 - h)
        // Its edge with the button's on the side the button is: right-aligned on the right half, left-aligned on the left.
        let x = b.midX > size.width / 2 ? b.maxX - w : b.minX
        let panel = CGRect(x: max(8, min(x, size.width - w - 8)), y: y, width: w, height: h)
        let rows = controlItems.indices.map { CGRect(x: panel.minX + 6, y: panel.maxY - 6 - CGFloat($0 + 1) * rowH, width: w - 12, height: rowH) }
        return (panel, rows)
    }

    private func openControlMenu() {
        controlMenuOpen = true
        Self.log("the desk's button: its menu")
        view?.controlChanged()
    }

    private func closeControlMenu() {
        guard controlMenuOpen else { return }
        controlMenuOpen = false
        view?.controlChanged()
    }

    func useControl(_ item: ControlItem) {
        closeControlMenu()
        switch item {
        case .touch: BureauScreen.setPointer(false)
        case .mouse: BureauScreen.setPointer(true)
        case .exitFullScreen: exitFullScreen()
        }
    }

    /// The front window out of full screen (the button's menu: in touch mode nothing else reaches its title bar).
    func exitFullScreen() {
        guard let f = focused, chromeHidden else { return }
        toggleFullScreen(f, index: frontWindow(f))
    }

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
    /// Something Settings asks of the iPhone itself ("photo", "app", "jit", "log"): BureauScreen shows it there.
    static let phoneAction = Notification.Name("HengeDeskPhoneAction")
    /// An external display's view that came while the desk was on the phone: it takes the desk once the phone's goes.
    private weak var waiting: BureauUIView?
    /// The display went a moment ago: the desk needn't wait for one before it takes the phone.
    private(set) var displayLeft = false
    /// iOS lists the display among its screens (checked as it came): its leaving that list means it is gone.
    private var displayListed = false
    private var backgroundChecks = 0
    private var watching = false
    private weak var displayView: BureauUIView?

    /// Unplugged, the display's view can stay in its window with nobody told (2026-12-27: the desk stayed on a display
    /// that was gone, the phone black). iOS's own notices, and a look every second, find it out.
    func watchDisplays() {
        guard !watching else { return }
        watching = true
        let names: [Notification.Name] = [UIScene.didDisconnectNotification, UIScene.willConnectNotification,
                                          UIScreen.didDisconnectNotification, UIScreen.didConnectNotification]
        for name in names {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
                let what = (note.object as? UIScene).map { "scene \($0.session.role.rawValue)" }
                    ?? (note.object as? UIScreen).map { "screen \(Int($0.nativeBounds.width))x\(Int($0.nativeBounds.height))" } ?? "?"
                MainActor.assumeIsolated {
                    HengeLog.log("display", "\(name.rawValue): \(what)")
                    BureauHub.shared.checkDisplay()
                }
            }
        }
    }

    /// Why the display `v` is on isn't there any more, or nil.
    private func gone(_ v: BureauUIView) -> String? {
        guard let scene = v.window?.windowScene else { return "no window" }
        if scene.activationState == .unattached || !UIApplication.shared.connectedScenes.contains(scene) { return "its scene is disconnected" }
        if displayListed, !UIScreen.screens.contains(scene.screen) { return "iOS lists no such screen" }
        // In the background while the phone's own scene is in front: nothing shows it.
        let front = UIApplication.shared.connectedScenes.contains { $0 !== scene && $0.activationState == .foregroundActive }
        backgroundChecks = scene.activationState == .background && front ? backgroundChecks + 1 : 0
        return backgroundChecks >= 2 ? "its scene is in the background" : nil
    }

    func checkDisplay() {
        if external, let v = view {
            guard let why = gone(v) else { return }
            Self.log("the display is gone (\(why))")
            backgroundChecks = 0
            detach(v)
        } else if running, waiting == nil, let v = displayView, v !== view, let scene = v.window?.windowScene, view != nil,
                  scene.activationState == .foregroundActive || scene.activationState == .foregroundInactive,
                  UIApplication.shared.connectedScenes.contains(scene), UIScreen.screens.contains(scene.screen) {
            attach(v, screen: scene.screen) // plugged in again, its view never having left its window
        }
    }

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
            displayView = v
            displayLeft = false
            displayListed = UIScreen.screens.contains(screen)
            backgroundChecks = 0
            Self.log("the display's scene: \(v.window?.windowScene?.activationState.rawValue ?? -9), listed among iOS's screens: \(displayListed)")
            MacExternalUIView.logModes(screen)
            MacExternalUIView.chooseLargestMode(screen)
            let px = screen.currentMode?.size ?? screen.nativeBounds.size
            size = CGSize(width: (max(px.width, px.height) / Self.scale).rounded(),
                          height: (min(px.width, px.height) / Self.scale).rounded())
            pixelScale = Self.scale
            cornerMargin = 0
            Self.log("display \(Int(px.width))x\(Int(px.height)) px: desk \(Int(size.width))x\(Int(size.height)) pt at \(Self.scale)x")
        } else {
            // The window's shape, not UIScreen.main's (which can differ from what the scene shows): the desk fills the
            // phone's screen, with no bands.
            let window = v.window?.bounds.size ?? .zero
            size = MacAppScreen.screenSize(for: window.width > 0 && window.height > 0 ? window : UIScreen.main.bounds.size)
            pixelScale = min(UIScreen.main.scale, 2) // the apps draw in software: 2x at most
            // The screen's corner radius (iOS keeps it private; a phone's usual one without it), in desk points: the menu
            // bar's text, 5 points down, clears the curve with 6 to spare.
            let radius = (screen.value(forKey: "_displayCornerRadius") as? CGFloat).flatMap { $0 > 0 ? $0 : nil } ?? 44
            let r = radius * size.width / max(window.width, 1), top: CGFloat = 5
            cornerMargin = (r - (max(0, r * r - (r - top) * (r - top))).squareRoot() + 6).rounded()
            if let previewSize {
                size = previewSize
                cornerMargin = 0
            }
            Self.log("no external display: the desk on the phone, \(Int(size.width))x\(Int(size.height)) pt at \(pixelScale)x"
                     + " (window \(Int(window.width))x\(Int(window.height)), screen \(Int(UIScreen.main.bounds.width))x\(Int(UIScreen.main.bounds.height)),"
                     + " corners \(Int(radius)) pt: menu bar \(Int(cornerMargin)) pt in)")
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
            displayLeft = true
            NotificationCenter.default.post(name: Self.displayChanged, object: nil)
        }
    }

    // MARK: the session

    func begin() {
        guard !running else { return }
        ZerethPatch.shared.start()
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
        settings.onChange = { [weak self] in self?.view?.settingsChanged() }
        NotificationCenter.default.addObserver(forName: ZerethUpdate.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.settings.page == .update { self?.view?.settingsChanged() } }
        }
        ZerethUpdate.shared.start()
        store.onChange = { [weak self] in self?.view?.storeChanged() }
        switcher.onChange = { [weak self] in self?.view?.keyPanelsChanged() }
        spotlight.onChange = { [weak self] in self?.view?.keyPanelsChanged() }
        DeskKeys.shared.start()
        photos.onChange = { [weak self] in self?.view?.photosChanged() }
        calendar.onChange = { [weak self] in self?.view?.calendarChanged() }
        Self.log("desktop up: \(dock.count) items in the Dock (\(dock.map(\.name).joined(separator: ", ")))")
        for e in entries { fit(e, from: keptSize) }
        if entries.isEmpty, !session.reopened { reopenWindows() }
        session.reopened = true
        view?.rebuild()
        if let f = focused { focus(f) }
        BureauRemote.shared.start()
        session.start()
    }

    /// The windows Zereth had when it closed, back in their places: an update, or iOS, may close it at any time.
    let session = BureauSession()

    private func reopenWindows() {
        guard let last = session.last, !last.windows.isEmpty, session.mayReopen() else { return }
        for w in last.windows {
            switch w.kind {
            case "files": showFiles()
            case "settings": showSettings(page: w.page.flatMap(BureauSettings.Page.init(rawValue:)))
            case "store": showStore()
            case "photos": showPhotos()
            case "calendar": showCalendar()
            case "browser":
                let pages = (w.pages ?? []).compactMap(URL.init(string:))
                if w.key == "browser" {
                    openBrowserWindow(private: false, reopening: pages.isEmpty ? nil : (pages, w.active ?? 0))
                } else if let app = BureauWebApps.shared.apps.first(where: { $0.key == w.key }) {
                    openWebApp(app, reopening: pages.isEmpty ? nil : (pages, w.active ?? 0))
                } else { continue }
            default: continue
            }
            guard let e = entries.last else { continue }
            e.frame = w.frame
            e.savedFrame = w.saved
            e.minimized = w.minimized
            fit(e, from: last.size)
        }
        focused = entries.last { !$0.minimized }
        Self.log("\(entries.count) windows back as they were")
    }

    /// The desk as it was when the display changed, for its windows to take the same places on the next.
    private var keptSize = CGSize.zero

    /// `keeping`: the desk moves to another display. The windows Zereth draws go with it, their pages as they were; an
    /// app in a process of its own has a screen of the old display's size, and stops.
    func end(keeping: Bool = false) {
        guard running else { return }
        session.stop()
        running = false
        switcher.cancel()
        spotlight.close()
        BureauRemote.shared.stop()
        overlayTouch?.cancel()
        overlayTouch = nil
        finishAttachment(nil)
        let kept = keeping ? entries.filter { $0.process == nil && $0.kind != .mac && $0.kind != .wow } : []
        for e in entries where !kept.contains(where: { $0 === e }) {
            e.process?.stop()
            e.browser?.closeAll()
        }
        keptSize = size
        entries = kept
        if let f = focused, !kept.contains(where: { $0 === f }) { focused = kept.last }
        if !keeping { focused = nil }
        captured = nil
        moving = nil
        view?.rebuild()
        Self.log(keeping ? "desktop closed, \(kept.count) windows kept for the next display" : "desktop closed")
    }

    /// A window of the last display on this one: the same share of the desk, none larger than it.
    private func fit(_ e: BureauEntry, from old: CGSize) {
        e.browser?.displayChanged()
        guard old.width > 0, old != size else { return }
        let top = size.height - Self.menuHeight, bottom = Self.dockReserve
        func place(_ f: CGRect) -> CGRect {
            let w = min(f.width, size.width - 20), h = min(f.height, top - bottom - 8)
            let cx = f.midX / old.width * size.width, cy = f.midY / old.height * size.height
            return CGRect(x: min(max(cx - w / 2, 10), size.width - w - 10).rounded(), y: min(max(cy - h / 2, bottom), top - 8 - h).rounded(),
                          width: w.rounded(), height: h.rounded())
        }
        e.zoomSaved = nil
        if let saved = e.savedFrame {
            e.savedFrame = place(saved)
            e.frame = CGRect(origin: .zero, size: size)
        } else {
            e.frame = place(e.frame)
        }
    }

    // MARK: a file for a page

    /// A page on the display asked for a file and the iPhone's picker is up: what gets the file.
    private var attachment: (([URL]?) -> Void)?

    /// The iPhone's photos or files, on the iPhone: iOS's pickers can't be clicked on a display.
    func attach(photo: Bool, _ done: @escaping ([URL]?) -> Void) {
        finishAttachment(nil)
        attachment = done
        NotificationCenter.default.post(name: Self.phoneAction, object: photo ? "attachPhoto" : "attachFile")
    }

    /// Called off from the desk: the iPhone's picker goes too.
    func cancelAttachment() {
        NotificationCenter.default.post(name: Self.phoneAction, object: "attachCancel")
        finishAttachment(nil)
    }

    func finishAttachment(_ urls: [URL]?) {
        let done = attachment
        attachment = nil
        done?(urls)
    }

    // MARK: what iOS shows over the desk

    /// The pointer's finger in something iOS put over the desk on a display.
    private var overlayTouch: HengeTouch?

    /// A menu or an alert of iOS over the desk on a display, where nothing can be touched: the pointer is its finger.
    /// Returns whether the click was its.
    private func overlay(_ type: Int32, at p: CGPoint) -> Bool {
        if let t = overlayTouch {
            guard let at = view?.overlayPoint(p) else { t.cancel(); overlayTouch = nil; return true }
            if type == 6 { t.move(to: at) }
            if type == 2 {
                t.move(to: at)
                t.end()
                overlayTouch = nil
            }
            return true
        }
        guard type == 1 || type == 3 || type == 25, external, let o = view?.overlay(at: p) else { return false }
        Self.log("press at \(Int(p.x)),\(Int(p.y)): \(o.name), over the desk")
        if type == 1 { overlayTouch = HengeTouch.touchAt(o.point, in: o.view) }
        return true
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
        var items = [BureauDockItem(key: "files", name: "Files", app: nil),
                     BureauDockItem(key: "browser", name: BureauBrowser.appName, app: nil)]
        items.append(BureauDockItem(key: "photos", name: "Photos", app: nil))
        items.append(BureauDockItem(key: "calendar", name: "Calendar", app: nil))
        for app in BureauWebApps.shared.apps { items.append(BureauDockItem(key: app.key, name: app.name, app: nil)) }
        for app in MacAppsStore.shared.apps where app.url.pathExtension.lowercased() == "app" {
            items.append(BureauDockItem(key: app.url.path, name: app.name, app: app))
        }
        if WoWFiles.installed { items.append(BureauDockItem(key: "wow", name: "World of Warcraft", app: nil)) }
        items.append(BureauDockItem(key: "store", name: "Store", app: nil))
        items.append(BureauDockItem(key: "settings", name: "Settings", app: nil))
        items.append(BureauDockItem(key: "downloads", name: "Downloads", app: nil))
        return items
    }

    /// What went wrong with an app, for the note over the Dock. An app being launched says nothing there: its Dock
    /// icon jumps, as on a Mac (its steps, which end with "…", stay in the log).
    var note: String {
        entries.compactMap { e in
            guard let s = e.process?.status, !s.isEmpty, !s.hasSuffix("…") else { return nil }
            return "\(e.name): \(s)"
        }.joined(separator: "   ")
    }

    func isRunning(_ key: String) -> Bool { entries.contains { $0.key == key } }

    // MARK: the Dock's place

    /// The Dock and its items, on the desk.
    func dockLayout() -> (frame: CGRect, items: [CGRect], separator: CGFloat?) {
        let n = dock.count, gap = Self.dockGap, pad = Self.dockPad, sepGap: CGFloat = 14
        let hasSeparator = n > 1 && dock.last?.key == "downloads"
        // More icons than fit: they get smaller, as on a Mac.
        let room = size.width - 24 - 2 * pad - CGFloat(max(n - 1, 0)) * gap - (hasSeparator ? sepGap : 0)
        let icon = min(Self.dockIcon, floor(room / CGFloat(max(n, 1))))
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

    // MARK: the Downloads stack

    /// The Downloads stack's grid, open above its Dock icon as a Mac's Dock shows a stack: the newest items first.
    private(set) var stackOpen = false
    private(set) var stackItems: [BureauFiles.Item] = []
    static let stackCell = CGSize(width: 96, height: 94)
    static let stackHeader: CGFloat = 38
    static let stackFooter: CGFloat = 48
    static let stackPad: CGFloat = 14
    static let stackMax = 16

    var downloads: URL? { Self.home?.appendingPathComponent("Downloads") }

    /// What is in Downloads, the newest first.
    func recentDownloads() -> [BureauFiles.Item] {
        guard let d = downloads else { return [] }
        return BureauFiles.items(in: d).sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    var stackGrid: (cols: Int, rows: Int) {
        let n = min(stackItems.count, Self.stackMax), cols = max(3, min(4, n))
        return (cols, max(1, (n + cols - 1) / cols))
    }

    /// The open grid on the desk (origin at the bottom left), above the Downloads icon.
    func stackFrame() -> CGRect? {
        guard stackOpen, let i = dock.firstIndex(where: { $0.key == "downloads" }) else { return nil }
        let layout = dockLayout(), grid = stackGrid
        guard i < layout.items.count else { return nil }
        let w = CGFloat(grid.cols) * Self.stackCell.width + 2 * Self.stackPad
        let h = Self.stackHeader + CGFloat(grid.rows) * Self.stackCell.height + Self.stackFooter
        let x = min(max(layout.items[i].midX - w / 2, 10), size.width - w - 10)
        return CGRect(x: x.rounded(), y: layout.frame.maxY + 10, width: w, height: h)
    }

    /// The grid's "Open in Files" button, from the grid's top left.
    static func stackButton(in size: CGSize) -> CGRect {
        CGRect(x: ((size.width - 150) / 2).rounded(), y: size.height - stackFooter + 8, width: 150, height: 30)
    }

    private func toggleStack() {
        stackOpen.toggle()
        stackItems = stackOpen ? Array(recentDownloads().prefix(Self.stackMax)) : []
        Self.log(stackOpen ? "Downloads stack: open, \(stackItems.count) items" : "Downloads stack: closed")
        view?.stackChanged()
    }

    private func closeStack() {
        guard stackOpen else { return }
        stackOpen = false
        stackItems = []
        view?.stackChanged()
    }

    /// A click in the open grid: an item shows in Files, selected; the button opens Downloads in Files.
    private func stackClick(at p: CGPoint) {
        guard let f = stackFrame() else { return }
        let local = CGPoint(x: p.x - f.minX, y: f.maxY - p.y), items = stackItems, cols = stackGrid.cols
        if Self.stackButton(in: f.size).insetBy(dx: -4, dy: -4).contains(local) {
            closeStack()
            if let d = downloads { files.go(d) }
            showFiles()
            return
        }
        let x = local.x - Self.stackPad, y = local.y - Self.stackHeader
        guard x >= 0, y >= 0, Int(x / Self.stackCell.width) < cols else { return }
        let i = Int(y / Self.stackCell.height) * cols + Int(x / Self.stackCell.width)
        guard i < items.count else { return }
        closeStack()
        Self.log("Downloads stack: \(items[i].name)")
        files.reveal(items[i].url)
        showFiles()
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
        menus.hover(at: p)
        // The traffic lights show their signs under the pointer (fingers have none).
        var lights: BureauEntry?
        if external || UserDefaults.standard.bool(forKey: MacScreenUIView.trackpadKey), menus.opened == nil, let h = hit(at: p),
           case .light = h.part { lights = h.entry }
        if lights !== lightsUnder {
            let before = lightsUnder
            lightsUnder = lights
            view?.lightsHover(before, false)
            view?.lightsHover(lights, true)
        }
        view?.placeCursor()
    }

    func mouse(_ type: Int32, _ x: Double, _ y: Double, _ clicks: Int32, _ flags: UInt) {
        let p = CGPoint(x: x, y: y)
        pointer(at: p)
        if overlay(type, at: p) { return }
        if spotlight.open || switcher.shown || panelPress {
            // Over the desk: a press is theirs, with its release; one outside closes them.
            let down = CGPoint(x: p.x, y: size.height - p.y)
            switch type {
            case 1, 3, 25:
                panelPress = true
                if spotlight.open { spotlight.press(down, desk: size) } else { switcher.press(down, desk: size) }
            case 2, 4, 26: panelPress = false
            default: if spotlight.open { spotlight.hover(down, desk: size) }
            }
            return
        }
        switch type {
        case 1, 3, 25: press(type, p, clicks, flags)
        case 2, 4, 26: release(type, p, clicks, flags)
        default: move(type, p, clicks, flags)
        }
    }

    private var panelPress = false

    /// The app the switcher chose: its last window in front, out of the Dock if they are all there.
    func bringApp(_ key: String) {
        guard let e = entries.last(where: { $0.key == key && !$0.minimized }) ?? entries.last(where: { $0.key == key }) else { return }
        if focused !== e { takeKeys() }
        focus(e)
    }

    /// The hardware keyboard goes to the desk: a page's field that had it would keep the letters.
    func takeKeys() {
        endBrowserEditing(except: nil)
        for e in entries { if let w = e.browser?.current?.webView, w.textInput != nil { w.endEditing(true) } }
        MacScreenHub.shared.view?.takeKeyboard(soft: false)
    }

    /// A Dock item's name in the desk's language.
    func shownName(_ item: BureauDockItem) -> String {
        switch item.key {
        case "files": return DeskText.finder
        case "settings": return DeskText.t("System Settings")
        case "browser", "wow": return item.name
        default: return item.app == nil ? DeskText.t(item.name) : item.name
        }
    }

    private var dockVisible: Bool { !chromeHidden || dockShown }

    private func press(_ type: Int32, _ p: CGPoint, _ clicks: Int32, _ flags: UInt) {
        let at = "\(Int(p.x)),\(Int(p.y))", button = type == 1 ? "press" : type == 3 ? "right press" : "other press"
        // The desk's button and its menu come before everything, full screen included.
        if controlMenuOpen {
            if let m = controlMenu(), m.panel.contains(p) {
                controlSwallow = true
                if let i = m.rows.firstIndex(where: { $0.contains(p) }) { useControl(controlItems[i]) }
                return
            }
            closeControlMenu()
            if controlButton?.contains(p) == true {
                controlSwallow = true
                return
            }
        }
        if let c = controlButton, c.insetBy(dx: -4, dy: -4).contains(p) {
            if type == 3 {
                controlSwallow = true
                openControlMenu()
                return
            }
            controlDown = true
            controlLong = false
            controlDragging = false
            controlFrom = p
            if external, let c = controlButton { externalFrom = CGPoint(x: c.midX, y: c.midY) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self, self.controlDown, !self.controlDragging else { return }
                self.controlLong = true
                self.openControlMenu()
            }
            return
        }
        if menus.press(at: p, barShown: !chromeHidden) {
            closeStack()
            return
        }
        if stackOpen {
            if let f = stackFrame(), f.contains(p) {
                if type == 1 { stackClick(at: p) }
                return
            }
            closeStack()
            // Its own Dock icon only closes it, as on a Mac.
            if dockVisible, let i = dockIndex(at: p), dock[i].key == "downloads" { return }
        }
        if dockVisible, let i = dockIndex(at: p) {
            Self.log("\(button) at \(at): the Dock's \(dock[i].name)")
            if type == 1 {
                dockPressed = i
                view?.pressDock(i)
            } else if type == 3 {
                quit(dockItem: i)
            }
            return
        }
        let hitNow = hit(at: p)
        endBrowserEditing(except: hitNow?.entry)
        guard let h = hitNow else { Self.log("\(button) at \(at): the desk"); return }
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
            case 1:
                view?.slowMotion = flags & (1 << 17) != 0 // Shift: slow motion, as on a Mac
                minimize(e)
                view?.slowMotion = false
            default: toggleFullScreen(e, index: h.index)
            }
        case .titleBar:
            Self.log("\(button) at \(at): \(e.name)'s title bar\(clicks >= 2 ? " (double click)" : "")")
            guard type == 1, !e.isFull, e.macFull?.index != h.index || h.index == nil else { return }
            if clicks >= 2 {
                toggleZoom(e, index: h.index)
                return
            }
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
        if controlDown {
            controlDown = false
            if controlDragging {
                controlDragging = false
                endControlDrag()
                return
            }
            if !controlLong {
                Self.log("the desk's button: the keyboard")
                MacScreenHub.shared.view?.toggleKeyboard()
            }
            return
        }
        if controlSwallow {
            controlSwallow = false
            return
        }
        if menus.release(at: p) { return }
        if let d = dockPressed {
            dockPressed = nil
            view?.pressDock(nil)
            view?.slowMotion = flags & (1 << 17) != 0
            if dockIndex(at: p) == d { open(dockItem: d) }
            view?.slowMotion = false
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
        if controlDown {
            let d = CGPoint(x: p.x - controlFrom.x, y: p.y - controlFrom.y)
            if !controlDragging, !controlLong, hypot(d.x, d.y) > 6 {
                // Only now: a click that doesn't move must leave the phone's button free to follow the keyboard
                // (taken at the press, its place stayed where the keyboard had pushed it).
                controlDragging = true
                if !external { DeskControlView.shared?.begin() }
            }
            if controlDragging { dragControl(by: d) }
            return
        }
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
        if let h = hit(at: p), case .content = h.part, !h.entry.unified {
            deliver(h.entry, 5, p, 0, flags)
        }
    }

    /// The browsers' address fields stop being typed into when something else is clicked.
    func endBrowserEditing(except keep: BureauEntry?) {
        for e in entries where e.kind == .browser && e !== keep { e.browser?.endEditing() }
    }

    /// A download finished: the Downloads stack jumps once, as a Mac's Dock shows it.
    func downloadFinished() {
        view?.bounceOnce("downloads")
        StoreClient.shared.downloadsChanged()
    }

    var storeShown: Bool { entries.contains { $0.kind == .store } }

    func scroll(_ x: Double, _ y: Double, _ dx: Double, _ dy: Double, _ phase: Int32) {
        let p = CGPoint(x: x, y: y)
        guard let h = hit(at: p), case .content = h.part else { return }
        let e = h.entry
        switch e.kind {
        case .browser:
            e.browser?.scroll(at: CGPoint(x: p.x - e.frame.minX, y: e.frame.maxY - p.y), dx: CGFloat(dx), dy: CGFloat(dy), phase: phase)
        case .mac:
            e.process?.send("scroll \(p.x) \(p.y) \(dx) \(dy) \(phase)")
        case .wow:
            let l = local(e, p)
            e.process?.send("scroll \(l.x) \(l.y) \(dx) \(dy) \(phase)")
        case .settings:
            settings.scroll(by: -CGFloat(dy), visible: e.content.height - BureauSettings.toolbarHeight)
        case .store:
            store.scroll(by: -CGFloat(dy), visible: e.content.height - BureauStore.toolbarHeight)
        case .photos:
            photos.scroll(by: -CGFloat(dy))
        case .calendar:
            calendar.scroll(at: CGPoint(x: p.x - e.frame.minX, y: e.frame.maxY - p.y), by: -CGFloat(dy))
        case .files:
            // The content follows the fingers: moving it down shows the rows above.
            wheel += CGFloat(dy)
            let row = files.scrollStep
            while wheel >= row { wheel -= row; files.scroll(by: -1) }
            while wheel <= -row { wheel += row; files.scroll(by: 1) }
        }
    }

    func key(_ down: Bool, _ raw: UInt16, _ chars: String, _ flags: UInt) {
        // The desk's own shortcuts go by the letter; a Mac app and the game get the key as it is.
        let code = DeskKeys.shortcutCode(raw, chars: chars, flags: flags)
        if switcher.active {
            guard down else { return }
            switch code {
            case 48: switcher.step(back: flags & (1 << 17) != 0)
            case 124: switcher.step(back: false)
            case 123: switcher.step(back: true)
            case 12: switcher.act(quit: true)
            case 4: switcher.act(quit: false)
            case 36, 76: switcher.commit()
            case 53: switcher.cancel()
            default: break
            }
            return
        }
        if flags & (1 << 20) != 0, flags & (1 << 18 | 1 << 19) == 0, code == 48 || code == 49 {
            if down {
                if code == 48 { spotlight.close(); switcher.step(back: flags & (1 << 17) != 0) } else { spotlight.toggle() }
            }
            return
        }
        if spotlight.open {
            if down { spotlight.key(code, chars, flags) }
            return
        }
        if menus.opened != nil {
            if down { _ = menus.key(code: code) }
            return
        }
        // Command with H, M, Q, W or the comma: the front app's, as on a Mac. A Mac app and the game keep their own keys.
        if flags & (1 << 20) != 0, flags & (1 << 18) == 0, let e = focused, !e.minimized, e.unified {
            let more = flags & (1 << 17 | 1 << 19) != 0
            let act: (() -> Void)?
            switch code {
            case 4: act = { [self] in more ? hideOthers(than: e.key) : hide(e.key) }
            case 46: act = { [self] in minimize(e) }
            case 12: act = { [self] in quitKey(e.key) }
            case 13 where e.kind != .browser || e.browser?.app != nil || more: act = { [self] in close(e) }
            case 43: act = { [self] in showSettings() }
            default: act = nil
            }
            if let act {
                if down { act() }
                return
            }
        }
        // Control-Command-F: full screen on or off for the front window, as on a Mac.
        if code == 3 && flags & (1 << 18) != 0 && flags & (1 << 20) != 0 {
            if down, let e = focused, !e.minimized { toggleFullScreen(e, index: frontWindow(e)) }
            return
        }
        if let e = focused, e.kind == .settings, !e.minimized {
            settings.key(down, code: code, chars: chars)
            return
        }
        if let e = focused, e.kind == .store, !e.minimized {
            store.key(down, code: code, chars: chars)
            return
        }
        if let e = focused, e.kind == .files, !e.minimized {
            if down { files.key(code: code, chars: chars, flags: flags) }
            return
        }
        if let e = focused, e.kind == .photos, !e.minimized {
            photos.key(down, code: code)
            return
        }
        if let e = focused, e.kind == .calendar, !e.minimized {
            calendar.key(down, code: code, chars: chars)
            return
        }
        if let e = focused, e.kind == .browser, !e.minimized {
            e.browser?.key(down, code: code, chars: chars, flags: flags)
            return
        }
        guard let e = focused, !e.unified, !e.minimized else { return }
        let hex = chars.utf8.map { String(format: "%02x", $0) }.joined()
        e.process?.send("key \(down ? 1 : 0) \(raw) \(flags) \(hex)")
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
            files.click(at: CGPoint(x: p.x - c.minX, y: c.maxY - p.y), size: c.size, double: clicks >= 2)
        case .settings:
            let c = e.content
            settings.mouse(type, at: CGPoint(x: p.x - c.minX, y: c.maxY - p.y), size: c.size)
        case .store:
            let c = e.content
            store.mouse(type, at: CGPoint(x: p.x - c.minX, y: c.maxY - p.y), size: c.size)
        case .photos:
            let c = e.content
            photos.mouse(type, at: CGPoint(x: p.x - c.minX, y: c.maxY - p.y), double: clicks >= 2)
        case .calendar:
            let c = e.content
            calendar.mouse(type, at: CGPoint(x: p.x - c.minX, y: c.maxY - p.y), double: clicks >= 2)
        case .browser:
            e.browser?.mouse(type, at: CGPoint(x: p.x - e.frame.minX, y: e.frame.maxY - p.y))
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

    private func barPart(_ bar: CGRect, _ p: CGPoint) -> Part {
        for n in 0..<3 where Self.light(n, in: bar).contains(p) { return .light(n) }
        return .titleBar
    }

    /// What is at a point, in the front-most window there (minimized apps left out).
    func hit(at p: CGPoint) -> Hit? {
        for e in entries.reversed() where !e.minimized {
            switch e.kind {
            case .wow, .files, .settings, .browser, .store, .photos, .calendar:
                if e.isFull {
                    if revealed === e, e.titleBar.contains(p) {
                        return Hit(entry: e, index: nil, part: barPart(e.titleBar, p))
                    }
                    if e.frame.contains(p) { return Hit(entry: e, index: nil, part: .content) }
                    continue
                }
                if e.kind == .files, e.frame.contains(p),
                   files.isControl(at: CGPoint(x: p.x - e.frame.minX, y: e.frame.maxY - p.y), width: e.frame.width) {
                    return Hit(entry: e, index: nil, part: .content)
                }
                // The browser's toolbar buttons, address field and tab bar are its own; the rest of its toolbar moves it.
                if e.kind == .browser, e.frame.contains(p), let b = e.browser,
                   b.isControl(at: CGPoint(x: p.x - e.frame.minX, y: e.frame.maxY - p.y)),
                   !BureauHub.light(0, in: e.titleBar).union(BureauHub.light(2, in: e.titleBar)).contains(p) {
                    return Hit(entry: e, index: nil, part: .content)
                }
                // Settings' back and forward, in its toolbar, are its own.
                if e.kind == .settings, !e.isFull,
                   BureauSettings.backButton().union(BureauSettings.forwardButton())
                       .contains(CGPoint(x: p.x - e.frame.minX, y: e.frame.maxY - p.y)) {
                    return Hit(entry: e, index: nil, part: .content)
                }
                // Photos' buttons in its toolbar too.
                if e.kind == .photos, e.titleBar.contains(p), photos.isControl(at: CGPoint(x: p.x - e.frame.minX, y: e.frame.maxY - p.y)) {
                    return Hit(entry: e, index: nil, part: .content)
                }
                if e.kind == .calendar, e.titleBar.contains(p), calendar.isControl(at: CGPoint(x: p.x - e.frame.minX, y: e.frame.maxY - p.y)) {
                    return Hit(entry: e, index: nil, part: .content)
                }
                if e.titleBar.contains(p) { return Hit(entry: e, index: nil, part: barPart(e.titleBar, p)) }
                let edge = edges(of: e.frame, at: p)
                if !edge.isEmpty { return Hit(entry: e, index: nil, part: .resize(edge)) }
                if e.frame.contains(p) { return Hit(entry: e, index: nil, part: .content) }
            case .mac:
                guard let ws = e.process?.windows else { continue }
                for i in ws.indices.reversed() {
                    let w = ws[i]
                    if e.macFull?.index == i {
                        if revealed === e, fullBar.contains(p) { return Hit(entry: e, index: i, part: barPart(fullBar, p)) }
                        if w.frame.contains(p) { return Hit(entry: e, index: i, part: .content) }
                        continue
                    }
                    if w.titled {
                        let bar = macBar(for: w.frame)
                        if bar.contains(p) { return Hit(entry: e, index: i, part: barPart(bar, p)) }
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
    /// A double click on a title bar, as on a Mac: the window takes the whole desk between the menu bar and the Dock
    /// (it is not full screen: both stay), and another double click gives it back the frame it had. A window moved or
    /// resized since it was zoomed is zoomed again.
    func toggleZoom(_ e: BureauEntry, index: Int?) {
        func near(_ a: CGRect, _ b: CGRect) -> Bool {
            abs(a.minX - b.minX) < 3 && abs(a.minY - b.minY) < 3 && abs(a.width - b.width) < 3 && abs(a.height - b.height) < 3
        }
        switch e.kind {
        case .wow, .files, .settings, .browser, .store, .photos, .calendar:
            let zoomed = CGRect(x: 0, y: Self.dockReserve, width: size.width, height: size.height - Self.menuHeight - Self.dockReserve)
            if let saved = e.zoomSaved, near(e.frame, zoomed) {
                e.frame = saved
                e.zoomSaved = nil
            } else {
                e.zoomSaved = e.frame
                e.frame = zoomed
            }
            if e.kind == .wow { gameFitsWindow(e) }
            view?.layout(e, animated: true)
            Self.log("\(e.name): zoom \(e.zoomSaved != nil ? "on" : "off"), \(Int(e.frame.width))x\(Int(e.frame.height))")
        case .mac:
            guard let i = index, let w = e.process?.windows[safe: i] else { return }
            let zoomed = CGRect(x: 0, y: Self.dockReserve, width: size.width,
                                height: size.height - Self.menuHeight - Self.macBar - Self.dockReserve)
            let to: CGRect
            if let saved = e.macZoom[i], near(w.frame, zoomed) {
                to = saved
                e.macZoom[i] = nil
            } else {
                e.macZoom[i] = w.frame
                to = zoomed
            }
            e.process?.setWindowFrame(i, to, free: false, send: true)
            view?.update(e)
            Self.log("\(e.name): window \(i) zoom \(e.macZoom[i] != nil ? "on" : "off"), \(Int(to.width))x\(Int(to.height))")
        }
    }

    /// The pointer's shape: the arrow, or a Mac's resize arrows over an edge a window is resized by (and while it is).
    enum PointerShape: String { case arrow, horizontal, vertical, diagonalUp, diagonalDown }

    var pointerShape: PointerShape {
        let edges: Edges
        if let r = resizing {
            edges = r.edges
        } else if moving == nil, movingMac == nil, captured == nil, let h = hit(at: cursor), case .resize(let e) = h.part {
            edges = e
        } else {
            return .arrow
        }
        let sideways = edges.contains(.left) || edges.contains(.right), down = edges.contains(.bottom)
        if sideways && down { return edges.contains(.left) ? .diagonalUp : .diagonalDown } // a bottom corner
        return down ? .vertical : .horizontal
    }

    func toggleFullScreen(_ e: BureauEntry, index: Int?) {
        switch e.kind {
        case .wow, .files, .settings, .browser, .store, .photos, .calendar:
            if let saved = e.savedFrame {
                e.frame = saved
                e.savedFrame = nil
            } else {
                e.savedFrame = e.frame
                e.frame = CGRect(origin: .zero, size: size)
            }
            if e.kind == .wow { gameFitsWindow(e) }
            view?.layout(e, animated: true)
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
    func minimize(_ e: BureauEntry) {
        e.minimized = true
        if captured === e { captured = nil }
        if revealed === e { revealed = nil }
        focused = entries.last { !$0.minimized }
        view?.restack()
        view?.chromeChanged()
        Self.log("\(e.name) minimized")
    }

    // MARK: what the menus do

    /// Every window of an app goes to the Dock, or of all the others.
    func hide(_ key: String) { for e in entries where e.key == key && !e.minimized { minimize(e) } }
    func hideOthers(than key: String?) { for e in entries where e.key != key && !e.minimized { minimize(e) } }
    func showAll() { for e in entries where e.minimized { focus(e) } }
    func quitKey(_ key: String) { for e in entries where e.key == key { close(e) } }

    /// The window in the middle of the room between the menu bar and the Dock.
    func center(_ e: BureauEntry) {
        let room = size.height - Self.menuHeight - Self.dockReserve
        e.frame.origin = CGPoint(x: ((size.width - e.frame.width) / 2).rounded(),
                                 y: (Self.dockReserve + max(room - e.frame.height, 0) / 2).rounded())
        view?.layout(e, animated: true)
    }

    /// A page in the browser, a tab of its own.
    func openInBrowser(_ address: String) {
        guard let url = URL(string: address) else { return }
        showBrowser()
        guard let b = focused?.browser, b.app == nil else { return }
        if b.current?.start == true { b.go(url) } else { b.newTab(url) }
    }

    /// The menu bar's date and time, as the view writes them.
    func clockText(_ now: Date) -> String { view?.clockText(now) ?? "" }

    // MARK: a display's desk on the phone (BureauRemote's /preview)

    /// The desk as it would be on a display of these points, drawn on the phone: to see it without the display.
    func preview(_ s: CGSize?) {
        guard !external, let v = view else { return }
        previewSize = s
        view = nil
        if let screen = v.window?.windowScene?.screen { attach(v, screen: screen) }
        for e in entries {
            e.frame.size = CGSize(width: min(e.frame.width, size.width), height: min(e.frame.height, size.height - Self.menuHeight - Self.dockReserve))
            if e.kind != .mac { center(e) }
        }
        v.setNeedsLayout()
    }
    private var previewSize: CGSize?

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

    func close(_ e: BureauEntry) {
        e.process?.stop()
        e.browser?.closeAll()
        if e.kind == .photos { photos.stop() }
        if e.kind == .calendar { calendar.stop() }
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

    /// A Mac app quit, if it runs (before it is deleted).
    func quitApp(at url: URL) {
        for e in entries where e.kind == .mac && e.key == url.path { close(e) }
    }

    /// The game closed, before its files go (Settings › Apps).
    func quitGame() {
        for e in entries where e.kind == .wow { close(e) }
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
            toggleStack()
            return
        }
        if item.key == "settings" {
            showSettings()
            return
        }
        if item.key == "store" {
            showStore()
            return
        }
        if let e = entries.first(where: { $0.key == item.key }) {
            focus(e)
            return
        }
        switch item.key {
        case "files":
            showFiles()
            view?.bounceOnce(item.key)
        case "photos":
            showPhotos()
            view?.bounceOnce(item.key)
        case "calendar":
            showCalendar()
            view?.bounceOnce(item.key)
        case "browser":
            showBrowser()
            view?.bounceOnce(item.key)
        case "wow":
            openWoW()
            view?.bounce(item.key)
        default:
            if let app = item.app {
                open(app)
                view?.bounce(item.key)
            } else if let web = BureauWebApps.shared.apps.first(where: { $0.key == item.key }) {
                openWebApp(web)
                view?.bounceOnce(item.key)
            }
        }
    }

    /// Settings, a window of the desk laid out as macOS's System Settings.
    func showSettings(page: BureauSettings.Page? = nil) {
        if let page { settings.go(page) }
        if let e = entries.first(where: { $0.kind == .settings }) {
            focus(e)
            return
        }
        view?.bounceOnce("settings")
        let e = BureauEntry(.settings, key: "settings", name: "Settings")
        let w: CGFloat = min(865, size.width - 40), h: CGFloat = min(625, size.height - Self.menuHeight - Self.dockReserve - 16)
        e.frame = CGRect(x: ((size.width - w) / 2).rounded(), y: (size.height - Self.menuHeight - 8 - h).rounded(), width: w, height: h)
        add(e)
    }

    /// The Store, a window of the desk: the apps of the user's own Store folder (iCloud Drive), to get or open
    /// (StoreClient, BureauStore).
    func showStore() {
        StoreClient.shared.start()
        if let e = entries.first(where: { $0.kind == .store }) {
            focus(e)
            return
        }
        view?.bounceOnce("store")
        let e = BureauEntry(.store, key: "store", name: "Store")
        let w: CGFloat = min(1080, size.width - 40), h: CGFloat = min(680, size.height - Self.menuHeight - Self.dockReserve - 16)
        e.frame = CGRect(x: ((size.width - w) / 2).rounded(), y: (size.height - Self.menuHeight - 8 - h).rounded(), width: w, height: h)
        add(e)
    }

    /// The iPhone's calendars and reminders (BureauCalendar).
    private func showCalendar() {
        let e = BureauEntry(.calendar, key: "calendar", name: "Calendar")
        let w: CGFloat = min(1020, size.width - 50), h: CGFloat = min(680, size.height - Self.menuHeight - Self.dockReserve - 16)
        e.frame = CGRect(x: ((size.width - w) / 2).rounded(), y: (size.height - Self.menuHeight - 8 - h).rounded(), width: w, height: h)
        add(e)
        calendar.start()
    }

    /// The iPhone's photo library (BureauPhotos).
    private func showPhotos() {
        let e = BureauEntry(.photos, key: "photos", name: "Photos")
        let w: CGFloat = min(1020, size.width - 50), h: CGFloat = min(680, size.height - Self.menuHeight - Self.dockReserve - 16)
        e.frame = CGRect(x: ((size.width - w) / 2).rounded(), y: (size.height - Self.menuHeight - 8 - h).rounded(), width: w, height: h)
        add(e)
        photos.start()
    }

    /// The Dock's icon that `match` picks, opened as a click on it would (the Store's Open button).
    func openDock(where match: (BureauDockItem) -> Bool) {
        if let i = dock.firstIndex(where: match) { open(dockItem: i) }
    }

    /// The browser, Safari's window: large, under the menu bar.
    private func showBrowser() {
        if let e = entries.first(where: { $0.key == "browser" }) {
            focus(e)
            return
        }
        openBrowserWindow(private: false)
    }

    /// A site's window as an app (BureauWebApps); its links to other sites open in the browser.
    private func openWebApp(_ app: BureauWebApp, reopening: (pages: [URL], active: Int)? = nil) {
        let e = BureauEntry(.browser, key: app.key, name: app.name)
        let b = BureauBrowser(restore: false, app: app, reopening: reopening)
        e.browser = b
        b.onExternal = { [weak self] url in
            guard let self else { return }
            self.showBrowser()
            guard let front = self.focused?.browser, front.app == nil else { return }
            if front.current?.start == true { front.go(url) } else { front.newTab(url) }
        }
        b.onChange = { [weak self, weak e] in
            guard let self, let e else { return }
            self.view?.browserChanged(e)
        }
        b.onEmpty = { [weak self, weak e] in
            guard let self, let e else { return }
            self.close(e)
        }
        let others = entries.filter { $0.browser?.app != nil }.count
        let w: CGFloat = min(1080, size.width - 60), h: CGFloat = min(760, size.height - Self.menuHeight - Self.dockReserve - 12)
        let step = CGFloat(others % 4) * 18
        e.frame = CGRect(x: ((size.width - w) / 2 + step).rounded(), y: (size.height - Self.menuHeight - 6 - h).rounded(), width: w, height: h)
        add(e)
        BureauBrowser.log("\(app.name): window \(Int(w))x\(Int(h))")
    }

    /// A browser window (⌘N), or a private one (⇧⌘N): the first opens the tabs left open, the others a new tab.
    private func openBrowserWindow(private isPrivate: Bool, reopening: (pages: [URL], active: Int)? = nil) {
        let others = entries.filter { $0.key == "browser" }.count
        let e = BureauEntry(.browser, key: "browser", name: BureauBrowser.appName)
        let b = BureauBrowser(private: isPrivate, restore: others == 0, reopening: reopening)
        e.browser = b
        b.onNewWindow = { [weak self] p in self?.openBrowserWindow(private: p) }
        b.onChange = { [weak self, weak e] in
            guard let self, let e else { return }
            self.view?.browserChanged(e)
        }
        b.onEmpty = { [weak self, weak e] in
            guard let self, let e else { return }
            self.close(e)
        }
        let w: CGFloat = min(1180, size.width - 40), h: CGFloat = min(780, size.height - Self.menuHeight - Self.dockReserve - 16)
        let step = CGFloat(others) * 22
        e.frame = CGRect(x: ((size.width - w) / 2 + step).rounded(), y: (size.height - Self.menuHeight - 8 - h - step).rounded(),
                         width: w, height: h)
        add(e)
        BureauBrowser.log("\(isPrivate ? "private " : "")window \(Int(w))x\(Int(h)), \(b.tabs.count) tabs")
    }

    private func showFiles() {
        if let e = entries.first(where: { $0.kind == .files }) {
            focus(e)
            return
        }
        let e = BureauEntry(.files, key: "files", name: "Files")
        let w: CGFloat = min(980, size.width - 60), h: CGFloat = min(620, size.height - Self.menuHeight - Self.dockReserve - 30)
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
                NotificationCenter.default.post(name: Self.stateChanged, object: nil) // the touch stick
            }
            p.onKeyboard = { [weak self, weak e] box in
                guard let self, let e else { return }
                self.gameKeyboard(e, box)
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

    /// The Finder's layout (2026-12-17): a toolbar the width of the window (the traffic lights over the sidebar, then
    /// back, the folder's name and the view switcher), the sidebar the full height, no path bar, as the Finder comes.
    static let toolbarHeight: CGFloat = 52
    static let sidebarWidth: CGFloat = 220
    /// The sidebar's places, under their "Favorites" heading.
    static let placesTop: CGFloat = 76
    static let placeHeight: CGFloat = 32
    /// The list's rows, under their heading.
    static let rowHeight: CGFloat = 26
    static let headerHeight: CGFloat = 26
    /// The icons' cells, from the content's top left.
    static let cell = CGSize(width: 114, height: 118)
    static let gridInset = CGPoint(x: 16, y: 14)

    enum ViewMode: String { case icons, list }
    private static let viewModeKey = "henge.files.viewMode"

    private(set) var places: [Place] = []
    private(set) var folder: URL?
    /// The folder's, and those the search keeps.
    private var all: [Item] = []
    private(set) var items: [Item] = []
    /// The search field: typed into, and what is in it.
    private(set) var searching = false
    private(set) var query = ""
    private var past: [URL] = [], future: [URL] = []
    private(set) var selected: Int?
    /// The first row shown: an item in the list, a row of icons in the icon view.
    private(set) var first = 0
    private(set) var viewMode = ViewMode(rawValue: UserDefaults.standard.string(forKey: BureauFiles.viewModeKey) ?? "") ?? .icons
    /// Icons per row, as Files' view last drew them (for scrolling).
    var columns = 1
    var onChange: (() -> Void)?

    /// What a scroll moves by: a row of the list or of icons.
    var scrollStep: CGFloat { viewMode == .icons ? Self.cell.height : Self.rowHeight }

    func setUp() {
        var p: [Place] = []
        if let home = BureauHub.home {
            p.append(Place(name: "Desktop", symbol: "menubar.dock.rectangle", url: home.appendingPathComponent("Desktop")))
            p.append(Place(name: "Documents", symbol: "doc", url: home.appendingPathComponent("Documents")))
            p.append(Place(name: "Downloads", symbol: "arrow.down.circle", url: home.appendingPathComponent("Downloads")))
        }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        p.append(Place(name: "Zereth", symbol: "iphone", url: docs))
        places = p
        if folder == nil, let start = p.first(where: { $0.name == "Downloads" }) ?? p.first { go(start.url) } else { load() }
    }

    var title: String {
        guard let folder else { return "Files" }
        return places.first { $0.url.standardizedFileURL == folder.standardizedFileURL }.map { DeskText.t($0.name) }
            ?? folder.lastPathComponent
    }

    // The toolbar's capsules, from the window's top left, where the Finder has them.
    static let backButton = CGRect(x: sidebarWidth + 9, y: 8, width: 36, height: 36)
    static let forwardButton = CGRect(x: sidebarWidth + 45, y: 8, width: 36, height: 36)
    static func searchField(_ width: CGFloat) -> CGRect { CGRect(x: width - 8 - 190, y: 8, width: 190, height: 36) }
    static func viewSwitch(_ width: CGFloat) -> CGRect { CGRect(x: searchField(width).minX - 8 - 82, y: 8, width: 82, height: 36) }

    /// The toolbar's buttons and field: not where the window is moved from.
    func isControl(at p: CGPoint, width: CGFloat) -> Bool {
        [Self.backButton, Self.forwardButton, Self.searchField(width), Self.viewSwitch(width)].contains { $0.contains(p) }
    }

    var canGoBack: Bool { !past.isEmpty }
    var canGoForward: Bool { !future.isEmpty }

    func back() {
        guard let to = past.popLast() else { return }
        if let folder { future.append(folder) }
        show(to)
    }

    func forward() {
        guard let to = future.popLast() else { return }
        if let folder { past.append(folder) }
        show(to)
    }

    /// Command's keys, and the search field's once it is clicked.
    func key(code: UInt16, chars: String, flags: UInt) {
        if flags & (1 << 20) != 0 {
            switch code {
            case 33: back()
            case 30: forward()
            case 126: up()
            case 18: setViewMode(.icons)
            case 19: setViewMode(.list)
            case 3: searching = true; onChange?()
            default: break
            }
            return
        }
        guard searching else { return }
        switch code {
        case 51: if !query.isEmpty { query.removeLast() }
        case 53: query = ""; searching = false
        case 36, 76: searching = false
        default:
            guard !chars.isEmpty, chars.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value != 127 && !(0xF700...0xF8FF).contains($0.value) }) else { return }
            query += chars
        }
        filter()
        onChange?()
    }

    private func filter() {
        let q = query.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        items = q.isEmpty ? all : all.filter { $0.name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).contains(q) }
        selected = nil
        first = 0
    }

    var atPlace: Bool {
        guard let folder else { return true }
        return places.contains { $0.url.standardizedFileURL == folder.standardizedFileURL }
    }

    func go(_ url: URL) {
        if let folder, folder.standardizedFileURL != url.standardizedFileURL {
            past.append(folder)
            future = []
        }
        show(url)
    }

    private func show(_ url: URL) {
        folder = url
        query = ""
        searching = false
        load()
    }

    func up() {
        guard let folder, !atPlace else { return }
        go(folder.deletingLastPathComponent())
    }

    func load() {
        guard let folder else { return }
        all = Self.items(in: folder).sorted { a, b in
            a.folder != b.folder ? a.folder : a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        filter()
        onChange?()
    }

    /// Shows the item's folder with the item selected.
    func reveal(_ url: URL) {
        go(url.deletingLastPathComponent())
        guard let i = items.firstIndex(where: { $0.url.standardizedFileURL == url.standardizedFileURL }) else { return }
        selected = i
        onChange?()
    }

    /// What a folder holds, unsorted.
    static func items(in folder: URL) -> [Item] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys,
                                                                 options: [.skipsHiddenFiles])) ?? []
        return urls.map { u in
            let v = try? u.resourceValues(forKeys: Set(keys))
            // An app (a bundle) is a file here, as in the Finder.
            let folder = (v?.isDirectory ?? false) && u.pathExtension != "app"
            return Item(url: u, name: u.lastPathComponent, folder: folder, size: Int64(v?.fileSize ?? 0),
                        date: v?.contentModificationDate)
        }
    }

    func scroll(by rows: Int) {
        let total = viewMode == .icons ? (items.count + max(columns, 1) - 1) / max(columns, 1) : items.count
        first = max(0, min(first + rows, max(total - 1, 0)))
        onChange?()
    }

    func setViewMode(_ m: ViewMode) {
        guard m != viewMode else { return }
        viewMode = m
        first = 0
        UserDefaults.standard.set(m.rawValue, forKey: Self.viewModeKey)
        onChange?()
    }

    /// A click in the window, from its top left (desk points), the window being `size`.
    func click(at p: CGPoint, size: CGSize, double: Bool) {
        if p.y >= Self.toolbarHeight { searching = false }
        if p.x < Self.sidebarWidth {
            let i = Int(floor((p.y - Self.placesTop) / Self.placeHeight))
            if p.y >= Self.placesTop, i >= 0, i < places.count { go(places[i].url) }
            return
        }
        if p.y < Self.toolbarHeight {
            let sw = Self.viewSwitch(size.width)
            searching = Self.searchField(size.width).contains(p)
            if sw.contains(p) { setViewMode(p.x < sw.midX ? .icons : .list) }
            if Self.backButton.contains(p) { back() }
            if Self.forwardButton.contains(p) { forward() }
            onChange?()
            return
        }
        let area = CGRect(x: Self.sidebarWidth, y: Self.toolbarHeight, width: size.width - Self.sidebarWidth,
                          height: size.height - Self.toolbarHeight)
        guard area.contains(p) else { return }
        var hit: Int?
        switch viewMode {
        case .list:
            let y = p.y - area.minY - Self.headerHeight
            if y >= 0 { hit = first + Int(y / Self.rowHeight) }
        case .icons:
            let cols = max(1, Int((area.width - 2 * Self.gridInset.x) / Self.cell.width))
            let x = p.x - area.minX - Self.gridInset.x, y = p.y - area.minY - Self.gridInset.y
            if x >= 0, y >= 0, Int(x / Self.cell.width) < cols {
                hit = (first + Int(y / Self.cell.height)) * cols + Int(x / Self.cell.width)
            }
        }
        guard let i = hit, i >= 0, i < items.count else {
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

/// The Downloads stack's grid, over the glass: its name, the newest items (icon and name), the button to Files.
final class BureauStackView: UIView {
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
        let hub = BureauHub.shared, light = DeskTheme.lightMode
        let ink = light ? UIColor(white: 0.11, alpha: 1) : UIColor.white
        var base: [NSAttributedString.Key: Any] = [.foregroundColor: ink]
        if !light {
            let shadow = NSShadow()
            shadow.shadowColor = UIColor(white: 0, alpha: 0.5)
            shadow.shadowBlurRadius = 2 * k
            shadow.shadowOffset = CGSize(width: 0, height: 1 * k)
            base[.shadow] = shadow
        }
        func attrs(_ size: CGFloat, _ weight: UIFont.Weight, _ extra: [NSAttributedString.Key: Any] = [:]) -> [NSAttributedString.Key: Any] {
            base.merging([.font: UIFont.systemFont(ofSize: size * k, weight: weight)]) { $1 }.merging(extra) { $1 }
        }
        let pad = BureauHub.stackPad * k, cell = CGSize(width: BureauHub.stackCell.width * k, height: BureauHub.stackCell.height * k)
        (DeskText.t("Downloads") as NSString).draw(at: CGPoint(x: pad + 4 * k, y: 12 * k), withAttributes: attrs(15, .bold))
        let items = hub.stackItems, cols = hub.stackGrid.cols
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byTruncatingMiddle
        if items.isEmpty {
            let a = attrs(13, .medium, [.paragraphStyle: para, .foregroundColor: ink.withAlphaComponent(0.7)])
            (DeskText.t("No items") as NSString).draw(in: CGRect(x: 0, y: BureauHub.stackHeader * k + cell.height / 2 - 9 * k,
                                                     width: bounds.width, height: 20 * k), withAttributes: a)
        }
        for (i, item) in items.enumerated() {
            let x = pad + CGFloat(i % cols) * cell.width, y = BureauHub.stackHeader * k + CGFloat(i / cols) * cell.height
            let side = 58 * k
            let icon = DeskIcons.item(item.url, folder: item.folder) ?? DeskIcons.fallbackItem(folder: item.folder)
            icon.draw(in: CGRect(x: x + (cell.width - side) / 2, y: y + 2 * k, width: side, height: side))
            let label = CGRect(x: x + 4 * k, y: y + side + 6 * k, width: cell.width - 8 * k, height: 28 * k)
            (item.name as NSString).draw(with: label, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                         attributes: attrs(11, .medium, [.paragraphStyle: para]), context: nil)
        }
        let b = BureauHub.stackButton(in: CGSize(width: bounds.width / k, height: bounds.height / k))
        let button = CGRect(x: b.minX * k, y: b.minY * k, width: b.width * k, height: b.height * k)
        (light ? UIColor(white: 0, alpha: 0.07) : UIColor(white: 1, alpha: 0.16)).setFill()
        UIBezierPath(roundedRect: button, cornerRadius: button.height / 2).fill()
        let title = DeskText.t("Open in Finder") as NSString, t = attrs(12.5, .semibold)
        let size = title.size(withAttributes: t)
        title.draw(at: CGPoint(x: button.midX - size.width / 2, y: button.midY - size.height / 2), withAttributes: t)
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
    private let wallpaperView = UIImageView()
    private let windows = UIView()
    private let menuBar = UIView()
    private let markView = UIImageView()
    private var menuLabels: [UILabel] = []
    private let menuHighlight = UIView()
    private let menuGlass = UIVisualEffectView(effect: nil)
    private let menuPanel = BureauMenuPanel()
    private let controlsView = UIImageView()
    private let clockLabel = UILabel()
    private let wifiView = UIImageView()
    private let batteryView = UIImageView()
    /// The Dock: iOS's Liquid Glass (DeskTheme.material), its icons in its content view.
    private let dockView = UIVisualEffectView(effect: nil)
    /// The Dock's icons, dots and separator, over its glass and not clipped by it: an icon jumps out of the Dock while
    /// its app is launched.
    private let dockItems = UIView()
    private let stackView = UIVisualEffectView(effect: nil)
    private let stackContent = BureauStackView()
    /// Downloads' last change, as its Dock icon shows it.
    private var downloadsStamp: Date?
    private var dockIcons: [UIImageView] = []
    private var dockDots: [UIView] = []
    private let dockSeparator = UIView()
    private let noteLabel = BureauPaddedLabel()
    private let arrow = CAShapeLayer()
    private var timer: Timer?
    private var iconCache: [String: UIImage] = [:]
    /// The menu bar's date and time, as a Mac's: in the desk's language (Settings › General), the day and the time
    /// side by side, the day capitalised and without commas ("Thu 17 Dec 15:38", "Jeu. 17 déc. 15:38").
    private var clockLanguage = ""
    private var clockDay = DateFormatter(), clockTime = DateFormatter()

    func clockText(_ now: Date) -> String {
        if clockLanguage != DeskText.language {
            clockLanguage = DeskText.language
            for (f, template) in [(DateFormatter(), "EEE d MMM"), (DateFormatter(), "jmm")] {
                f.locale = DeskText.locale
                f.setLocalizedDateFormatFromTemplate(template)
                if template == "jmm" { clockTime = f } else { clockDay = f }
            }
        }
        let day = clockDay.string(from: now).replacingOccurrences(of: ",", with: "")
        let capitalised = String(day.prefix(1)).uppercased() + String(day.dropFirst())
        return capitalised + " " + clockTime.string(from: now)
    }

    static let wallpaper = UIColor(red: 0.13, green: 0.16, blue: 0.20, alpha: 1)
    static let accent = UIColor(red: 0.47, green: 0.56, blue: 0.67, alpha: 1) // #7890AA

    /// This view's points per desk point.
    /// Always 1 since the canvas is laid out in the desk's own points and scaled as a whole (`fold`): words are set at a
    /// Mac's sizes, 13 points and not 19.5 on a display, whose letters have other shapes and gaps.
    private var k: CGFloat { canvas.bounds.width / max(hub.size.width, 1) }
    /// What the canvas is scaled by, from the desk's points to this view's.
    private var fold: CGFloat = 1

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        // Interactive only for the browser's pages, which fingers reach in touch mode (touchTarget): hit tests here
        // find nothing else.
        isUserInteractionEnabled = true
        canvas.backgroundColor = Self.wallpaper
        canvas.clipsToBounds = true
        addSubview(canvas)
        wallpaperView.contentMode = .scaleAspectFill
        wallpaperView.clipsToBounds = true
        canvas.addSubview(wallpaperView)
        canvas.addSubview(windows)
        // The menu bar is see-through, as macOS 27's: its words over the wallpaper, with a soft shadow on dark ones.
        clockLabel.textAlignment = .center
        menuHighlight.isHidden = true
        menuBar.addSubview(menuHighlight)
        for v in [markView, clockLabel, wifiView, batteryView, controlsView] as [UIView] {
            v.layer.shadowColor = UIColor.black.cgColor
            v.layer.shadowOffset = CGSize(width: 0, height: 1)
            menuBar.addSubview(v)
        }
        markView.contentMode = .scaleAspectFit
        controlsView.contentMode = .scaleAspectFit
        controlsView.image = UIImage(systemName: "switch.2", withConfiguration: UIImage.SymbolConfiguration(weight: .medium))
        wifiView.contentMode = .scaleAspectFit
        batteryView.contentMode = .scaleAspectFit
        canvas.addSubview(menuBar)
        dockSeparator.backgroundColor = UIColor(white: 1, alpha: 0.35)
        dockItems.addSubview(dockSeparator)
        canvas.addSubview(dockView)
        canvas.addSubview(dockItems)
        stackView.contentView.addSubview(stackContent)
        stackView.isHidden = true
        canvas.addSubview(stackView)
        menuGlass.contentView.addSubview(menuPanel)
        menuGlass.isHidden = true
        canvas.addSubview(menuGlass)
        UIDevice.current.isBatteryMonitoringEnabled = true
        NotificationCenter.default.addObserver(self, selector: #selector(themeChanged), name: DeskTheme.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(iconsArrived), name: BureauBrowserStore.iconsChanged, object: nil)
        applyTheme()
        noteLabel.textColor = UIColor(white: 1, alpha: 0.9)
        noteLabel.backgroundColor = UIColor(white: 0, alpha: 0.6)
        noteLabel.textAlignment = .center
        noteLabel.clipsToBounds = true
        noteLabel.isHidden = true
        canvas.addSubview(noteLabel)
        canvas.addSubview(keyPanel)
        Self.shape(arrow, .arrow)
        // Black with a white edge and a soft shadow, as a Mac's.
        arrow.fillColor = UIColor.black.cgColor
        arrow.strokeColor = UIColor.white.cgColor
        arrow.lineWidth = 1.3
        arrow.lineJoin = .round
        arrow.contentsScale = 4
        arrow.shadowColor = UIColor.black.cgColor
        arrow.shadowOpacity = 0.35
        arrow.shadowRadius = 1.6
        arrow.shadowOffset = CGSize(width: 0, height: 1)
        arrow.zPosition = 100
        canvas.layer.addSublayer(arrow)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }

    /// In touch mode on the phone, a finger on a browser's page is the page's (MacScreenUIView asks before taking it):
    /// the view WebKit has there, or nil for the desk's own handling. The browser comes to the front, its address field
    /// stops being typed into.
    func touchTarget(at windowPoint: CGPoint) -> UIView? {
        guard !hub.external, window != nil, k > 0 else { return nil }
        let c = canvas.convert(windowPoint, from: nil)
        let desk = CGPoint(x: c.x / k, y: hub.size.height - c.y / k)
        guard let h = hub.hit(at: desk), h.entry.kind == .browser, case .content = h.part, let b = h.entry.browser else { return nil }
        let e = h.entry
        let local = CGPoint(x: desk.x - e.frame.minX, y: e.frame.maxY - desk.y)
        guard b.pageArea(at: local), let web = b.current?.webView, web.window != nil else { return nil }
        if hub.focused !== e { hub.focus(e) }
        hub.endBrowserEditing(except: nil)
        return web.hitTest(web.convert(windowPoint, from: nil), with: nil) ?? web
    }

    /// What iOS put over the desk in this window (an alert, a page's menu): the view there, and the point in it.
    private weak var overlayView: UIView?
    func overlay(at p: CGPoint) -> (view: UIView, point: CGPoint, name: String)? {
        guard let window, k > 0 else { return nil }
        let at = canvas.convert(CGPoint(x: p.x * k, y: (hub.size.height - p.y) * k), to: nil)
        for v in window.subviews.reversed() {
            if isDescendant(of: v) { return nil }
            guard !v.isHidden, v.alpha > 0.01, v.hitTest(v.convert(at, from: nil), with: nil) != nil else { continue }
            overlayView = v
            return (v, v.convert(at, from: nil), String(describing: type(of: v)))
        }
        return nil
    }

    /// The same point in the view the pointer's finger was put down in.
    func overlayPoint(_ p: CGPoint) -> CGPoint? {
        guard let v = overlayView, v.window != nil else { return nil }
        return v.convert(canvas.convert(CGPoint(x: p.x * k, y: (hub.size.height - p.y) * k), to: nil), from: nil)
    }

    /// A rectangle of the desk in the window's points.
    func windowRect(fromDesk d: CGRect) -> CGRect { canvas.convert(rect(d), to: nil) }

    /// A distance on the desk (y up) in the window's points (y down).
    func windowDistance(_ d: CGPoint) -> CGPoint { CGPoint(x: d.x * k * fold, y: -d.y * k * fold) }

    /// A rectangle of the window (the phone's button) on the desk.
    func deskRect(fromWindow r: CGRect) -> CGRect {
        let c = canvas.convert(r, from: nil)
        return CGRect(x: c.minX / k, y: hub.size.height - c.maxY / k, width: c.width / k, height: c.height / k)
    }

    /// ⌘Tab's apps or ⌘Space's search, over everything but the pointer.
    private let keyPanel = BureauOverlayView()
    func keyPanelsChanged() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let icon: (String) -> UIImage? = { [weak self] key in
            guard let self else { return nil }
            if let item = self.hub.dock.first(where: { $0.key == key }) { return self.icon(for: item) }
            return nil
        }
        let f: CGRect, radius: CGFloat, paint: (CGRect) -> Void
        if hub.spotlight.open {
            f = hub.spotlight.frame(in: hub.size)
            radius = hub.spotlight.results.isEmpty ? f.height / 2 : 24
            paint = BureauOverlayView.spotlight(hub.spotlight, icon: icon)
        } else if hub.switcher.shown {
            f = hub.switcher.frame(in: hub.size)
            radius = 34
            paint = BureauOverlayView.switcher(hub.switcher, desk: hub.size, icon: icon)
        } else {
            keyPanel.hide()
            return
        }
        canvas.bringSubviewToFront(keyPanel)
        keyPanel.frame = f
        DeskTheme.round(keyPanel, radius)
        keyPanel.show(paint, scale: max(2, (2 * shownScale * fold).rounded()))
    }

    private let controlView = UIVisualEffectView(effect: nil)
    private let controlIcon = UIImageView()
    private let controlMenuView = UIVisualEffectView(effect: nil)
    private var controlRows: [UIView] = []

    /// The desk's button (drawn on a display; the phone has its own) and its menu, where the hub has them.
    func controlChanged() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if controlView.superview == nil {
            canvas.addSubview(controlView)
            controlView.contentView.addSubview(controlIcon)
            controlIcon.contentMode = .center
            canvas.addSubview(controlMenuView)
        }
        canvas.bringSubviewToFront(controlView)
        canvas.bringSubviewToFront(controlMenuView)
        canvas.bringSubviewToFront(noteLabel)
        let style: UIUserInterfaceStyle = DeskTheme.lightMode ? .light : .dark
        controlView.isHidden = !hub.external || !hub.running
        if hub.external, let b = hub.controlButton {
            controlView.effect = DeskTheme.material()
            controlView.overrideUserInterfaceStyle = style
            controlView.frame = rect(b)
            DeskTheme.round(controlView, controlView.bounds.height / 2)
            controlIcon.frame = controlView.bounds
            controlIcon.image = UIImage(systemName: "keyboard", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15 * k, weight: .medium))
            controlIcon.tintColor = DeskTheme.lightMode ? UIColor(white: 0.15, alpha: 1) : .white
        }
        controlRows.forEach { $0.removeFromSuperview() }
        controlRows = []
        guard let m = hub.controlMenu() else {
            controlMenuView.isHidden = true
            return
        }
        controlMenuView.isHidden = false
        controlMenuView.effect = DeskTheme.material()
        controlMenuView.overrideUserInterfaceStyle = style
        // A Mac's menus stay legible over anything (a video, a dark page): the glass gets a near-opaque backing.
        controlMenuView.contentView.backgroundColor = DeskTheme.lightMode ? UIColor(white: 0.96, alpha: 0.86) : UIColor(white: 0.17, alpha: 0.86)
        controlMenuView.frame = rect(m.panel)
        DeskTheme.round(controlMenuView, 12 * k)
        controlMenuView.layer.cornerRadius = 12 * k // the outline follows the glass's corners
        controlMenuView.layer.cornerCurve = .continuous
        controlMenuView.layer.borderWidth = max(0.5, 0.5 * k)
        controlMenuView.layer.borderColor = (DeskTheme.lightMode ? UIColor(white: 0, alpha: 0.16) : UIColor(white: 1, alpha: 0.16)).cgColor
        let ink = DeskTheme.lightMode ? UIColor(white: 0.1, alpha: 1) : UIColor.white
        let pointer = UserDefaults.standard.bool(forKey: MacScreenUIView.trackpadKey)
        for (i, item) in hub.controlItems.enumerated() where i < m.rows.count {
            var f = rect(m.rows[i])
            f.origin.x -= controlMenuView.frame.minX
            f.origin.y -= controlMenuView.frame.minY
            let row = UIView(frame: f)
            let (title, symbol, checked): (String, String, Bool) = {
                switch item {
                case .touch: return (DeskText.t("Touch"), "hand.point.up.left", !pointer)
                case .mouse: return (DeskText.t("Mouse"), "cursorarrow", pointer)
                case .exitFullScreen: return (DeskText.t("Exit Full Screen"), "arrow.down.right.and.arrow.up.left", false)
                }
            }()
            let check = UIImageView(image: checked ? UIImage(systemName: "checkmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11 * k, weight: .semibold)) : nil)
            check.tintColor = ink
            check.contentMode = .center
            check.frame = CGRect(x: 4 * k, y: 0, width: 18 * k, height: f.height)
            let icon = UIImageView(image: UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 13 * k)))
            icon.tintColor = ink
            icon.contentMode = .center
            icon.frame = CGRect(x: 24 * k, y: 0, width: 22 * k, height: f.height)
            let label = UILabel(frame: CGRect(x: 52 * k, y: 0, width: f.width - 56 * k, height: f.height))
            label.text = title
            label.font = .systemFont(ofSize: 13.5 * k)
            label.textColor = ink
            for v in [check, icon, label] as [UIView] { row.addSubview(v) }
            controlMenuView.contentView.addSubview(row)
            controlRows.append(row)
        }
    }

    func browserChanged(_ e: BureauEntry) {
        ((e.view as? BureauWindowView)?.content as? BureauBrowserView)?.refresh()
        refreshBars()
    }

    @objc private func themeChanged() {
        applyTheme()
        setNeedsLayout()
    }

    /// A site's icon came: the Dock's web apps wear theirs.
    @objc private func iconsArrived() {
        let missing = hub.dock.contains { $0.key.hasPrefix("web:") && iconCache[$0.key] == nil }
        if missing { dockChanged() }
    }

    /// The wallpaper, the glass and the menu bar's colours, as DeskTheme now has them.
    private var menuInk = UIColor.white

    /// The bar's words and icons where the menus have them, the open one's title lit, and its panel.
    func menusChanged() {
        let m = hub.menus, list = m.list, places = m.titles(list)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        func place(_ r: CGRect) -> CGRect {
            var f = rect(r)
            f.origin.y -= menuBar.frame.minY
            return f
        }
        var n = 0
        for (i, menu) in list.enumerated() {
            let f = place(places[i])
            func icon(_ v: UIImageView, _ w: CGFloat, _ h: CGFloat) {
                v.isHidden = places[i].isEmpty
                v.frame = CGRect(x: f.midX - w * k / 2, y: f.midY - h * k / 2, width: w * k, height: h * k)
            }
            switch menu.look {
            case .mark: icon(markView, 16, 16)
            case .battery: icon(batteryView, 27, 13)
            case .wifi: icon(wifiView, 18, 13.5)
            case .controls: icon(controlsView, 17, 14)
            case .clock:
                clockLabel.font = .systemFont(ofSize: 13 * k, weight: .medium)
                clockLabel.text = menu.title
                clockLabel.frame = f
            case .bold, .text:
                if n == menuLabels.count {
                    let l = UILabel()
                    l.textAlignment = .center
                    l.layer.shadowColor = UIColor.black.cgColor
                    l.layer.shadowOffset = CGSize(width: 0, height: 1)
                    l.layer.shadowOpacity = clockLabel.layer.shadowOpacity
                    l.textColor = menuInk
                    menuBar.addSubview(l)
                    menuLabels.append(l)
                }
                let l = menuLabels[n]
                n += 1
                l.isHidden = places[i].isEmpty
                l.text = menu.title
                l.font = .systemFont(ofSize: 13 * k, weight: menu.look == .bold ? .bold : .medium)
                l.layer.shadowRadius = 2 * k
                l.frame = f
            }
        }
        while menuLabels.count > n { menuLabels.removeLast().removeFromSuperview() }
        if let o = m.opened, !places[o].isEmpty {
            menuHighlight.isHidden = false
            menuHighlight.backgroundColor = menuInk.withAlphaComponent(0.18)
            menuHighlight.frame = place(places[o]).insetBy(dx: 0, dy: 3 * k)
            menuHighlight.layer.cornerRadius = menuHighlight.bounds.height / 2
        } else {
            menuHighlight.isHidden = true
        }
        if let p = m.panel() {
            menuGlass.isHidden = false
            menuGlass.frame = rect(p.frame)
            DeskTheme.round(menuGlass, 13 * k)
            menuPanel.k = k
            menuPanel.frame = menuGlass.bounds
            menuPanel.setNeedsDisplay()
            sharpen(menuPanel)
        } else {
            menuGlass.isHidden = true
        }
        sharpen(menuBar)
    }

    /// The traffic lights' signs, while the pointer is on them.
    func lightsHover(_ e: BureauEntry?, _ on: Bool) {
        guard let e else { return }
        (e.view as? BureauWindowView)?.setHover(on)
        (e.view as? BureauHostView)?.setHover(on)
    }

    private func applyTheme() {
        wallpaperView.image = DeskTheme.image
        dockView.effect = DeskTheme.material()
        stackView.effect = DeskTheme.material()
        // The glass light or dark as the phone's appearance is, as a Mac's Dock follows the Mac's; the menu bar's words
        // dark only over a bright wallpaper, as macOS 27's.
        let mode = DeskTheme.lightMode
        let style: UIUserInterfaceStyle = mode ? .light : .dark
        dockView.overrideUserInterfaceStyle = style
        stackView.overrideUserInterfaceStyle = style
        stackContent.setNeedsDisplay()
        if #unavailable(iOS 26.0) {
            dockView.layer.borderColor = UIColor(white: 1, alpha: 0.35).cgColor
        }
        let light = DeskTheme.isLight
        let ink = light ? UIColor(white: 0.11, alpha: 1) : UIColor.white
        menuInk = ink
        menuLabels.forEach { $0.textColor = ink }
        controlsView.tintColor = ink
        menuGlass.effect = DeskTheme.menuMaterial()
        menuGlass.overrideUserInterfaceStyle = style
        clockLabel.textColor = ink
        wifiView.tintColor = ink
        batteryView.tintColor = ink
        let words: [UIView] = [markView, clockLabel, wifiView, batteryView, controlsView]
        for v in words + menuLabels.map({ $0 as UIView }) { v.layer.shadowOpacity = light ? 0 : 0.3 }
        // An anthracite separator and small grey dots, as a Mac's Dock has them.
        dockSeparator.backgroundColor = mode ? UIColor(white: 0.22, alpha: 0.5) : UIColor(white: 0.06, alpha: 0.6)
        dockDots.forEach { $0.backgroundColor = mode ? UIColor(white: 0.22, alpha: 0.85) : UIColor(white: 0.6, alpha: 0.95) }
        markView.image = DeskIcons.mark(ink, size: 64)
        for e in hub.entries where e.view?.superview === windows { layout(e) }
        filesChanged()
        settingsChanged()
        refreshBars()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        timer?.invalidate()
        timer = nil
        guard let screen = window?.windowScene?.screen else {
            hub.detach(self)
            return
        }
        hub.watchDisplays()
        hub.attach(self, screen: screen)
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.hub.checkDisplay()
                self?.hub.tick()
                self?.refreshBars()
            }
        }
    }

    /// The screen's own pixels per point: 1 on an external display, whatever the phone's.
    private var shownScale: CGFloat { max(window?.windowScene?.screen.scale ?? traitCollection.displayScale, 1) }

    /// A desk rectangle (origin at the bottom left) on the canvas.
    private func rect(_ d: CGRect) -> CGRect {
        // On whole pixels: at 1.5 pixels per point an odd point falls between two, and all the window shows would be
        // resampled (the text soft on the 4K display, 2026-12-27).
        let s = shownScale * fold
        func snap(_ v: CGFloat) -> CGFloat { (v * k * s).rounded() / s }
        let x = snap(d.minX), y = snap(hub.size.height - d.maxY)
        return CGRect(x: x, y: y, width: snap(d.maxX) - x, height: snap(hub.size.height - d.minY) - y)
    }

    /// What the desk draws itself is drawn at twice a 1x display's pixels, as a Mac draws a Retina screen, then
    /// scaled down: text and curves without steps. An external display is 1x to iOS, whatever its pixels.
    private func sharpen(_ v: UIView) {
        guard shownScale < 2 else { return }
        if v is WKWebView || v is UIVisualEffectView { return }
        let detail = 2 * shownScale * max(fold, 1)
        if v.contentScaleFactor != detail { v.contentScaleFactor = detail }
        if v is UIImageView { v.layer.minificationFilter = .trilinear }
        for sub in v.subviews { sharpen(sub) }
    }

    // MARK: building

    func rebuild() {
        windows.subviews.forEach { $0.removeFromSuperview() }
        // Windows already minimized stay so, without flying to the Dock again.
        shownMinimized = Set(hub.entries.filter(\.minimized).map { ObjectIdentifier($0) })
        for e in hub.entries { add(e, restack: false) }
        dockChanged()
        setNeedsLayout()
    }

    func add(_ e: BureauEntry, restack again: Bool = true) {
        e.view?.removeFromSuperview()
        let v: UIView
        switch e.kind {
        case .mac: v = BureauHostView()
        case .wow: v = BureauWindowView(title: e.name, content: UIView())
        case .files: v = BureauWindowView(title: hub.files.title, content: BureauFilesView(), unified: true)
        case .settings: v = BureauWindowView(title: "", content: BureauSettingsView(), unified: true)
        case .store: v = BureauWindowView(title: "", content: BureauStoreView(), unified: true)
        case .photos: v = BureauWindowView(title: "", content: BureauPhotosView(), unified: true)
        case .calendar: v = BureauWindowView(title: "", content: BureauCalendarView(), unified: true)
        case .browser:
            let w = BureauWindowView(title: "", content: BureauBrowserView(browser: e.browser ?? BureauBrowser()), unified: true)
            if e.browser?.app != nil { w.barHeight = BureauHub.titleHeight }
            w.isUserInteractionEnabled = true // its pages take fingers (touchTarget)
            v = w
        }
        e.view = v
        windows.addSubview(v)
        layout(e)
        update(e)
        if again {
            restack()
            if e.kind != .mac { animateOpen(v) } // a Mac app's first window fades in when it comes (update)
        }
    }

    func remove(_ e: BureauEntry) {
        stopBounce(e.key)
        appeared.remove(ObjectIdentifier(e))
        shownMinimized.remove(ObjectIdentifier(e))
        if let remote = e.process?.remote, remote.parent != nil {
            remote.willMove(toParent: nil)
            remote.view.removeFromSuperview()
            remote.removeFromParent()
        }
        // Closing: the window shrinks a little and fades out, as on a Mac.
        if let v = e.view, !v.isHidden {
            UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseIn]) {
                v.alpha = 0
                if e.kind != .mac { v.transform = CGAffineTransform(scaleX: 0.94, y: 0.94) }
            } completion: { _ in v.removeFromSuperview() }
        } else {
            e.view?.removeFromSuperview()
        }
        e.view = nil
        refreshBars()
        placeCursor()
    }

    func restack() {
        NotificationCenter.default.post(name: BureauHub.stateChanged, object: nil) // the front window may be full screen
        for e in hub.entries { if let v = e.view { windows.bringSubviewToFront(v) } }
        for e in hub.entries {
            let id = ObjectIdentifier(e)
            if let v = e.view, e.minimized != shownMinimized.contains(id) {
                if e.minimized { shownMinimized.insert(id) } else { shownMinimized.remove(id) }
                animateMinimize(e, v, down: e.minimized)
            } else if !animating.contains(id) {
                e.view?.isHidden = e.minimized
            }
            (e.view as? BureauWindowView)?.active = e === hub.focused
            if e.kind == .mac { updateTitleBars(e) }
        }
        refreshBars()
    }

    /// Full screen came or went, or its title bar or the Dock shows or hides.
    func chromeChanged() {
        NotificationCenter.default.post(name: BureauHub.stateChanged, object: nil)
        controlChanged()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        menuBar.isHidden = hub.chromeHidden
        dockView.isHidden = hub.chromeHidden && !hub.dockShown
        dockItems.isHidden = dockView.isHidden
        placeStack()
        for e in hub.entries { layout(e) }
        CATransaction.commit()
        refreshBars()
        placeCursor()
    }

    /// The title bars over a Mac app's windows, where the process last put them.
    private func updateTitleBars(_ e: BureauEntry) {
        guard let host = e.view as? BureauHostView else { return }
        var frames: [CGRect] = [], shadows: [CGRect] = []
        for (i, w) in (e.process?.windows ?? []).enumerated() where w.titled {
            if e.macFull?.index == i {
                if hub.revealed === e { frames.append(rect(hub.fullBar)) } // over the window, while the pointer is at the top
            } else {
                let bar = rect(hub.macBar(for: w.frame))
                frames.append(bar)
                shadows.append(bar.union(rect(w.frame)))
            }
        }
        host.setBars(frames, title: e.name, active: e === hub.focused, k: k)
        host.bars.forEach { sharpen($0) }
        host.setShadows(shadows, active: e === hub.focused, k: k)
    }

    /// What a process now has: its screen's context, or its view controller.
    func update(_ e: BureauEntry) {
        switch e.kind {
        case .mac:
            (e.view as? BureauHostView)?.show(e.process?.contextID ?? 0)
            if let v = e.view, !(e.process?.windows.isEmpty ?? true), !appeared.contains(ObjectIdentifier(e)) {
                appeared.insert(ObjectIdentifier(e))
                stopBounce(e.key)
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 0
                fade.toValue = 1
                fade.duration = 0.25
                v.layer.add(fade, forKey: "open")
            }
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
            stopBounce(e.key)
            BureauHub.log("World of Warcraft's window shows its process's view controller")
        case .files:
            filesChanged()
        case .settings:
            settingsChanged()
        case .store:
            storeChanged()
        case .photos:
            photosChanged()
        case .calendar:
            calendarChanged()
        case .browser:
            browserChanged(e)
        }
        refreshBars()
    }

    func storeChanged() {
        guard let e = hub.entries.first(where: { $0.kind == .store }), let w = e.view as? BureauWindowView else { return }
        (w.content as? BureauStoreView)?.refresh()
    }

    func calendarChanged() {
        guard let e = hub.entries.first(where: { $0.kind == .calendar }), let w = e.view as? BureauWindowView else { return }
        (w.content as? BureauCalendarView)?.refresh()
    }

    func photosChanged() {
        guard let e = hub.entries.first(where: { $0.kind == .photos }), let w = e.view as? BureauWindowView else { return }
        (w.content as? BureauPhotosView)?.refresh()
    }

    func settingsChanged() {
        guard let e = hub.entries.first(where: { $0.kind == .settings }), let w = e.view as? BureauWindowView else { return }
        (w.content as? BureauSettingsView)?.refresh()
    }

    func filesChanged() {
        guard let e = hub.entries.first(where: { $0.kind == .files }), let w = e.view as? BureauWindowView else { return }
        w.title = hub.files.title
        (w.content as? BureauFilesView)?.setNeedsDisplay()
    }

    func dockChanged() {
        dockIcons.forEach { $0.removeFromSuperview() }
        dockDots.forEach { $0.removeFromSuperview() }
        dockImages = hub.dock.map { icon(for: $0) }
        dockIcons = hub.dock.map { _ in
            let v = UIImageView()
            v.contentMode = .scaleAspectFit
            dockItems.addSubview(v)
            return v
        }
        let light = DeskTheme.lightMode
        dockDots = hub.dock.map { _ in
            let d = UIView()
            d.backgroundColor = light ? UIColor(white: 0.22, alpha: 0.85) : UIColor(white: 0.6, alpha: 0.95)
            dockItems.addSubview(d)
            return d
        }
        setNeedsLayout()
        refreshBars()
    }

    /// Each Dock icon at its own size, before it is drawn at the Dock's.
    private var dockImages: [UIImage?] = []

    /// The icon drawn at exactly the pixels it has in the Dock: 512 pixels squeezed into 84 by the display itself lose
    /// most of them, and the edges come out in steps (seen on the 4K display, 2026-12-27).
    private func fitDockIcon(_ i: Int) {
        guard i < dockIcons.count, i < dockImages.count, let image = dockImages[i] else { return }
        let v = dockIcons[i], s = shownScale * fold
        let side = (v.bounds.width * s).rounded()
        guard side > 0 else { return }
        if let shown = v.image, shown.scale == s, abs(shown.size.width * s - side) < 0.5, v.tag == image.hash { return }
        v.tag = image.hash
        v.image = DeskIcons.fit(image, pixels: side, scale: s)
    }

    // MARK: placing

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let s0 = hub.size, fit = min(bounds.width / max(s0.width, 1), bounds.height / max(s0.height, 1))
        fold = max(fit, 0.01)
        let corner = CGPoint(x: ((bounds.width - s0.width * fit) / 2).rounded(), y: ((bounds.height - s0.height * fit) / 2).rounded())
        canvas.transform = .identity
        canvas.bounds = CGRect(origin: .zero, size: s0)
        canvas.center = CGPoint(x: corner.x + s0.width * fit / 2, y: corner.y + s0.height * fit / 2)
        canvas.transform = CGAffineTransform(scaleX: fit, y: fit)
        // A 1x display: symbols and the photos' thumbnails are made for the pixels they are drawn at.
        if shownScale < 2 { canvas.traitOverrides.displayScale = max(2, (2 * shownScale * fold).rounded()) }
        wallpaperView.frame = canvas.bounds
        windows.frame = canvas.bounds
        for e in hub.entries { layout(e) }
        let s = hub.size
        menuBar.frame = rect(CGRect(x: 0, y: s.height - BureauHub.menuHeight, width: s.width, height: BureauHub.menuHeight))
        menusChanged()
        for v in [markView, clockLabel, wifiView, batteryView, controlsView] as [UIView] { v.layer.shadowRadius = 2 * k }
        let dock = hub.dockLayout()
        dockView.frame = rect(dock.frame)
        dockItems.frame = dockView.frame
        DeskTheme.round(dockView, (dock.frame.height * 0.33).rounded() * k)
        if #unavailable(iOS 26.0) { dockView.layer.borderWidth = max(1, 0.5 * k) }
        for (i, r) in dock.items.enumerated() where i < dockIcons.count {
            var f = rect(r)
            f.origin.x -= dockView.frame.minX
            f.origin.y -= dockView.frame.minY
            dockIcons[i].frame = f
            fitDockIcon(i)
            dockDots[i].frame = CGRect(x: f.midX - 1.75 * k, y: f.maxY + 0.5 * k, width: 3.5 * k, height: 3.5 * k)
            dockDots[i].layer.cornerRadius = 1.75 * k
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
        dockItems.isHidden = dockView.isHidden
        sharpen(dockItems)
        placeStack()
        controlChanged()
        noteLabel.font = .systemFont(ofSize: 14 * k, weight: .medium)
        noteLabel.inset = 10 * k
        arrow.transform = CATransform3DMakeScale(k, k, 1)
        CATransaction.commit()
        refreshBars()
        placeCursor()
    }

    func layout(_ e: BureauEntry, animated: Bool = false) {
        guard let v = e.view else { return }
        if animated {
            UIView.animate(withDuration: 0.28, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState]) { self.place(e, v) }
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        place(e, v)
        CATransaction.commit()
    }

    private func place(_ e: BureauEntry, _ v: UIView) {
        if !animating.contains(ObjectIdentifier(e)) { v.isHidden = e.minimized }
        func put(_ r: CGRect) {
            v.bounds = CGRect(origin: .zero, size: r.size)
            v.center = CGPoint(x: r.midX, y: r.midY)
        }
        switch e.kind {
        case .mac:
            put(canvas.bounds)
            (v as? BureauHostView)?.place(desk: hub.size, k: k)
            updateTitleBars(e)
        case .wow, .files, .settings, .browser, .store, .photos, .calendar:
            if let bv = (v as? BureauWindowView)?.content as? BureauBrowserView {
                bv.k = k
                bv.fold = fold
            }
            put(rect(e.frame))
            (v as? BureauWindowView)?.place(k: k, full: e.isFull, showBar: hub.revealed === e)
            if e.kind == .wow, let rv = e.process?.remote?.view, let w = v as? BureauWindowView {
                // The game's screen at its points, drawn larger to fill the window's pixels.
                let c = w.content.bounds, g = e.gameSize
                rv.transform = .identity
                rv.bounds = CGRect(origin: .zero, size: g)
                rv.center = CGPoint(x: c.midX, y: c.midY)
                rv.transform = CGAffineTransform(scaleX: c.width / max(g.width, 1), y: c.height / max(g.height, 1))
            }
            if let w = v as? BureauWindowView {
                sharpen(w.bar)
                if e.kind != .wow { sharpen(w.content) }
            }
        }
    }

    // MARK: animations, as macOS's

    /// Shift held on the yellow button or the Dock icon: the next minimize or restore is slowed down, as on a Mac.
    var slowMotion = false
    /// Windows being minimized or restored: shown until their animation ends.
    private var animating: Set<ObjectIdentifier> = []
    /// Windows shown minimized, to animate the change when it comes.
    private var shownMinimized: Set<ObjectIdentifier> = []
    /// Apps whose Dock icon jumps until their first window shows.
    private var bouncing: Set<String> = []
    /// Mac apps whose windows have shown once (their first window fades in).
    private var appeared: Set<ObjectIdentifier> = []

    /// A window opening: it grows a little into place and fades in (on its layer only: its frame stays its own).
    private func animateOpen(_ v: UIView) {
        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.fromValue = 0.93
        grow.toValue = 1
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        let both = CAAnimationGroup()
        both.animations = [grow, fade]
        both.duration = 0.22
        both.timingFunction = CAMediaTimingFunction(name: .easeOut)
        v.layer.add(both, forKey: "open")
    }

    /// The Dock icon of an app being launched jumps, as on a Mac, until `stopBounce`.
    func bounce(_ key: String) {
        guard DeskTheme.dockBounces, let i = hub.dock.firstIndex(where: { $0.key == key }), i < dockIcons.count, !bouncing.contains(key) else { return }
        bouncing.insert(key)
        let a = CAKeyframeAnimation(keyPath: "transform.translation.y")
        a.values = [0, -BureauHub.dockIcon * 0.5 * k, 0]
        a.keyTimes = [0, 0.45, 1]
        a.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .easeIn)]
        a.duration = 0.6
        a.repeatCount = .infinity
        dockIcons[i].layer.add(a, forKey: "bounce")
    }

    /// The icon lands where it is in its jump.
    func stopBounce(_ key: String) {
        guard bouncing.remove(key) != nil, let i = hub.dock.firstIndex(where: { $0.key == key }), i < dockIcons.count else { return }
        let layer = dockIcons[i].layer
        let y = (layer.presentation()?.value(forKeyPath: "transform.translation.y") as? CGFloat) ?? 0
        layer.removeAnimation(forKey: "bounce")
        guard y < -0.5 else { return }
        let land = CABasicAnimation(keyPath: "transform.translation.y")
        land.fromValue = y
        land.toValue = 0
        land.duration = 0.25 * Double(min(1, -y / max(BureauHub.dockIcon * 0.5 * k, 1)))
        land.timingFunction = CAMediaTimingFunction(name: .easeIn)
        layer.add(land, forKey: "land")
    }

    /// A window that opens at once (Files, Settings): one jump of its icon, as a Mac gives an app that is quick.
    func bounceOnce(_ key: String) {
        bounce(key)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.stopBounce(key) }
    }

    /// A Dock icon pressed: darker until it is let go, as on a Mac.
    func pressDock(_ index: Int?) {
        for (i, v) in dockIcons.enumerated() { v.alpha = i == index ? 0.55 : 1 }
    }

    /// Where a window goes when it is minimized: its Dock icon, on the canvas.
    private func dockTarget(_ e: BureauEntry) -> CGRect? {
        let layout = hub.dockLayout()
        guard let i = hub.dock.firstIndex(where: { $0.key == e.key }), i < layout.items.count else { return nil }
        return rect(layout.items[i])
    }

    /// The window's own frame on the canvas: the window Henge X draws, or a Mac app's front window with its bar.
    private func windowRect(_ e: BureauEntry) -> CGRect? {
        switch e.kind {
        case .mac:
            guard let w = e.process?.windows.last(where: { $0.titled }) ?? e.process?.windows.last else { return nil }
            return rect(w.frame.union(hub.macBar(for: w.frame)))
        default:
            return rect(e.frame)
        }
    }

    /// The transform that puts the window on its Dock icon (macOS's scale effect), for a view of this centre.
    private func minimizedTransform(_ e: BureauEntry, _ v: UIView) -> CGAffineTransform? {
        guard let target = dockTarget(e), let source = windowRect(e), source.width > 0, source.height > 0 else { return nil }
        let s = min(target.width / source.width, target.height / source.height)
        let c = v.center
        let tx = target.midX - c.x - s * (source.midX - c.x), ty = target.midY - c.y - s * (source.midY - c.y)
        return CGAffineTransform(translationX: tx, y: ty).scaledBy(x: s, y: s)
    }

    /// Minimized or brought back from the Dock: the window shrinks into its icon, or grows out of it.
    private func animateMinimize(_ e: BureauEntry, _ v: UIView, down: Bool) {
        guard let t = minimizedTransform(e, v) else {
            v.isHidden = e.minimized
            return
        }
        let id = ObjectIdentifier(e)
        animating.insert(id)
        v.isHidden = false
        if !down {
            v.transform = t
            v.alpha = 0.3
        }
        let slow = slowMotion ? 8.0 : 1
        slowMotion = false
        UIView.animate(withDuration: (down ? 0.34 : 0.3) * slow, delay: 0, options: [down ? .curveEaseIn : .curveEaseOut]) {
            v.transform = down ? t : .identity
            v.alpha = down ? 0.3 : 1
        } completion: { [weak self] _ in
            self?.animating.remove(id)
            v.transform = .identity
            v.alpha = 1
            v.isHidden = e.minimized
        }
    }

    /// The desk as a JPEG, one pixel per point of the desk at scale 1 (BureauRemote): what is on the canvas, the apps'
    /// screens and the pointer included.
    /// The Mac apps' screens come as pictures from their processes (`overlays`, by entry): what Henge X hosts from
    /// another process is left out of a picture of its own views, so each goes in, for the picture only, where the
    /// app's screen is, under its title bars and the apps in front of it.
    func snapshot(scale: CGFloat, overlays: [ObjectIdentifier: UIImage] = [:]) -> Data? {
        let b = canvas.bounds
        guard b.width > 0, window != nil else { return nil }
        var added: [CALayer] = []
        for e in hub.entries where e.kind == .mac {
            guard let image = overlays[ObjectIdentifier(e)], let host = e.view as? BureauHostView else { continue }
            added.append(host.still(image))
        }
        defer {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            added.forEach { $0.removeFromSuperlayer() }
            CATransaction.commit()
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = hub.size.width / b.width * max(0.1, min(scale, 2))
        format.opaque = true
        // As the screen shows it (the glass included, which a layer's own drawing leaves out); the layer's drawing if
        // iOS can't.
        let image = UIGraphicsImageRenderer(bounds: b, format: format).image { ctx in
            if !canvas.drawHierarchy(in: b, afterScreenUpdates: true) { canvas.layer.render(in: ctx.cgContext) }
        }
        return image.jpegData(compressionQuality: 0.8)
    }

    private var shownShape = BureauHub.PointerShape.arrow

    /// The pointer drawn as the arrow (its tip at the point) or as a double-headed arrow centred on it: sideways for a
    /// left or right edge, up and down for the bottom edge, slanted for a bottom corner, as a Mac shows them.
    private static func shape(_ layer: CAShapeLayer, _ shape: BureauHub.PointerShape) {
        let path = UIBezierPath()
        if shape == .arrow {
            path.move(to: .zero)
            for p in [CGPoint(x: 0, y: 17), CGPoint(x: 4.2, y: 12.8), CGPoint(x: 7.2, y: 19.4), CGPoint(x: 10, y: 18.2),
                      CGPoint(x: 7.1, y: 11.8), CGPoint(x: 12.6, y: 11.8)] { path.addLine(to: p) }
            path.close()
            layer.path = path.cgPath
            layer.bounds = CGRect(x: 0, y: 0, width: 13, height: 20)
            layer.anchorPoint = .zero
            return
        }
        // Sideways in a 22-point box, centred on (11, 11), then turned for the other shapes.
        let pts = [CGPoint(x: 1, y: 11), CGPoint(x: 6.5, y: 5.5), CGPoint(x: 6.5, y: 9), CGPoint(x: 15.5, y: 9),
                   CGPoint(x: 15.5, y: 5.5), CGPoint(x: 21, y: 11), CGPoint(x: 15.5, y: 16.5), CGPoint(x: 15.5, y: 13),
                   CGPoint(x: 6.5, y: 13), CGPoint(x: 6.5, y: 16.5)]
        path.move(to: pts[0])
        for p in pts.dropFirst() { path.addLine(to: p) }
        path.close()
        let angle: CGFloat
        switch shape {
        case .vertical: angle = .pi / 2
        case .diagonalDown: angle = .pi / 4 // top left to bottom right: a bottom right corner
        case .diagonalUp: angle = -.pi / 4 // bottom left to top right: a bottom left corner
        default: angle = 0
        }
        if angle != 0 {
            path.apply(CGAffineTransform(translationX: -11, y: -11))
            path.apply(CGAffineTransform(rotationAngle: angle))
            path.apply(CGAffineTransform(translationX: 11, y: 11))
        }
        layer.path = path.cgPath
        layer.bounds = CGRect(x: 0, y: 0, width: 22, height: 22)
        layer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
    }

    func placeCursor() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let shape = hub.pointerShape
        if shape != shownShape {
            shownShape = shape
            Self.shape(arrow, shape)
        }
        let at = CGPoint(x: hub.cursor.x * k, y: (hub.size.height - hub.cursor.y) * k)
        // Over what iOS puts on the desk too (an alert, a page's menu), which covers the canvas.
        if hub.external, let window, let last = window.subviews.last, !isDescendant(of: last) {
            if arrow.superlayer !== window.layer {
                window.layer.addSublayer(arrow)
                arrow.zPosition = 100_000
            }
            arrow.setAffineTransform(CGAffineTransform(scaleX: fold, y: fold))
            arrow.position = canvas.convert(at, to: nil)
        } else {
            if arrow.superlayer !== canvas.layer {
                canvas.layer.addSublayer(arrow)
                arrow.zPosition = 100
                arrow.setAffineTransform(.identity)
            }
            arrow.position = at
        }
        // Fingers on the phone have no pointer: none in touch mode, unless a mouse is paired.
        let touching = !UserDefaults.standard.bool(forKey: MacScreenUIView.trackpadKey) && GCMouse.current == nil
        arrow.isHidden = !hub.running || hub.pointerInGame || touching
        CATransaction.commit()
    }

    /// The Downloads grid where the hub has it, or none.
    private func placeStack() {
        guard let f = hub.stackFrame() else {
            stackView.isHidden = true
            return
        }
        stackView.isHidden = false
        let r = rect(f) // bounds and centre: the grid may be mid-animation
        stackView.bounds = CGRect(origin: .zero, size: r.size)
        stackView.center = CGPoint(x: r.midX, y: r.midY)
        DeskTheme.round(stackView, 18 * k)
        if #unavailable(iOS 26.0) {
            stackView.layer.borderColor = UIColor(white: 1, alpha: 0.35).cgColor
            stackView.layer.borderWidth = max(1, 0.5 * k)
        }
        stackContent.frame = stackView.bounds
        stackContent.k = k
        sharpen(stackContent)
        stackContent.setNeedsDisplay()
    }

    func stackChanged() {
        if hub.stackOpen {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            placeStack()
            CATransaction.commit()
            stackView.alpha = 0
            stackView.transform = CGAffineTransform(translationX: 0, y: stackView.bounds.height * 0.06).scaledBy(x: 0.92, y: 0.92)
            UIView.animate(withDuration: 0.24, delay: 0, usingSpringWithDamping: 0.86, initialSpringVelocity: 0) {
                self.stackView.alpha = 1
                self.stackView.transform = .identity
            }
        } else if !stackView.isHidden {
            UIView.animate(withDuration: 0.15, delay: 0, options: [.curveEaseIn]) {
                self.stackView.alpha = 0
            } completion: { _ in
                guard !self.hub.stackOpen else { return }
                self.stackView.isHidden = true
                self.stackView.alpha = 1
            }
        }
        refreshStackIcon(force: true)
    }

    /// The Downloads icon again, when Downloads changed (checked every second, with the clock).
    private func refreshStackIcon(force: Bool = false) {
        guard let i = hub.dock.firstIndex(where: { $0.key == "downloads" }), i < dockIcons.count, let d = hub.downloads else { return }
        let stamp = (try? d.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        guard force || stamp != downloadsStamp else { return }
        downloadsStamp = stamp
        if i < dockImages.count { dockImages[i] = stackIcon() }
        fitDockIcon(i)
    }

    /// The Downloads stack in the Dock: its newest items piled up, as a Mac's Dock shows a stack; its folder when empty.
    private func stackIcon() -> UIImage? {
        let recent = Array(hub.recentDownloads().prefix(3))
        guard !recent.isEmpty else {
            let folder = DeskIcons.own("downloads") ?? DeskIcons.downloads
            let s: CGFloat = 256, side = s * 0.84
            return UIGraphicsImageRenderer(size: CGSize(width: s, height: s)).image { _ in
                folder.draw(in: CGRect(x: (s - side) / 2, y: (s - side) / 2, width: side, height: side))
            }
        }
        let s: CGFloat = 256
        return UIGraphicsImageRenderer(size: CGSize(width: s, height: s)).image { r in
            let c = r.cgContext
            for (j, item) in recent.enumerated().reversed() {
                let image = DeskIcons.item(item.url, folder: item.folder) ?? DeskIcons.fallbackItem(folder: item.folder)
                c.saveGState()
                c.translateBy(x: s / 2, y: s * 0.56 - CGFloat(j) * s * 0.075)
                c.rotate(by: CGFloat([0, -0.08, 0.09][j]))
                c.setShadow(offset: CGSize(width: 0, height: 3), blur: 8, color: UIColor(white: 0, alpha: 0.3).cgColor)
                let side = s * 0.82
                image.draw(in: CGRect(x: -side / 2, y: -side / 2, width: side, height: side))
                c.restoreGState()
            }
        }
    }

    private func refreshBars() {
        DeskTheme.followAppearance()
        for e in hub.entries where bouncing.contains(e.key) {
            if let p = e.process, !p.running || (!p.status.isEmpty && !p.status.hasSuffix("…")) { stopBounce(e.key) }
        }
        // Settings' pages that show what changes on its own (apps being added, the pairing file, the log's size).
        if [.apps, .jit, .log, .passwords, .wifi, .battery, .storage, .displays].contains(hub.settings.page), hub.entries.contains(where: { $0.kind == .settings }) {
            settingsChanged()
        }
        // The Store's copies under way move on their own.
        if hub.entries.contains(where: { $0.kind == .store }) {
            storeChanged()
            StoreClient.shared.refreshIfStale()
        }
        refreshStackIcon()
        if hub.menus.opened == nil { menusChanged() }
        let level = UIDevice.current.batteryLevel, state = UIDevice.current.batteryState
        let battery = state == .charging || state == .full ? "battery.100percent.bolt"
            : level < 0 ? "battery.100percent" : level < 0.13 ? "battery.0percent" : level < 0.38 ? "battery.25percent"
            : level < 0.63 ? "battery.50percent" : level < 0.88 ? "battery.75percent" : "battery.100percent"
        batteryView.image = UIImage(systemName: battery)
        wifiView.image = DeskTheme.network.wifi ? UIImage(systemName: "wifi") : nil
        for (i, item) in hub.dock.enumerated() where i < dockDots.count {
            dockDots[i].isHidden = !DeskTheme.dockDots || !hub.isRunning(item.key)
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
        if item.key == "downloads" { return stackIcon() }
        if let cached = iconCache[item.key] { return cached }
        var image: UIImage?
        switch item.key {
        case "files": image = DeskIcons.own("finder") ?? DeskIcons.files
        case "browser": image = DeskIcons.own("safari") ?? DeskIcons.browser
        case "settings": image = DeskIcons.own("settings") ?? DeskIcons.settings
        case "store": image = DeskIcons.store
        case "calendar": image = DeskIcons.own("web-icloud.com-calendar") ?? Self.symbolIcon("calendar", background: UIColor(red: 0.93, green: 0.27, blue: 0.23, alpha: 1))
        case "photos": image = DeskIcons.own("photos") ?? Self.symbolIcon("photo.on.rectangle.angled", background: UIColor(red: 0.95, green: 0.45, blue: 0.2, alpha: 1))
        case "wow": image = Self.gameIcon()
        case let key where key.hasPrefix("web:"):
            image = BureauWebApps.shared.apps.first { $0.key == key }.flatMap { BureauWebApps.shared.icon($0) }
            // Until the site's icon comes (iconsArrived).
            if image == nil { return Self.symbolIcon("globe", background: UIColor(white: 0.35, alpha: 1)) }
        default:
            image = item.app.flatMap { Self.appIcon($0.url) } ?? Self.symbolIcon("app.fill", background: UIColor(white: 0.35, alpha: 1))
        }
        image = image.map { DeskIcons.asMacIcon($0) }
        iconCache[item.key] = image
        return image
    }

    /// World of Warcraft's icon: the Mac's, copied at install, or the one shipped with its process.
    static func gameIcon() -> UIImage? {
        let icns = Bundle.main.builtInPlugInsURL?.appendingPathComponent("HengeWoWProcess.appex/wow.icns")
        return DeskIcons.own("game") ?? icns.flatMap { Self.icns($0) } ?? DeskIcons.game
    }

    /// A Mac app's icon: its .icns (CFBundleIconFile), read by ImageIO.
    static func appIcon(_ app: URL) -> UIImage? {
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

extension BureauUIView {
    /// While the desk's smoothness is measured (BureauSmooth): parts of it left out, all back with none.
    func leaveOut(_ off: Set<String>) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dockView.effect = off.contains("glass") ? nil : DeskTheme.material()
        windows.isHidden = off.contains("windows")
        wallpaperView.isHidden = off.contains("wallpaper")
        let none = off.contains("shadows")
        for v in [markView, clockLabel, wifiView, batteryView, controlsView] as [UIView] { v.layer.opacity = none ? 0 : 1 }
        for v in windows.subviews { v.layer.shadowOpacity = none ? 0 : v.layer.shadowOpacity }
        CATransaction.commit()
        if off.isEmpty { hub.entries.forEach { layout($0) } }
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

    private(set) var bars: [BureauTitleBar] = []
    private var hover = false

    func setHover(_ on: Bool) {
        hover = on
        bars.forEach { $0.setHover(on) }
    }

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

    private var shadows: [CALayer] = []

    /// A Mac's window shadow under each of the app's windows (their frames, title bars included), below its screen.
    func setShadows(_ frames: [CGRect], active: Bool, k: CGFloat) {
        while shadows.count < frames.count {
            let l = CALayer()
            l.shadowColor = UIColor.black.cgColor
            layer.insertSublayer(l, at: 0)
            shadows.append(l)
        }
        while shadows.count > frames.count { shadows.removeLast().removeFromSuperlayer() }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (l, f) in zip(shadows, frames) {
            l.frame = f
            l.shadowPath = UIBezierPath(roundedRect: CGRect(origin: .zero, size: f.size), cornerRadius: BureauHub.windowRadius * k).cgPath
            l.shadowOpacity = active ? 0.42 : 0.24
            l.shadowRadius = (active ? 34 : 14) * k
            l.shadowOffset = CGSize(width: 0, height: (active ? 16 : 6) * k)
        }
        CATransaction.commit()
    }

    /// A still of the app's windows where its live picture is, for a snapshot, which can't draw the live picture: above
    /// the windows' shadows, which would otherwise grey it.
    func still(_ image: UIImage) -> CALayer {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let l = CALayer()
        l.frame = bounds
        l.contents = image.cgImage
        l.contentsGravity = .resize
        layer.insertSublayer(l, below: box)
        CATransaction.commit()
        return l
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

/// The traffic lights: close, minimize, full screen, with their signs while the pointer is on them; grey in a window
/// that is not in front, as on a Mac.
@MainActor
enum BureauLights {
    /// As macOS 27 shows them, taken from a Finder window in front.
    static let on: [UIColor] = [UIColor(red: 0.925, green: 0.388, blue: 0.369, alpha: 1),
                                UIColor(red: 0.973, green: 0.753, blue: 0.145, alpha: 1),
                                UIColor(red: 0.349, green: 0.761, blue: 0.200, alpha: 1)]
    /// Measured on a Mac: #4C4C4C in a dark window.
    static var off: UIColor { DeskPalette.dark ? UIColor(white: 0.30, alpha: 1) : UIColor(red: 0.82, green: 0.82, blue: 0.83, alpha: 1) }

    static func make() -> [UIImageView] {
        (0..<3).map { _ in
            let v = UIImageView()
            v.contentMode = .center
            return v
        }
    }

    static func place(_ lights: [UIImageView], barHeight: CGFloat, k: CGFloat) {
        let d = BureauHub.lightSize * k
        for (i, l) in lights.enumerated() {
            l.frame = CGRect(x: (BureauHub.lightInset(barHeight / max(k, 0.01)) + CGFloat(i) * BureauHub.lightPitch) * k,
                             y: (barHeight - d) / 2, width: d, height: d)
            l.layer.cornerRadius = d / 2
        }
    }

    static func style(_ lights: [UIImageView], active: Bool, hover: Bool, k: CGFloat) {
        let signs = ["xmark", "minus", "arrow.up.left.and.arrow.down.right"]
        for (i, l) in lights.enumerated() {
            l.backgroundColor = active || hover ? on[i] : off
            l.layer.borderColor = (active || hover || !DeskPalette.dark ? UIColor(white: 0, alpha: 0.14) : UIColor(white: 1, alpha: 0.10)).cgColor
            l.layer.borderWidth = max(0.5, 0.5 * k)
            l.image = hover ? UIImage(systemName: signs[i], withConfiguration: UIImage.SymbolConfiguration(pointSize: (i == 2 ? 6.5 : 8) * k, weight: .black)) : nil
            l.tintColor = UIColor(white: 0, alpha: 0.55)
        }
    }
}

/// The title bar the desk draws over a Mac app's window: the traffic lights (sent to the app) and the app's name, in
/// a Mac's light window chrome.
final class BureauTitleBar: UIView {
    private let titleLabel = UILabel()
    private let lights = BureauLights.make()
    /// The pointer is on the traffic lights: they show their signs.
    var hover = false
    private let line = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        titleLabel.textAlignment = .center
        addSubview(titleLabel)
        addSubview(line)
        lights.forEach { addSubview($0) }
    }

    required init?(coder: NSCoder) { fatalError() }

    private var shown: (title: String, active: Bool, k: CGFloat)?

    func setHover(_ on: Bool) {
        guard hover != on else { return }
        hover = on
        if let s = shown { set(title: s.title, active: s.active, k: s.k) }
    }

    func set(title: String, active: Bool, k: CGFloat) {
        shown = (title, active, k)
        titleLabel.text = title
        backgroundColor = DeskPalette.titleBar
        line.backgroundColor = DeskPalette.titleLine
        titleLabel.textColor = DeskPalette.title(active: active)
        titleLabel.font = .systemFont(ofSize: 13 * k, weight: .semibold)
        let h = bounds.height
        layer.cornerRadius = BureauHub.windowRadius * k
        titleLabel.frame = CGRect(x: 80 * k, y: 0, width: max(bounds.width - 160 * k, 0), height: h)
        line.frame = CGRect(x: 0, y: h - max(1, 0.5 * k), width: bounds.width, height: max(1, 0.5 * k))
        BureauLights.place(lights, barHeight: h, k: k)
        BureauLights.style(lights, active: active, hover: hover, k: k)
    }
}

/// A window Henge X draws, in a Mac's light chrome with its shadow (deeper for the window in front): a title bar
/// (traffic lights, title) over its content, or, for Files (`unified`), the traffic lights over content that draws its
/// own toolbar, as the Finder's.
final class BureauWindowView: UIView {
    let content: UIView
    private let body = UIView()
    let bar = UIView()
    private let titleLabel = UILabel()
    private let lights = BureauLights.make()
    /// The pointer is on the traffic lights: they show their signs.
    var hover = false
    private let unified: Bool
    /// The traffic lights' bar when it isn't the usual one (a web app's title bar).
    var barHeight: CGFloat?
    private var k: CGFloat = 1
    private var full = false
    var title: String {
        get { titleLabel.text ?? "" }
        set { titleLabel.text = newValue }
    }
    var active = true {
        didSet {
            applyActive()
            if active != oldValue { content.setNeedsDisplay() } // its toolbar and its icons follow
        }
    }

    private func applyActive() {
        titleLabel.textColor = DeskPalette.title(active: active)
        body.backgroundColor = DeskPalette.window
        body.layer.borderColor = DeskPalette.border.cgColor
        bar.backgroundColor = unified ? .clear : DeskPalette.titleBar
        if unified, barHeight == nil { content.backgroundColor = DeskPalette.window } // a web app wears its page's colour
        BureauLights.style(lights, active: active, hover: hover, k: k)
        layer.shadowOpacity = full ? 0 : active ? 0.42 : 0.24
        layer.shadowRadius = (active ? 34 : 14) * k
        layer.shadowOffset = CGSize(width: 0, height: (active ? 16 : 6) * k)
    }

    init(title: String, content: UIView, unified: Bool = false) {
        self.content = content
        self.unified = unified
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        layer.shadowColor = UIColor.black.cgColor
        body.backgroundColor = .white
        body.clipsToBounds = true
        body.layer.borderColor = UIColor(white: 0, alpha: 0.22).cgColor
        addSubview(body)
        bar.backgroundColor = unified ? .clear : UIColor(red: 0.945, green: 0.949, blue: 0.961, alpha: 1)
        titleLabel.textAlignment = .center
        titleLabel.text = title
        titleLabel.isHidden = unified
        body.addSubview(content)
        body.addSubview(bar)
        bar.addSubview(titleLabel)
        lights.forEach { bar.addSubview($0) }
        content.clipsToBounds = true
        content.backgroundColor = unified ? .white : .black
        applyActive()
    }

    required init?(coder: NSCoder) { fatalError() }

    func setHover(_ on: Bool) {
        guard hover != on else { return }
        hover = on
        applyActive()
    }

    /// Full screen: the content fills the window, and the title bar shows over it only while `showBar`.
    func place(k: CGFloat, full: Bool = false, showBar: Bool = true) {
        applyActive() // the appearance may have changed
        self.k = k
        self.full = full
        let t = (barHeight ?? (unified ? BureauFiles.toolbarHeight : BureauHub.titleHeight)) * k
        let radius = full ? 0 : BureauHub.windowRadius * k
        body.frame = bounds
        body.layer.cornerRadius = radius
        body.layer.borderWidth = full ? 0 : max(0.5, 0.5 * k)
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: radius).cgPath
        bar.frame = CGRect(x: 0, y: 0, width: bounds.width, height: t)
        bar.isHidden = full && !showBar
        content.frame = full || unified ? bounds : CGRect(x: 0, y: t, width: bounds.width, height: bounds.height - t)
        BureauLights.place(lights, barHeight: t, k: k)
        titleLabel.font = .systemFont(ofSize: 13 * k, weight: .semibold)
        titleLabel.frame = CGRect(x: 100 * k, y: 0, width: bounds.width - 200 * k, height: t)
        applyActive()
        content.setNeedsDisplay()
    }
}

/// Files' window, drawn as the Finder's (2026-12-17): the sidebar the full height (its places, coloured icons), a
/// toolbar (back, the folder's name, the view switcher) the traffic lights sit in, the folder as icons or as a list,
/// a path bar at the bottom. Everything from BureauFiles, in the window's points (`k` desk points per point).
final class BureauFilesView: UIView {
    private var files: BureauFiles { BureauHub.shared.files }
    private let sizes = ByteCountFormatter()
    /// Dates in the desk's language, made again when it changes.
    private var datesLanguage = ""
    private var datesFormatter = DateFormatter()
    private var dates: DateFormatter {
        if datesLanguage != DeskText.language {
            datesLanguage = DeskText.language
            let f = DateFormatter()
            f.locale = DeskText.locale
            f.dateStyle = .medium
            f.timeStyle = .short
            datesFormatter = f
        }
        return datesFormatter
    }

    private static let blue = UIColor(red: 0.184, green: 0.486, blue: 0.965, alpha: 1)
    private static var ink: UIColor { DeskPalette.ink }
    private static var grey: UIColor { DeskPalette.grey }
    private static var hairline: UIColor { DeskPalette.hairline }
    private static var well: UIColor { DeskPalette.well }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        contentMode = .redraw
        isOpaque = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        let k = bounds.width / max(BureauHub.shared.entries.first { $0.kind == .files }?.frame.width ?? bounds.width, 1)
        let width = bounds.width / max(k, 0.01), front = BureauHub.shared.focused?.kind == .files
        DeskPalette.window.setFill()
        UIRectFill(bounds)
        let side = BureauFiles.sidebarWidth * k, top = BureauFiles.toolbarHeight * k, thin = max(0.5, 0.5 * k)
        func R(_ r: CGRect) -> CGRect { CGRect(x: r.minX * k, y: r.minY * k, width: r.width * k, height: r.height * k) }
        func font(_ size: CGFloat, _ weight: UIFont.Weight = .regular) -> UIFont { .systemFont(ofSize: size * k, weight: weight) }
        let ctx = UIGraphicsGetCurrentContext()
        ctx?.interpolationQuality = .high

        // The sidebar, the full height, under the traffic lights.
        DeskPalette.sidebar.setFill()
        UIRectFill(CGRect(x: 0, y: 0, width: side, height: bounds.height))
        (DeskText.t("Favorites") as NSString).draw(at: CGPoint(x: 16 * k, y: (BureauFiles.placesTop - 19) * k),
                                       withAttributes: [.font: font(11, .semibold), .foregroundColor: Self.grey])
        for (i, place) in files.places.enumerated() {
            let y = (BureauFiles.placesTop + CGFloat(i) * BureauFiles.placeHeight) * k
            let row = CGRect(x: 10 * k, y: y, width: side - 20 * k, height: BureauFiles.placeHeight * k)
            let here = place.url.standardizedFileURL == files.folder?.standardizedFileURL
            if here {
                DeskPalette.chosen.setFill()
                UIBezierPath(roundedRect: row, cornerRadius: 8 * k).fill()
            }
            symbol(place.symbol, color: here ? Self.ink : front ? DeskPalette.accent : Self.grey,
                   in: CGRect(x: 19 * k, y: row.midY - 9.5 * k, width: 19 * k, height: 19 * k))
            (DeskText.t(place.name) as NSString).draw(at: CGPoint(x: 46 * k, y: row.midY - font(13).lineHeight / 2),
                                          withAttributes: [.font: font(13, here ? .semibold : .regular), .foregroundColor: Self.ink])
        }

        // The toolbar: back and forward, the folder's name, the view switcher, the search field.
        DeskDraw.toolbar(CGRect(x: side, y: 0, width: bounds.width - side, height: top), front: front, scrolled: files.first > 0, k: k)
        // Opaque: UIRectFill copies, so a see-through colour would leave a black line.
        DeskPalette.sidebarEdge.setFill()
        UIRectFill(CGRect(x: side - thin, y: 0, width: thin, height: bounds.height))
        let back = R(BureauFiles.backButton), forward = R(BureauFiles.forwardButton), nav = back.union(forward)
        DeskDraw.capsule(nav, k: k)
        DeskDraw.navigation(back, forward, back: files.canGoBack, forward: files.canGoForward, k: k)
        let sw = R(BureauFiles.viewSwitch(width)), field = R(BureauFiles.searchField(width))
        let titleAttrs: [NSAttributedString.Key: Any] = [.font: font(15, .semibold), .foregroundColor: Self.ink]
        let titleSize = (files.title as NSString).size(withAttributes: titleAttrs)
        (files.title as NSString).draw(with: CGRect(x: nav.maxX + 12 * k, y: top / 2 - titleSize.height / 2, width: max(sw.minX - nav.maxX - 24 * k, 0), height: titleSize.height),
                                       options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: titleAttrs, context: nil)
        DeskDraw.capsule(sw, k: k)
        let half = sw.width / 2
        let on = CGRect(x: files.viewMode == .icons ? sw.minX + 3 * k : sw.midX, y: sw.minY + 4 * k, width: half - 3 * k, height: sw.height - 8 * k)
        DeskPalette.chosen.setFill()
        UIBezierPath(roundedRect: on, cornerRadius: on.height / 2).fill()
        for (n, name) in ["square.grid.2x2", "list.bullet"].enumerated() {
            symbol(name, color: Self.ink.withAlphaComponent(0.85), in: CGRect(x: sw.minX + half * (CGFloat(n) + 0.5) - 8.5 * k, y: sw.midY - 8.5 * k, width: 17 * k, height: 17 * k))
        }
        DeskDraw.search(field, text: files.query, editing: files.searching, k: k, toolbar: true)

        // The folder.
        let area = CGRect(x: side, y: top, width: bounds.width - side, height: bounds.height - top)
        ctx?.saveGState()
        UIRectClip(area)
        defer { ctx?.restoreGState() }
        if files.items.isEmpty {
            let empty = DeskText.t("This folder is empty")
            let attrs: [NSAttributedString.Key: Any] = [.font: font(13), .foregroundColor: Self.grey]
            let es = (empty as NSString).size(withAttributes: attrs)
            (empty as NSString).draw(at: CGPoint(x: area.midX - es.width / 2, y: area.midY - es.height / 2), withAttributes: attrs)
            return
        }
        switch files.viewMode {
        case .icons: drawIcons(in: area, k: k)
        case .list: drawList(in: area, k: k)
        }
    }

    private func drawIcons(in area: CGRect, k: CGFloat) {
        let cell = CGSize(width: BureauFiles.cell.width * k, height: BureauFiles.cell.height * k)
        let inset = CGPoint(x: BureauFiles.gridInset.x * k, y: BureauFiles.gridInset.y * k)
        let cols = max(1, Int((area.width - 2 * inset.x) / cell.width))
        files.columns = cols
        let rows = Int(area.height / cell.height) + 1
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byTruncatingMiddle
        for r in 0..<rows {
            for c in 0..<cols {
                let i = (files.first + r) * cols + c
                guard i < files.items.count else { return }
                let item = files.items[i]
                let x = area.minX + inset.x + CGFloat(c) * cell.width, y = area.minY + inset.y + CGFloat(r) * cell.height
                let iconBox = CGRect(x: x + (cell.width - 60 * k) / 2, y: y + 4 * k, width: 60 * k, height: 56 * k)
                let selected = i == files.selected
                if selected {
                    DeskPalette.chosen.setFill()
                    UIBezierPath(roundedRect: iconBox.insetBy(dx: -4 * k, dy: -3 * k), cornerRadius: 8 * k).fill()
                }
                if let mac = DeskIcons.item(item.url, folder: item.folder) {
                    mac.draw(in: CGRect(x: iconBox.midX - 32 * k, y: iconBox.minY - 4 * k, width: 64 * k, height: 64 * k))
                } else if item.folder {
                    drawFolder(in: iconBox)
                } else {
                    drawDocument(item.url, in: iconBox, k: k)
                }
                let label = CGRect(x: x + 4 * k, y: iconBox.maxY + 6 * k, width: cell.width - 8 * k, height: 32 * k)
                let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 12 * k),
                                                            .foregroundColor: selected ? UIColor.white : Self.ink,
                                                            .paragraphStyle: para]
                let text = item.name as NSString
                let fit = text.boundingRect(with: label.size, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                            attributes: attrs, context: nil)
                if selected {
                    let w = min(fit.width + 10 * k, label.width), h = min(fit.height + 3 * k, label.height)
                    Self.blue.setFill()
                    UIBezierPath(roundedRect: CGRect(x: label.midX - w / 2, y: label.minY - 1 * k, width: w, height: h),
                                 cornerRadius: 5 * k).fill()
                }
                text.draw(with: label, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs, context: nil)
            }
        }
    }

    private func drawList(in area: CGRect, k: CGFloat) {
        let small: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 11 * k, weight: .semibold),
                                                    .foregroundColor: Self.grey]
        let dateX = area.maxX - 190 * k, sizeX = dateX - 100 * k
        (DeskText.t("Name") as NSString).draw(at: CGPoint(x: area.minX + 16 * k, y: area.minY + 6 * k), withAttributes: small)
        (DeskText.t("Size") as NSString).draw(at: CGPoint(x: sizeX, y: area.minY + 6 * k), withAttributes: small)
        (DeskText.t("Date Modified") as NSString).draw(at: CGPoint(x: dateX, y: area.minY + 6 * k), withAttributes: small)
        Self.hairline.setFill()
        UIRectFill(CGRect(x: area.minX, y: area.minY + BureauFiles.headerHeight * k - 1, width: area.width, height: max(1, 0.5 * k)))
        let rows = Int((area.height / k - BureauFiles.headerHeight) / BureauFiles.rowHeight) + 1
        for n in 0..<rows {
            let i = files.first + n
            guard i < files.items.count else { break }
            let item = files.items[i]
            let y = area.minY + (BureauFiles.headerHeight + CGFloat(n) * BureauFiles.rowHeight) * k
            let row = CGRect(x: area.minX + 8 * k, y: y + 1 * k, width: area.width - 16 * k, height: (BureauFiles.rowHeight - 2) * k)
            let selected = i == files.selected
            if selected {
                Self.blue.setFill()
                UIBezierPath(roundedRect: row, cornerRadius: 6 * k).fill()
            } else if n % 2 == 1 {
                DeskPalette.stripe.setFill()
                UIBezierPath(roundedRect: row, cornerRadius: 6 * k).fill()
            }
            let text = selected ? UIColor.white : Self.ink, dim = selected ? UIColor(white: 1, alpha: 0.85) : Self.grey
            if let mac = DeskIcons.item(item.url, folder: item.folder) {
                mac.draw(in: CGRect(x: area.minX + 14 * k, y: row.midY - 10 * k, width: 20 * k, height: 20 * k))
            } else {
                symbol(item.folder ? "folder.fill" : Self.symbol(for: item.url),
                       color: selected ? .white : item.folder ? UIColor(red: 0.353, green: 0.663, blue: 0.965, alpha: 1) : Self.grey,
                       in: CGRect(x: area.minX + 16 * k, y: row.midY - 8 * k, width: 16 * k, height: 16 * k))
            }
            let body: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 13 * k), .foregroundColor: text]
            let meta: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 12 * k), .foregroundColor: dim]
            (item.name as NSString).draw(with: CGRect(x: area.minX + 42 * k, y: row.midY - 8.5 * k, width: sizeX - area.minX - 60 * k, height: 18 * k),
                                         options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: body, context: nil)
            if !item.folder { (sizes.string(fromByteCount: item.size) as NSString).draw(at: CGPoint(x: sizeX, y: row.midY - 8 * k), withAttributes: meta) }
            if let d = item.date { (dates.string(from: d) as NSString).draw(at: CGPoint(x: dateX, y: row.midY - 8 * k), withAttributes: meta) }
        }
    }

    /// A folder, as the Finder's: a blue folder with its tab, the front lighter.
    private func drawFolder(in box: CGRect) {
        let u = box.width / 72, x = box.minX, y = box.minY + (box.height - 58 * u) / 2
        // The back, its tab standing up at the left.
        let back = UIBezierPath(roundedRect: CGRect(x: x + 4 * u, y: y + 9 * u, width: 64 * u, height: 46 * u), cornerRadius: 5 * u)
        back.append(UIBezierPath(roundedRect: CGRect(x: x + 4 * u, y: y + 3 * u, width: 26 * u, height: 14 * u), cornerRadius: 4 * u))
        UIColor(red: 0.353, green: 0.663, blue: 0.965, alpha: 1).setFill()
        back.fill()
        UIColor(red: 0.525, green: 0.765, blue: 1, alpha: 1).setFill()
        UIBezierPath(roundedRect: CGRect(x: x + 4 * u, y: y + 17 * u, width: 64 * u, height: 38 * u), cornerRadius: 5 * u).fill()
        // A light edge along the front's top (a path, not UIRectFill, which would copy the see-through white as grey).
        UIColor(white: 1, alpha: 0.45).setFill()
        UIBezierPath(rect: CGRect(x: x + 7 * u, y: y + 17 * u, width: 58 * u, height: 1.5 * u)).fill()
    }

    /// A document: a white page with its corner turned, and a coloured badge of its kind.
    private func drawDocument(_ url: URL, in box: CGRect, k: CGFloat) {
        let h = box.height, w = h * 0.8, x = box.midX - w / 2, y = box.minY, fold = w * 0.3
        let page = UIBezierPath()
        page.move(to: CGPoint(x: x, y: y + 3 * k))
        page.addLine(to: CGPoint(x: x + w - fold, y: y))
        page.addLine(to: CGPoint(x: x + w, y: y + fold))
        page.addLine(to: CGPoint(x: x + w, y: y + h))
        page.addLine(to: CGPoint(x: x, y: y + h))
        page.close()
        let ctx = UIGraphicsGetCurrentContext()
        ctx?.saveGState()
        ctx?.setShadow(offset: CGSize(width: 0, height: 1 * k), blur: 2 * k, color: UIColor(white: 0, alpha: 0.15).cgColor)
        UIColor.white.setFill()
        page.fill()
        ctx?.restoreGState()
        UIColor(white: 0.84, alpha: 1).setStroke()
        page.lineWidth = max(0.5, 0.6 * k)
        page.stroke()
        let ext = url.pathExtension.uppercased()
        guard !ext.isEmpty else { return }
        let tint: UIColor
        switch ext {
        case "PDF": tint = UIColor(red: 0.898, green: 0.282, blue: 0.247, alpha: 1)
        case "PNG", "JPG", "JPEG", "HEIC", "GIF", "WEBP": tint = UIColor(red: 0.184, green: 0.620, blue: 0.416, alpha: 1)
        case "MP4", "MOV", "M4V", "MP3", "M4A", "WAV": tint = UIColor(red: 0.553, green: 0.341, blue: 0.890, alpha: 1)
        default: tint = UIColor(white: 0.45, alpha: 1)
        }
        let badge = CGRect(x: x + w * 0.12, y: y + h * 0.66, width: w * 0.76, height: h * 0.2)
        tint.setFill()
        UIBezierPath(roundedRect: badge, cornerRadius: badge.height * 0.25).fill()
        let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: badge.height * 0.62, weight: .bold),
                                                    .foregroundColor: UIColor.white]
        let label = String(ext.prefix(4)) as NSString
        let s = label.size(withAttributes: attrs)
        label.draw(at: CGPoint(x: badge.midX - s.width / 2, y: badge.midY - s.height / 2), withAttributes: attrs)
    }

    private func symbol(_ name: String, color: UIColor, in r: CGRect) {
        let config = UIImage.SymbolConfiguration(pointSize: r.height * 0.85, weight: .medium)
        guard let s = UIImage(systemName: name, withConfiguration: config)?.withTintColor(color, renderingMode: .alwaysOriginal) else { return }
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

/// A photo, a video or a file chosen on the iPhone for a page, copied where the page can read it.
private struct BureauAttachment: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .item) { received in
            guard let url = copy(received.file) else { throw CocoaError(.fileReadUnknown) }
            return BureauAttachment(url: url)
        }
    }

    static func copy(_ url: URL) -> URL? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("attachments/" + UUID().uuidString, isDirectory: true)
        let to = folder.appendingPathComponent(url.lastPathComponent)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: to)
            return to
        } catch {
            BureauHub.log("a file for a page couldn't be copied: \(error.localizedDescription)")
            return nil
        }
    }
}

/// iOS's share sheet, for Settings › Log on the desk.
private struct BureauShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ c: UIActivityViewController, context: Context) {}
}

/// The phone while the desk is up: with an external display, the desk's trackpad and keyboard; without one, the desk
/// itself, with the trackpad and keyboard over it.
struct BureauScreen: View {
    @State private var desk: CGSize?
    /// No external display: the desk is drawn here.
    @State private var onPhone = false
    @State private var trackpad = UserDefaults.standard.object(forKey: MacScreenUIView.trackpadKey) as? Bool ?? false
    /// What the desk's Settings asked of the iPhone: a photo for the wallpaper, a Mac app to add, sharing the log.
    @State private var pickingPhoto = false
    @State private var photo: PhotosPickerItem?
    @State private var pickingApp = false
    /// What the file picker is for: a Mac app to add, or the Store's folder (in iCloud Drive or another place of the
    /// Files app). One picker for both: a second presentation modifier on the screen is one more thing in the way.
    @State private var pickingStoreFolder = false
    @State private var sharingLog = false
    /// Settings › Apps asked to take World of Warcraft off this iPhone: the iPhone asks first.
    @State private var deletingGame = false
    /// A page the browser's share button gives to iOS's share sheet.
    @State private var sharingURL: URL?
    /// What became of an export from Passwords.
    @State private var passwordsNote: String?
    @ObservedObject private var jit = JITCoordinator.shared
    /// A photo or a file for a page on the display (BureauHub.attach), chosen here.
    @State private var attaching = false
    /// Bumped when a display comes or goes: the desk starts again where it now belongs.
    @State private var generation = 0

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if onPhone { BureauDisplayView(external: false).ignoresSafeArea() }
            if let desk {
                MacScreenView(screen: desk).ignoresSafeArea()
                DeskControlOverlay().ignoresSafeArea()
            }
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .modifier(BureauExternalModifier())
        .photosPicker(isPresented: $pickingPhoto, selection: $photo, matching: attaching ? PHPickerFilter.any(of: [.images, .videos]) : PHPickerFilter.images,
                      preferredItemEncoding: .compatible)
        .onChange(of: pickingPhoto) { up in if !up { attachmentClosed() } }
        .onChange(of: pickingApp) { up in if !up { attachmentClosed() } }
        .fileImporter(isPresented: $pickingApp,
                      allowedContentTypes: attaching ? [.item] : pickingStoreFolder ? [.folder] : [.diskImage, .applicationBundle, .folder]) { result in
            if attaching {
                attaching = false
                guard case .success(let url) = result else { BureauHub.shared.finishAttachment(nil); return }
                BureauHub.shared.finishAttachment(BureauAttachment.copy(url).map { [$0] })
                return
            }
            let forStore = pickingStoreFolder
            pickingStoreFolder = false
            switch result {
            case .success(let url):
                if forStore { StoreClient.shared.use(folder: url) } else { MacAppsStore.shared.bring(in: url) }
            case .failure(let error):
                BureauHub.log("\(forStore ? "Store" : "Mac Apps"): nothing chosen (\(error.localizedDescription))")
            }
        }
        .sheet(isPresented: $jit.showSetup) { JITSetupFlow() }
        .alert(DeskText.t("game.delete.title"), isPresented: $deletingGame) {
            Button(DeskText.t("Delete"), role: .destructive) { deleteGame() }
            Button(DeskText.t("Cancel"), role: .cancel) { BureauHub.log("World of Warcraft kept") }
        } message: {
            Text(DeskText.t("game.delete.message"))
        }
        .alert(DeskText.t("Passwords"), isPresented: Binding(get: { passwordsNote != nil }, set: { if !$0 { passwordsNote = nil } })) {
            Button(DeskText.t("OK")) {}
        } message: {
            Text(passwordsNote ?? "")
        }
        .sheet(isPresented: $sharingLog) { BureauShareSheet(items: [HengeLog.logFileURL]) }
        .sheet(isPresented: Binding(get: { sharingURL != nil }, set: { if !$0 { sharingURL = nil } })) {
            BureauShareSheet(items: [sharingURL as Any])
        }
        .onChange(of: photo) { item in
            guard let item else { return }
            if attaching {
                attaching = false
                photo = nil
                Task {
                    let file = try? await item.loadTransferable(type: BureauAttachment.self)
                    BureauHub.shared.finishAttachment(file.map { [$0.url] })
                }
                return
            }
            Task {
                let data = try? await item.loadTransferable(type: Data.self)
                await MainActor.run {
                    if let data, DeskTheme.setPhoto(data) { BureauHub.log("wallpaper: a photo") } else { BureauHub.log("wallpaper: the photo couldn't be used") }
                    photo = nil
                }
            }
        }
        .task(id: generation) { await start() }
        .onReceive(NotificationCenter.default.publisher(for: BureauHub.phoneAction)) { note in
            switch note.object as? String {
            case "attachPhoto":
                attaching = true
                pickingPhoto = true
            case "attachFile":
                attaching = true
                pickingStoreFolder = false
                pickingApp = true
            case "attachCancel":
                attaching = false
                pickingPhoto = false
                pickingApp = false
            case "photo":
                attaching = false
                pickingPhoto = true
            case "app":
                attaching = false
                pickingApp = true
            case "storeFolder":
                attaching = false
                pickingStoreFolder = true
                pickingApp = true
            case "jit": jit.showSetup = true
            case "log": sharingLog = true
            case "passwords": passwordsNote = note.userInfo?["text"] as? String
            case "deleteGame": deletingGame = true
            case "share": sharingURL = note.userInfo?["url"] as? URL
            default: break
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: BureauHub.displayChanged)) { _ in
            stop(keeping: true)
            desk = nil
            onPhone = false
            generation += 1
        }
        .onDisappear { stop() }
    }

    /// World of Warcraft taken off this iPhone, as an app deleted: closed first, then its files, then the Dock and
    /// Settings › Apps without it.
    private func deleteGame() {
        BureauHub.shared.quitGame()
        Task {
            try? await Task.sleep(nanoseconds: 500_000_000) // its process lets go of its files
            let freed = await Task.detached(priority: .userInitiated) { WoWFiles.delete() }.value
            BureauHub.log("World of Warcraft deleted from Settings › Apps: \(ByteText.string(freed)) freed")
            BureauHub.shared.tick()
            MacAppsStore.shared.reload(measuring: true)
        }
    }

    /// Touch or the pointer for the phone's fingers, from the button's menu (the phone's or the desk's).
    static func setPointer(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: MacScreenUIView.trackpadKey)
        MacScreenHub.shared.view?.trackpad = on
        BureauHub.shared.view?.placeCursor()
        BureauHub.log("input: \(on ? "pointer" : "touch"), from the button's menu")
        NotificationCenter.default.post(name: BureauHub.stateChanged, object: nil)
    }

    private func start() async {
        let hub = BureauHub.shared
        // Again after a display came or went: the phone's desk leaves first (SwiftUI removes it on its next pass).
        if generation > 0 { try? await Task.sleep(nanoseconds: 400_000_000) }
        // An external display's accessory comes a moment after this screen; without one, the desk goes on the phone.
        for _ in 0..<15 where hub.display == nil && !hub.displayLeft { try? await Task.sleep(nanoseconds: 100_000_000) }
        if hub.display == nil {
            onPhone = true
            for _ in 0..<20 where hub.display == nil { try? await Task.sleep(nanoseconds: 50_000_000) }
        }
        guard hub.display != nil else {
            BureauHub.log("the desk found no place to show")
            return
        }
        // Touch on the phone's own screen, the pointer (the phone as a trackpad) on a display: chosen at every start,
        // so again whenever a display comes or goes. The button switches it until the next.
        let pointer = !onPhone
        UserDefaults.standard.set(pointer, forKey: MacScreenUIView.trackpadKey)
        trackpad = pointer
        MacScreenHub.shared.view?.trackpad = pointer
        BureauHub.log("input: \(pointer ? "pointer, on the display" : "touch, on the phone")")
        hub.begin()
        MacScreenHub.shared.bureau = hub
        hub.view?.placeCursor()
        desk = hub.size
    }

    private func stop(keeping: Bool = false) {
        MacScreenHub.shared.bureau = nil
        BureauHub.shared.end(keeping: keeping)
    }

    /// The picker went down: without a choice a moment later, the page is told so.
    private func attachmentClosed() {
        guard attaching else { return }
        Task {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard attaching, !pickingPhoto, !pickingApp else { return }
            attaching = false
            BureauHub.shared.finishAttachment(nil)
        }
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { i >= 0 && i < count ? self[i] : nil }
}
