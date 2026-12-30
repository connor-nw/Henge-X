import GameController
import SwiftUI
import UIKit

/// A Mac app's screen (Mac apps with windows, experimental): the windows Henge's AppKit hands over, scaled to fit,
/// with the Mac's pointer drawn over them, fingers as a trackpad (or, in touch mode, as a mouse where they land), and
/// the iOS keyboard as a Mac keyboard.
final class MacScreenUIView: UIView, UIKeyInput, UIGestureRecognizerDelegate {
    private let stage = CALayer()
    private var holders: [CALayer] = []
    var screen = CGSize(width: 1180, height: 680) {
        didSet { setNeedsLayout() }
    }

    /// The Mac's pointer, drawn over the screen (fingers have none): in the Mac's points, origin bottom left.
    private var cursor = CGPoint(x: 590, y: 340)
    private let arrow = CAShapeLayer()
    private var touchGestures: [UIGestureRecognizer] = []
    private var padGestures: [UIGestureRecognizer] = []

    /// Trackpad mode: fingers work the pointer as on a Mac's trackpad. Off (the default): touch where to click. The desk
    /// sets it as it starts: touch on the phone, the trackpad with a display.
    static let trackpadKey = "henge.macapps.trackpad"
    var trackpad = UserDefaults.standard.object(forKey: MacScreenUIView.trackpadKey) as? Bool ?? false {
        didSet {
            UserDefaults.standard.set(trackpad, forKey: Self.trackpadKey)
            applyMode()
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(white: 0.08, alpha: 1)
        isMultipleTouchEnabled = true // two-finger taps and slides (a view gets one touch otherwise)
        stage.anchorPoint = .zero
        stage.isGeometryFlipped = true // the Mac's way up: origin at the bottom left
        stage.masksToBounds = true
        stage.backgroundColor = UIColor(white: 0.16, alpha: 1).cgColor
        layer.addSublayer(stage)
        // Touch mode: a tap clicks where it lands; one finger scrolls, as everywhere on iOS; two drag with the mouse
        // button down (select, move); a long press right-clicks.
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        tap.require(toFail: doubleTap)
        let scroll = UIPanGestureRecognizer(target: self, action: #selector(scrolled(_:)))
        scroll.maximumNumberOfTouches = 1
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.minimumNumberOfTouches = 2
        let press = UILongPressGestureRecognizer(target: self, action: #selector(pressed(_:)))
        touchGestures = [tap, doubleTap, pan, scroll, press]
        // Trackpad mode: one finger moves the pointer, a tap clicks at it (two quick taps double-click), two fingers
        // tap to right-click and slide to scroll, and a press held a moment then moved drags.
        let padMove = UIPanGestureRecognizer(target: self, action: #selector(padMoved(_:)))
        padMove.maximumNumberOfTouches = 1
        let padTap = UITapGestureRecognizer(target: self, action: #selector(padTapped(_:)))
        let padRight = UITapGestureRecognizer(target: self, action: #selector(padRightTapped(_:)))
        padRight.numberOfTouchesRequired = 2
        let padScroll = UIPanGestureRecognizer(target: self, action: #selector(padScrolled(_:)))
        padScroll.minimumNumberOfTouches = 2
        padScroll.maximumNumberOfTouches = 2
        let padHold = UILongPressGestureRecognizer(target: self, action: #selector(padHeld(_:)))
        padHold.minimumPressDuration = 0.2
        padHold.allowableMovement = 16
        padMove.delegate = self
        padHold.delegate = self
        padGestures = [padMove, padTap, padRight, padScroll, padHold]
        for g in touchGestures + padGestures {
            g.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            addGestureRecognizer(g)
        }
        // A mouse or trackpad attached to the device: its pointer is the Mac's pointer, its button held down drags,
        // its other button right-clicks, its scrolling scrolls.
        let wheel = UIPanGestureRecognizer(target: self, action: #selector(scrolled(_:)))
        wheel.allowedScrollTypesMask = .all
        wheel.allowedTouchTypes = []
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:)))
        let drag = UIPanGestureRecognizer(target: self, action: #selector(dragged(_:)))
        drag.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        drag.maximumNumberOfTouches = 1
        let click = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        click.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        // Only a mouse's or trackpad's: a finger's tap has no buttons, and this took it as a right click where the
        // finger was (the pointer jumped there and nothing was clicked).
        let rightClick = UITapGestureRecognizer(target: self, action: #selector(rightClicked(_:)))
        rightClick.buttonMaskRequired = .secondary
        rightClick.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        for g in [wheel, hover, drag, click, rightClick] as [UIGestureRecognizer] { addGestureRecognizer(g) }
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
        pinch.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        addGestureRecognizer(pinch)
        // The pointer: the Mac's arrow, white with a dark edge, its tip at the point.
        let path = UIBezierPath()
        path.move(to: .zero)
        for p in [CGPoint(x: 0, y: 17), CGPoint(x: 4.2, y: 12.8), CGPoint(x: 7.2, y: 19.4), CGPoint(x: 10, y: 18.2),
                  CGPoint(x: 7.1, y: 11.8), CGPoint(x: 12.6, y: 11.8)] { path.addLine(to: p) }
        path.close()
        arrow.path = path.cgPath
        arrow.fillColor = UIColor.white.cgColor
        arrow.strokeColor = UIColor.black.cgColor
        arrow.lineWidth = 1.1
        arrow.lineJoin = .round
        arrow.anchorPoint = .zero
        arrow.bounds = CGRect(x: 0, y: 0, width: 13, height: 20)
        arrow.zPosition = 10
        arrow.shadowOpacity = 0.35
        arrow.shadowRadius = 1.5
        arrow.shadowOffset = CGSize(width: 0, height: 1)
        layer.addSublayer(arrow)
        applyMode()
        inputAssistantItem.leadingBarButtonGroups = [] // no shortcut bar over the Mac's screen
        inputAssistantItem.trailingBarButtonGroups = []
    }

    private func applyMode() {
        touchGestures.forEach { $0.isEnabled = !trackpad }
        padGestures.forEach { $0.isEnabled = trackpad }
        placeArrow()
    }

    /// An iPhone's mouse goes through AssistiveTouch, whose click is a touch of a finger's type: only its size, which has
    /// no tolerance, tells it from a finger (as Slashplayed's sp_finger).
    private var padByAssistive = false
    private var fingerMoves = 0, assistiveMoves = 0, hoverMoves = 0
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if g === padGestures.first { padByAssistive = touch.majorRadiusTolerance == 0 }
        return true
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        padGestures.contains(g) && padGestures.contains(other)
    }

    /// The arrow at the pointer (the stage is flipped: Core Animation converts); on the external display instead,
    /// when the app's windows are there.
    private func placeArrow() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        arrow.position = layer.convert(cursor, from: stage)
        if let desk = MacScreenHub.shared.bureau {
            arrow.isHidden = true  // the desktop on the external display draws the pointer (Bureau.swift)
            desk.pointer(at: cursor)
        } else if let external = MacScreenHub.shared.external {
            arrow.isHidden = true
            if MacScreenHub.shared.processDrawsCursor { external.hideCursor() } else { external.showCursor(cursor) }
        } else if MacScreenHub.shared.processDrawsCursor {
            arrow.isHidden = true  // the app draws it where its window is (World of Warcraft on an external display)
        }
        CATransaction.commit()
    }

    /// An external display came or went: the windows go to it, or come back here.
    func externalChanged() {
        refresh()
        placeArrow()
    }

    private func moveCursor(to p: CGPoint) {
        cursor = CGPoint(x: min(max(p.x, 0), screen.width - 1), y: min(max(p.y, 0), screen.height - 1))
        arrow.isHidden = false
        placeArrow()
        if trackpad { followPointer() }
    }

    private func pointerEvent(_ type: Int32, clicks: Int32 = 1, flags: UInt = 0) {
        MacAppInput.mouse(type, cursor.x, cursor.y, clicks, flags)
    }

    // MARK: trackpad mode

    private var dragging = false
    private var lastHold = CGPoint.zero
    private var lastTap = Date.distantPast
    private var lastTapAt = CGPoint.zero

    /// Finger movement in this view to the pointer's: as far on the screen as the finger went, a little more.
    private func pointerDelta(_ d: CGPoint) -> CGPoint {
        let s = 1.6 / max(shown, 0.01)
        return CGPoint(x: d.x * s, y: -d.y * s) // the Mac's y runs up
    }

    /// A finger put down again just after a tap and moved drags (the button held), as tap-and-drag on a Mac's
    /// trackpad: holding still first (padHeld) was hard to get right (2026-12-15, a window by its title bar).
    private var tapDrag = false
    @objc private func padMoved(_ g: UIPanGestureRecognizer) {
        if g.state == .began, !dragging, Date().timeIntervalSince(lastTap) < 0.45 {
            tapDrag = true
            lastTap = .distantPast
            pointerEvent(1)
        }
        if g.state == .ended || g.state == .cancelled || g.state == .failed {
            if tapDrag { pointerEvent(2) }
            tapDrag = false
            return
        }
        guard !dragging, g.state == .changed || g.state == .began else { return }
        let t = g.translation(in: self)
        g.setTranslation(.zero, in: self)
        if padByAssistive { assistiveMoves += 1 } else { fingerMoves += 1 }
        let d = pointerDelta(t)
        moveCursor(to: CGPoint(x: cursor.x + d.x, y: cursor.y + d.y))
        pointerEvent(tapDrag ? 6 : 5, clicks: 0)
    }

    @objc private func padTapped(_ g: UITapGestureRecognizer) {
        let quick = Date().timeIntervalSince(lastTap) < 0.4 && hypot(cursor.x - lastTapAt.x, cursor.y - lastTapAt.y) < 6
        let clicks: Int32 = quick ? 2 : 1
        lastTap = Date()
        lastTapAt = cursor
        pointerEvent(1, clicks: clicks)
        pointerEvent(2, clicks: clicks)
    }

    @objc private func padRightTapped(_ g: UITapGestureRecognizer) {
        pointerEvent(3)
        pointerEvent(4)
    }

    private var lastPadScroll = CGPoint.zero
    @objc private func padScrolled(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: self)
        let phase: Int32 = g.state == .began ? 1 : (g.state == .ended || g.state == .cancelled) ? 8 : 4
        if g.state == .began { lastPadScroll = .zero }
        let s = max(shown, 0.01)
        MacAppInput.scroll(cursor.x, cursor.y, (t.x - lastPadScroll.x) / s, (t.y - lastPadScroll.y) / s, phase)
        lastPadScroll = t
    }

    @objc private func padHeld(_ g: UILongPressGestureRecognizer) {
        let p = g.location(in: self)
        switch g.state {
        case .began:
            dragging = true
            lastHold = p
            pointerEvent(1)
        case .changed:
            let d = pointerDelta(CGPoint(x: p.x - lastHold.x, y: p.y - lastHold.y))
            lastHold = p
            moveCursor(to: CGPoint(x: cursor.x + d.x, y: cursor.y + d.y))
            pointerEvent(6)
        case .ended, .cancelled, .failed:
            if dragging { pointerEvent(2) }
            dragging = false
        default: break
        }
    }

    /// Every 5 s while there was input: what went to the app, in which mode, and where the pointer is. A pointer that
    /// stops while scrolling and typing still work shows here as moves at 0 (and says whether a drag was left held).
    private var inputReport: Timer?
    private func reportInput() {
        let m = MacAppInput.self
        if !mice.isEmpty, mouseEvents == 0, !mouseSilenceLogged {
            mouseSilenceLogged = true
            HengeLog.log("macapps", "mouse: there, but no movement from it in 5 s (still, or its movement does not arrive)")
        }
        let fromMouse = mouseEvents
        if mouseGaps.count > 60 {
            let g = mouseGaps.sorted()
            func at(_ q: Double) -> String { String(format: "%.1f", g[min(Int(Double(g.count) * q), g.count - 1)]) }
            HengeLog.log("macapps", "mouse rhythm: \(g.count) packets of \(fromMouse) movements; gaps \(at(0.5)) ms median, \(at(0.9)) ms at 90%, \(at(0.98)) ms at 98%")
        }
        mouseGaps = []
        mouseEvents = 0
        if fromMouse > 0 { mouseSilenceLogged = true } // it works: only a mouse silent from the start is logged
        let ways = "\(fromMouse) from the mouse, \(fingerMoves) by a finger, \(assistiveMoves) by AssistiveTouch's touch; its pointer hovered \(hoverMoves)"
        fingerMoves = 0; assistiveMoves = 0; hoverMoves = 0
        guard m.moves + m.presses + m.scrolls + m.keys > 0 else { return }
        HengeLog.log("macapps", "input (\(trackpad ? "trackpad" : "touch") mode\(MacScreenHub.shared.process != nil ? ", own process" : "")): "
                     + "\(m.moves) pointer moves (\(ways)), \(m.presses) presses, \(m.scrolls) scroll steps, \(m.keys) keys; "
                     + "pointer at \(Int(cursor.x)),\(Int(cursor.y))\(dragging ? ", a drag held" : "")")
        m.moves = 0; m.presses = 0; m.scrolls = 0; m.keys = 0
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        inputReport?.invalidate()
        inputReport = nil
        if window != nil {
            inputReport = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.reportInput() }
            }
        }
        watchMice(window != nil)
        // The screen takes the keyboard from the start (a hardware keyboard types into the app at once); the on-screen
        // one comes only with the keyboard button.
        if window != nil { DispatchQueue.main.async { _ = self.becomeFirstResponder() } }
    }

    required init?(coder: NSCoder) { fatalError() }

    private var fit: CGFloat { min(bounds.width / max(screen.width, 1), bounds.height / max(screen.height, 1)) }

    /// Pinch zoom (1x: the whole screen fits) and where the zoomed screen is moved to (from centred, view points).
    private var zoom: CGFloat = 1
    private var offset = CGPoint.zero
    private var shown: CGFloat { fit * zoom }

    override func layoutSubviews() {
        super.layoutSubviews()
        placeStage()
    }

    /// The screen at the zoom, centred where it is smaller than the view, else moved by the offset but always
    /// covering the view.
    private func placeStage() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let s = shown, w = screen.width * s, h = screen.height * s
        var x = (bounds.width - w) / 2 + offset.x, y = (bounds.height - h) / 2 + offset.y
        x = w > bounds.width ? min(0, max(bounds.width - w, x)) : (bounds.width - w) / 2
        y = h > bounds.height ? min(0, max(bounds.height - h, y)) : (bounds.height - h) / 2
        offset = CGPoint(x: x - (bounds.width - w) / 2, y: y - (bounds.height - h) / 2)
        stage.bounds = CGRect(origin: .zero, size: screen)
        stage.transform = CATransform3DMakeScale(s, s, 1)
        stage.position = CGPoint(x: x, y: y)
        CATransaction.commit()
        placeArrow()
    }

    /// Two fingers pinching zoom in and out about the point between them, which stays under them (moving them
    /// moves the zoomed screen).
    private var pinchAnchor = CGPoint.zero
    @objc private func pinched(_ g: UIPinchGestureRecognizer) {
        guard MacScreenHub.shared.bureau == nil else { return } // the desk under this view does not zoom
        let c = g.location(in: self)
        switch g.state {
        case .began:
            pinchAnchor = mac(c)
        case .changed:
            zoom = min(max(zoom * g.scale, 1), 4)
            g.scale = 1
            placeStage()
            let now = layer.convert(pinchAnchor, from: stage)
            offset.x += c.x - now.x
            offset.y += c.y - now.y
            placeStage()
        case .ended, .cancelled:
            if zoom < 1.05 {
                zoom = 1
                offset = .zero
                placeStage()
            }
        default: break
        }
    }

    /// Zoomed in, the screen moves to keep the pointer in view.
    private func followPointer() {
        guard zoom > 1 else { return }
        let v = layer.convert(cursor, from: stage), m: CGFloat = 36
        var d = CGPoint.zero
        if v.x < m { d.x = m - v.x } else if v.x > bounds.width - m { d.x = bounds.width - m - v.x }
        if v.y < m { d.y = m - v.y } else if v.y > bounds.height - m { d.y = bounds.height - m - v.y }
        guard d != .zero else { return }
        offset.x += d.x
        offset.y += d.y
        placeStage()
    }

    /// Puts every window the app shows at its place, back to front.
    func refresh() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        holders.forEach { $0.removeFromSuperlayer() }
        holders.removeAll()
        // The desktop (Bureau.swift) shows the apps itself: this view is only its trackpad and keyboard, clear (on the
        // phone, the desk is drawn under it, at the same place).
        if MacScreenHub.shared.bureau != nil {
            backgroundColor = .clear
            stage.isHidden = true
            CATransaction.commit()
            return
        }
        // The windows go on the external display while there is one (the phone is then the trackpad).
        let external = MacScreenHub.shared.external
        external?.screen = screen
        let target = external?.stage ?? stage
        // An app in a process of its own places its windows there, on a screen of its own (flipped as this stage is):
        // shown whole here, in a layer that undoes the stage's flip so that the process's screen turns it as here.
        if let process = MacScreenHub.shared.process {
            if process.contextID != 0, let host = MacProcessDisplay.host(process.contextID) {
                let box = CALayer()
                box.anchorPoint = .zero
                box.frame = CGRect(origin: .zero, size: screen)
                box.isGeometryFlipped = true
                host.frame = box.bounds
                box.addSublayer(host)
                target.addSublayer(box)
                holders.append(box)
            }
            CATransaction.commit()
            return
        }
        let count = Int(henge_tl_app_window_count())
        for i in 0..<count {
            guard let raw = henge_tl_app_window_layer(Int32(i)) else { continue }
            let root = Unmanaged<CALayer>.fromOpaque(raw).takeUnretainedValue()
            var x = 0.0, y = 0.0, w = 0.0, h = 0.0
            guard henge_tl_app_window_frame(Int32(i), &x, &y, &w, &h) == 0 else { continue }
            let holder = CALayer()
            holder.anchorPoint = .zero
            let origin = external?.snapped(CGPoint(x: x, y: y)) ?? CGPoint(x: x, y: y)
            holder.frame = CGRect(origin: origin, size: CGSize(width: w, height: h))
            root.removeFromSuperlayer()
            holder.addSublayer(root)
            target.addSublayer(holder)
            holders.append(holder)
        }
        CATransaction.commit()
    }

    /// A point in this view to the Mac's screen (points, origin at the bottom left).
    private func mac(_ p: CGPoint) -> CGPoint { stage.convert(p, from: layer) }

    private func mouse(_ type: Int32, _ p: CGPoint, clicks: Int32 = 1, flags: UInt = 0) {
        moveCursor(to: mac(p))
        MacAppInput.mouse(type, cursor.x, cursor.y, clicks, flags)
    }

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        let p = g.location(in: self)
        mouse(5, p, clicks: 0)
        mouse(1, p)
        mouse(2, p)
    }

    /// The keyboard button: the iOS keyboard comes up as the Mac's keyboard, or goes (the screen keeps the hardware
    /// keyboard either way).
    private var softKeyboard = false {
        didSet {
            if softKeyboard != oldValue { NotificationCenter.default.post(name: Self.softKeyboardChanged, object: self) }
        }
    }
    /// The iOS keyboard is asked for (or put away): the desk's button follows it (DeskControl.swift).
    static let softKeyboardChanged = Notification.Name("HengeSoftKeyboardChanged")
    /// This view holds the keys with no keyboard drawn (its empty input view): whatever iOS says of a keyboard
    /// frame, none covers the screen.
    var keyboardHidden: Bool { isFirstResponder && !softKeyboard }
    private let noKeyboard = UIView(frame: .zero)
    override var inputView: UIView? { softKeyboard ? nil : noKeyboard }

    /// The keys back to the desk (the browser's address field), with the iOS keyboard up or not.
    func takeKeyboard(soft: Bool) {
        if softKeyboard != soft {
            softKeyboard = soft
            reloadInputViews()
        }
        if !isFirstResponder { _ = becomeFirstResponder() }
    }

    /// In touch mode on the desk, a finger on a browser's page goes to the page itself (WebKit's own touches: links,
    /// scrolling, pinching, its fields and the keyboard), not to this view.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if !trackpad, event?.type == .touches, let w = window,
           let target = MacScreenHub.shared.bureau?.view?.touchTarget(at: convert(point, to: w)) {
            return target
        }
        return super.hitTest(point, with: event)
    }
    func toggleKeyboard() {
        softKeyboard.toggle()
        if !isFirstResponder { _ = becomeFirstResponder() }
        reloadInputViews()
    }

    /// Above the iOS keyboard, the Mac's keys it lacks: esc, tab, the modifiers (held for the next key) and arrows.
    let sticky = MacStickyKeys()
    private lazy var keyRow: UIHostingController<MacKeyRow> = {
        let host = UIHostingController(rootView: MacKeyRow(sticky: sticky, press: { [weak self] code, chars in
            self?.typeSpecial(code, chars)
        }))
        host.sizingOptions = []
        host.view.backgroundColor = .clear
        host.view.frame = CGRect(x: 0, y: 0, width: UIScreen.main.bounds.width, height: 50)
        host.view.autoresizingMask = .flexibleWidth
        return host
    }()
    override var inputAccessoryView: UIView? { softKeyboard ? keyRow.view : nil }

    /// A key of the row (esc, tab, an arrow), with the modifiers held for it.
    func typeSpecial(_ code: UInt16, _ chars: String) {
        key(code, chars, flags: sticky.flags)
        sticky.clear()
    }

    @objc private func doubleTapped(_ g: UITapGestureRecognizer) {
        let p = g.location(in: self)
        mouse(1, p, clicks: 1)
        mouse(2, p, clicks: 1)
        mouse(1, p, clicks: 2)
        mouse(2, p, clicks: 2)
    }

    @objc private func panned(_ g: UIPanGestureRecognizer) {
        let p = g.location(in: self)
        switch g.state {
        case .began: mouse(1, p)
        case .changed: mouse(6, p)
        case .ended, .cancelled, .failed: mouse(2, p)
        default: break
        }
    }

    private var lastScroll = CGPoint.zero
    /// On the desktop, one finger put on a title bar (touch mode) moves the window instead of scrolling.
    private var handleDrag = false
    @objc private func scrolled(_ g: UIPanGestureRecognizer) {
        if g.state == .began, touchGestures.contains(g), let desk = MacScreenHub.shared.bureau {
            let t = g.translation(in: self), at = g.location(in: self)
            let start = CGPoint(x: at.x - t.x, y: at.y - t.y)
            if desk.isHandle(at: mac(start)) {
                handleDrag = true
                mouse(5, start, clicks: 0)
                mouse(1, start)
            }
        }
        if handleDrag {
            switch g.state {
            case .began, .changed: mouse(6, g.location(in: self))
            default:
                mouse(2, g.location(in: self))
                handleDrag = false
            }
            return
        }
        let t = g.translation(in: self), p = mac(g.location(in: self))
        let phase: Int32 = g.state == .began ? 1 : (g.state == .ended || g.state == .cancelled) ? 8 : 4
        if g.state == .began { lastScroll = .zero }
        let s = max(shown, 0.01)
        MacAppInput.scroll(p.x, p.y, (t.x - lastScroll.x) / s, (t.y - lastScroll.y) / s, phase)
        lastScroll = t
    }

    @objc private func pressed(_ g: UILongPressGestureRecognizer) {
        guard g.state == .began else { return }
        let p = g.location(in: self)
        mouse(3, p)
        mouse(4, p)
    }

    @objc private func hovered(_ g: UIHoverGestureRecognizer) {
        let at = g.location(in: self)
        if g.state == .changed { hoverMoves += 1 }
        defer { lastHover = at }
        if mouseDrives {
            // The mouse is there, AssistiveTouch's pointer moves on the phone, and GameController says nothing of it:
            // that pointer's movement is the mouse's (it stops at the phone's edges, but it moves).
            // Only after several in a row without it: when both speak, the first of a movement may come here first.
            guard g.state == .changed, CACurrentMediaTime() - lastMouseMove > 0.5, atDesk else { return }
            silentHovers += 1
            guard silentHovers > 6 else { return }
            let d = pointerDelta(CGPoint(x: at.x - lastHover.x, y: at.y - lastHover.y))
            guard d != .zero else { return }
            if !hoverDrivesLogged {
                hoverDrivesLogged = true
                HengeLog.log("macapps", "mouse: nothing from GameController, its pointer on the phone drives the desk's")
            }
            notePace()
            moveCursor(to: CGPoint(x: cursor.x + d.x, y: cursor.y + d.y))
            pointerEvent(5, clicks: 0)
            return
        }
        if g.state == .began || g.state == .changed {
            mouse(5, g.location(in: self), clicks: 0)
            arrow.isHidden = true // a mouse or trackpad shows its own pointer
        }
    }

    @objc private func dragged(_ g: UIPanGestureRecognizer) {
        guard !mouseDrives else { return }
        let p = g.location(in: self)
        switch g.state {
        case .began: mouse(1, p)
        case .changed: mouse(6, p)
        case .ended, .cancelled, .failed: mouse(2, p)
        default: break
        }
    }

    @objc private func rightClicked(_ g: UITapGestureRecognizer) {
        guard !mouseDrives else { return }
        let p = g.location(in: self)
        mouse(3, p)
        mouse(4, p)
    }

    // MARK: a mouse at the desk

    /// On an external display (the desk: the app's windows there, or World of Warcraft there), a mouse on the phone
    /// (Bluetooth, or USB through the display) drives the Mac's pointer as on a Mac: its movement as GameController
    /// reports it (GCMouse), not where iOS's AssistiveTouch pointer is on the phone, which knows nothing of the display.
    /// Its raw movement goes to the app too (World of Warcraft turns the camera with it while it holds the pointer).
    private var mice: [GCMouse] = []
    private var mouseObservers: [NSObjectProtocol] = []
    private var heldButtons = 0
    /// The view the mice's handlers belong to. A mouse has one handler, shared by every view: when the desk starts
    /// again (a display that comes or goes, as at launch), the new view takes the mouse before the old one leaves its
    /// window, and the old one then took the handlers away: a mouse that is there and moves nothing (2026-12-29).
    private static weak var mouseOwner: MacScreenUIView?
    /// What the mouse itself moved since the last report (a finger on the phone's trackpad counts as pointer moves too).
    private var mouseEvents = 0
    private var mouseSilenceLogged = false
    private var lastMouseMove: CFTimeInterval = 0, lastPace: CFTimeInterval = 0
    private var lastHover = CGPoint.zero
    private var hoverDrivesLogged = false
    private var silentHovers = 0
    private var mouseGaps: [Double] = []
    /// A GCMouse is driving the pointer: iOS's own pointer events (AssistiveTouch's) are left out.
    private var mouseDrives: Bool { !mice.isEmpty && atDesk }
    private var atDesk: Bool {
        MacScreenHub.shared.bureau != nil || MacScreenHub.shared.external != nil || MacScreenHub.shared.processDrawsCursor
    }

    private func watchMice(_ on: Bool) {
        mouseObservers.forEach { NotificationCenter.default.removeObserver($0) }
        mouseObservers = []
        mice.forEach { forget($0) }
        mice = []
        pace?.stop()
        pace = nil
        guard on else { return }
        GCMouse.mice().forEach { take($0) }
        mouseObservers.append(NotificationCenter.default.addObserver(forName: .GCMouseDidConnect, object: nil, queue: .main) { [weak self] n in
            MainActor.assumeIsolated { if let m = n.object as? GCMouse { self?.take(m) } }
        })
        mouseObservers.append(NotificationCenter.default.addObserver(forName: .GCMouseDidDisconnect, object: nil, queue: .main) { [weak self] n in
            MainActor.assumeIsolated {
                guard let self, let m = n.object as? GCMouse else { return }
                self.forget(m)
                self.mice.removeAll { $0 === m }
                HengeLog.log("macapps", "mouse gone: \(m.vendorName ?? "?")")
            }
        })
    }

    private func take(_ m: GCMouse) {
        guard !mice.contains(where: { $0 === m }), let input = m.mouseInput else { return }
        mice.append(m)
        Self.mouseOwner = self
        mouseEvents = 0
        mouseSilenceLogged = false
        HengeLog.log("macapps", "mouse: \(m.vendorName ?? "?") drives the pointer at the desk")
        input.mouseMovedHandler = { [weak self] _, dx, dy in
            MainActor.assumeIsolated { self?.mouseMoved(Double(dx), Double(dy)) }
        }
        let buttons: [(GCControllerButtonInput?, Int)] = [(input.leftButton, 0), (input.rightButton, 1), (input.middleButton, 2)]
        for (button, index) in buttons {
            button?.pressedChangedHandler = { [weak self] _, _, pressed in
                MainActor.assumeIsolated { self?.mouseButton(index, pressed) }
            }
        }
        input.scroll.valueChangedHandler = { [weak self] _, x, y in
            MainActor.assumeIsolated { self?.mouseWheel(Double(x), Double(y)) }
        }
    }

    private func forget(_ m: GCMouse) {
        heldButtons = 0
        guard Self.mouseOwner == nil || Self.mouseOwner === self, let input = m.mouseInput else { return }
        input.mouseMovedHandler = nil
        input.leftButton.pressedChangedHandler = nil
        input.rightButton?.pressedChangedHandler = nil
        input.middleButton?.pressedChangedHandler = nil
        input.scroll.valueChangedHandler = nil
    }

    /// Bluetooth brings movements in packets: what the eye sees is the gap between packets, not the count.
    private func notePace() {
        let now = CACurrentMediaTime(), gap = (now - lastPace) * 1000
        lastPace = now
        if gap > 2, gap < 100 { mouseGaps.append(gap) }
    }

    private func mouseMoved(_ dx: Double, _ dy: Double) {
        mouseEvents += 1
        lastMouseMove = CACurrentMediaTime()
        silentHovers = 0
        notePace()
        guard atDesk else { return }
        MacAppInput.raw(dx, dy)
        // GameController's y runs up, as the Mac's.
        if Self.pacing, let pace = startPace() { pace.add(dx, dy, at: CACurrentMediaTime()) } else { mouseMove(dx, dy) }
    }

    private func mouseMove(_ dx: Double, _ dy: Double) {
        moveCursor(to: CGPoint(x: cursor.x + dx, y: cursor.y + dy))
        pointerEvent(heldButtons & 1 != 0 ? 6 : heldButtons & 2 != 0 ? 7 : 5, clicks: 0)
    }

    /// The mouse's movement brought to the display's own frames (MousePace). Off only to compare (BureauSmooth).
    static var pacing = true
    private var pace: MousePace?
    private func startPace() -> MousePace? {
        guard let screen = MacScreenHub.shared.bureau?.view?.window?.windowScene?.screen
                ?? MacScreenHub.shared.external?.window?.windowScene?.screen ?? window?.windowScene?.screen else { return nil }
        if let pace, pace.screen === screen { return pace }
        pace?.stop()
        pace = MousePace(screen: screen) { [weak self] dx, dy in self?.mouseMove(dx, dy) }
        return pace
    }

    /// A movement as the mouse would report it, to measure the pointer with none at hand (BureauSmooth).
    func playMouse(_ dx: Double, _ dy: Double) { mouseMoved(dx, dy) }

    /// A mouse's clicks counted as AppKit counts them (a second press soon after, near the first, is a double click):
    /// GameController reports presses only.
    private var lastPress = Date.distantPast
    private var lastPressAt = CGPoint.zero
    private var pressCount: Int32 = 1

    private func mouseButton(_ index: Int, _ down: Bool) {
        guard atDesk else { return }
        pace?.settle() // the button is where the mouse is, not where the last frame showed it
        if down { heldButtons |= 1 << index } else { heldButtons &= ~(1 << index) }
        if down {
            let again = Date().timeIntervalSince(lastPress) < 0.4 && hypot(cursor.x - lastPressAt.x, cursor.y - lastPressAt.y) < 6
            pressCount = again ? min(pressCount + 1, 3) : 1
            lastPress = Date()
            lastPressAt = cursor
        }
        switch index {
        case 0: pointerEvent(down ? 1 : 2, clicks: pressCount)
        case 1: pointerEvent(down ? 3 : 4, clicks: pressCount)
        default: pointerEvent(down ? 25 : 26, clicks: pressCount)
        }
    }

    private func mouseWheel(_ x: Double, _ y: Double) {
        guard atDesk, x != 0 || y != 0 else { return }
        MacAppInput.scroll(cursor.x, cursor.y, x * 10, y * 10, 0)
    }

    // MARK: the keyboard

    override var canBecomeFirstResponder: Bool { true }
    var hasText: Bool { true }

    func insertText(_ text: String) {
        let held = sticky.flags
        for ch in text {
            var s = String(ch)
            if s == "\n" { key(36, "\r", flags: held); continue }
            let (code, shift) = MacKeys.code(for: ch)
            var flags = held | (shift ? 1 << 17 : 0)
            // With Command or Control held the key's plain character, as AppKit's key equivalents expect (⌘L, ⌃A);
            // Shift held from the row makes a letter a capital.
            if held & (1 << 20 | 1 << 18) != 0 { s = s.lowercased() }
            else if held & (1 << 17) != 0 { s = s.uppercased(); flags |= 1 << 17 }
            key(code, s, flags: flags)
        }
        sticky.clear()
    }

    func deleteBackward() {
        key(51, "\u{7f}", flags: sticky.flags)
        sticky.clear()
    }

    private func key(_ code: UInt16, _ chars: String, flags: UInt = 0) {
        MacAppInput.key(true, code, chars, flags)
        MacAppInput.key(false, code, chars, flags)
    }

    /// A hardware keyboard: every key with its Mac key code, held as long as it is held, with its modifiers (Command
    /// shortcuts included). Not passed on, so the text path (insertText) doesn't type it a second time.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var rest = Set<UIPress>()
        for p in presses {
            guard let k = p.key, let code = MacKeys.hid(k.keyCode) else {
                if let k = p.key { DeskKeys.shared.modifier(k.keyCode.rawValue, true, by: "UIKit") }
                rest.insert(p)
                continue
            }
            MacAppInput.key(true, code.0, MacKeys.chars(k, code), MacKeys.flags(k.modifierFlags))
        }
        if !rest.isEmpty { super.pressesBegan(rest, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var rest = Set<UIPress>()
        for p in presses {
            guard let k = p.key, let code = MacKeys.hid(k.keyCode) else {
                if let k = p.key { DeskKeys.shared.modifier(k.keyCode.rawValue, false, by: "UIKit") }
                rest.insert(p)
                continue
            }
            MacAppInput.key(false, code.0, MacKeys.chars(k, code), MacKeys.flags(k.modifierFlags))
        }
        if !rest.isEmpty { super.pressesEnded(rest, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) { pressesEnded(presses, with: event) }
}

/// Modifiers tapped on the key row: held for the next key, then let go (AppKit's flag bits).
final class MacStickyKeys: ObservableObject {
    @Published private(set) var flags: UInt = 0
    func toggle(_ flag: UInt) { flags ^= flag }
    func clear() { if flags != 0 { flags = 0 } }
}

/// The row over the iOS keyboard on a Mac app's screen.
struct MacKeyRow: View {
    @ObservedObject var sticky: MacStickyKeys
    let press: (UInt16, String) -> Void

    var body: some View {
        HStack(spacing: 5) {
            key("esc", 53, "\u{1b}")
            key("tab", 48, "\t")
            modifier("⌃", 1 << 18, "Control")
            modifier("⌥", 1 << 19, "Option")
            modifier("⇧", 1 << 17, "Shift")
            modifier("⌘", 1 << 20, "Command")
            key("←", 123, "\u{F702}")
            key("↑", 126, "\u{F700}")
            key("↓", 125, "\u{F701}")
            key("→", 124, "\u{F703}")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .frame(height: 50)
    }

    private func key(_ label: String, _ code: UInt16, _ chars: String) -> some View {
        Button {
            press(code, chars)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        } label: {
            Text(label)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Desk.text)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Desk.raised, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .accessibilityLabel(label)
    }

    private func modifier(_ symbol: String, _ flag: UInt, _ name: String) -> some View {
        let on = sticky.flags & flag != 0
        return Button {
            sticky.toggle(flag)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        } label: {
            Text(symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(on ? Color.white : Desk.text)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(on ? Desk.accent : Desk.raised, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .accessibilityLabel(name)
    }
}

/// The Mac's key codes (Carbon's kVK_ values) for what the iOS keyboard types.
enum MacKeys {
    private static let ansi: [Character: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13,
        "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25,
        "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38,
        "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "\t": 48, " ": 49, "`": 50,
    ]
    private static let shifted: [Character: Character] = [
        "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8", "(": "9", ")": "0", "_": "-",
        "+": "=", "{": "[", "}": "]", "|": "\\", ":": ";", "\"": "'", "<": ",", ">": ".", "?": "/", "~": "`",
    ]

    static func code(for ch: Character) -> (UInt16, Bool) {
        if let c = ansi[ch] { return (c, false) }
        if ch.isUppercase, let lower = ch.lowercased().first, let c = ansi[lower] { return (c, true) }
        if let base = shifted[ch], let c = ansi[base] { return (c, true) }
        return (0, false)
    }

    /// Keys whose characters are not what they print: arrows, escape, return, delete, tab, function and page keys
    /// (AppKit's NSUpArrowFunctionKey and friends).
    static let special: [UIKeyboardHIDUsage: (UInt16, String)] = [
        .keyboardLeftArrow: (123, "\u{F702}"), .keyboardRightArrow: (124, "\u{F703}"), .keyboardDownArrow: (125, "\u{F701}"),
        .keyboardUpArrow: (126, "\u{F700}"), .keyboardEscape: (53, "\u{1b}"), .keyboardReturnOrEnter: (36, "\r"),
        .keypadEnter: (76, "\u{3}"), .keyboardDeleteOrBackspace: (51, "\u{7f}"), .keyboardTab: (48, "\t"),
        .keyboardDeleteForward: (117, "\u{F728}"), .keyboardHome: (115, "\u{F729}"), .keyboardEnd: (119, "\u{F72B}"),
        .keyboardPageUp: (116, "\u{F72C}"), .keyboardPageDown: (121, "\u{F72D}"),
        .keyboardF1: (122, "\u{F704}"), .keyboardF2: (120, "\u{F705}"), .keyboardF3: (99, "\u{F706}"), .keyboardF4: (118, "\u{F707}"),
        .keyboardF5: (96, "\u{F708}"), .keyboardF6: (97, "\u{F709}"), .keyboardF7: (98, "\u{F70A}"), .keyboardF8: (100, "\u{F70B}"),
        .keyboardF9: (101, "\u{F70C}"), .keyboardF10: (109, "\u{F70D}"), .keyboardF11: (103, "\u{F70E}"), .keyboardF12: (111, "\u{F70F}"),
    ]

    /// Printing keys by position (US layout positions, as the Mac's key codes are): letters, digits, punctuation, space.
    private static let printing: [UIKeyboardHIDUsage: UInt16] = [
        .keyboardA: 0, .keyboardS: 1, .keyboardD: 2, .keyboardF: 3, .keyboardH: 4, .keyboardG: 5, .keyboardZ: 6, .keyboardX: 7,
        .keyboardC: 8, .keyboardV: 9, .keyboardB: 11, .keyboardQ: 12, .keyboardW: 13, .keyboardE: 14, .keyboardR: 15,
        .keyboardY: 16, .keyboardT: 17, .keyboard1: 18, .keyboard2: 19, .keyboard3: 20, .keyboard4: 21, .keyboard6: 22,
        .keyboard5: 23, .keyboardEqualSign: 24, .keyboard9: 25, .keyboard7: 26, .keyboardHyphen: 27, .keyboard8: 28,
        .keyboard0: 29, .keyboardCloseBracket: 30, .keyboardO: 31, .keyboardU: 32, .keyboardOpenBracket: 33, .keyboardI: 34,
        .keyboardP: 35, .keyboardL: 37, .keyboardJ: 38, .keyboardQuote: 39, .keyboardK: 40, .keyboardSemicolon: 41,
        .keyboardBackslash: 42, .keyboardComma: 43, .keyboardSlash: 44, .keyboardN: 45, .keyboardM: 46, .keyboardPeriod: 47,
        .keyboardSpacebar: 49, .keyboardGraveAccentAndTilde: 50,
    ]

    /// A hardware key's Mac key code and fixed characters (empty: the key's own), or nil for keys not passed on
    /// (modifiers alone, media keys).
    static func hid(_ usage: UIKeyboardHIDUsage) -> (UInt16, String)? {
        if let s = special[usage] { return s }
        if let c = printing[usage] { return (c, "") }
        return nil
    }

    static func chars(_ k: UIKey, _ code: (UInt16, String)) -> String {
        if !code.1.isEmpty { return code.1 }
        // With Command (or Control) held, the plain character, as AppKit's key equivalents expect.
        if k.modifierFlags.contains(.command) || k.modifierFlags.contains(.control) { return k.charactersIgnoringModifiers }
        return k.characters
    }

    @MainActor
    static func flags(_ m: UIKeyModifierFlags) -> UInt {
        var f: UInt = 0
        if m.contains(.shift) { f |= 1 << 17 }
        if m.contains(.alternate) { f |= 1 << 19 }
        // Exchanged on the iPhone for iOS to let them through (DeskKeys), exchanged back.
        if m.contains(DeskKeys.swapped ? .command : .control) { f |= 1 << 18 }
        if m.contains(DeskKeys.command) { f |= 1 << 20 }
        return f
    }
}

struct MacScreenView: UIViewRepresentable {
    let screen: CGSize
    func makeUIView(context: Context) -> MacScreenUIView {
        let v = MacScreenUIView()
        v.screen = screen
        MacScreenHub.shared.view = v
        return v
    }
    func updateUIView(_ v: MacScreenUIView, context: Context) { v.refresh() }
}

/// The app's menu bar menus (a Mac app's menu bar has no place on the phone), as an iOS menu: built afresh each time
/// it opens, so items are enabled, ticked and filled in as the app has them then.
struct MacMenuButton: UIViewRepresentable {
    func makeUIView(context: Context) -> UIButton {
        var c = UIButton.Configuration.plain()
        c.image = UIImage(systemName: "menubar.rectangle", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium))
        c.baseForegroundColor = UIColor.white.withAlphaComponent(0.9)
        c.background.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        c.background.cornerRadius = 19
        c.contentInsets = .zero
        let b = UIButton(configuration: c)
        b.showsMenuAsPrimaryAction = true
        b.menu = UIMenu(children: [UIDeferredMenuElement.uncached { done in done(MacMenuButton.elements()) }])
        return b
    }

    func updateUIView(_ b: UIButton, context: Context) {}

    static func elements() -> [UIMenuElement] {
        guard let raw = henge_tl_app_main_menu(),
              let items = Unmanaged<NSArray>.fromOpaque(raw).takeRetainedValue() as? [[String: Any]], !items.isEmpty else {
            return [UIAction(title: "This app has no menus", attributes: .disabled) { _ in }]
        }
        return build(items)
    }

    /// Items as iOS menu elements; a Mac menu's separators become iOS's inline groups.
    private static func build(_ items: [[String: Any]]) -> [UIMenuElement] {
        var groups: [[UIMenuElement]] = [[]]
        for it in items {
            if it["separator"] as? Bool == true {
                groups.append([])
                continue
            }
            let title = it["title"] as? String ?? ""
            let path = (it["path"] as? [NSNumber] ?? []).map { Int32(truncating: $0) }
            if let kids = it["children"] as? [[String: Any]] {
                groups[groups.count - 1].append(UIMenu(title: title, children: build(kids)))
                continue
            }
            let enabled = it["enabled"] as? Bool ?? true
            let state = it["state"] as? Int ?? 0
            let a = UIAction(title: title, attributes: enabled ? [] : .disabled,
                             state: state > 0 ? .on : state < 0 ? .mixed : .off) { _ in
                path.withUnsafeBufferPointer { henge_tl_app_menu_choose($0.baseAddress, Int32(path.count)) }
            }
            groups[groups.count - 1].append(a)
        }
        let filled = groups.filter { !$0.isEmpty }
        if filled.count == 1 { return filled[0] }
        return filled.map { UIMenu(title: "", options: .displayInline, children: $0) }
    }
}

/// Where Henge's AppKit's "a window changed" lands (a C callback, on the main thread).
final class MacScreenHub {
    static let shared = MacScreenHub()
    weak var view: MacScreenUIView?
    /// The external display's view, while a Mac app has one (MacExternalScreen.swift).
    weak var external: MacExternalUIView?
    /// The app in its own process draws its own pointer (World of Warcraft, Slashplayed's): no arrow over it.
    var processDrawsCursor = false
    /// The app's own process, when it runs in one (MacProcess.swift): input goes there, and its screen is shown.
    var process: MacProcess?
    /// The desktop on the external display (Bureau.swift), while it is up: all input goes to it, and it passes each
    /// event to the app it is for.
    var bureau: BureauHub?
}

/// The screen's input, to the app: inside Henge X, or in its own process (as lines, MacProcess.swift).
@MainActor
enum MacAppInput {
    /// What went to the app since the last report (MacScreenUIView logs one every 5 s while there is input).
    static var moves = 0, presses = 0, scrolls = 0, keys = 0

    static func mouse(_ type: Int32, _ x: Double, _ y: Double, _ clicks: Int32, _ flags: UInt) {
        if type == 5 || type == 6 { moves += 1 } else if type == 1 || type == 3 { presses += 1 }
        if let desk = MacScreenHub.shared.bureau { desk.mouse(type, x, y, clicks, flags); return }
        if let p = MacScreenHub.shared.process { p.send("mouse \(type) \(x) \(y) \(clicks) \(flags)") }
        else { henge_tl_app_mouse(type, x, y, clicks, flags) }
    }

    /// A mouse's raw movement (GameController's, y up), for an app in its own process that reads it (World of
    /// Warcraft, Slashplayed's mouselook).
    static func raw(_ dx: Double, _ dy: Double) {
        if let desk = MacScreenHub.shared.bureau { desk.raw(dx, dy); return }
        MacScreenHub.shared.process?.send("raw \(dx) \(dy)")
    }

    static func scroll(_ x: Double, _ y: Double, _ dx: Double, _ dy: Double, _ phase: Int32) {
        scrolls += 1
        if let desk = MacScreenHub.shared.bureau { desk.scroll(x, y, dx, dy, phase); return }
        if let p = MacScreenHub.shared.process { p.send("scroll \(x) \(y) \(dx) \(dy) \(phase)") }
        else { henge_tl_app_scroll(x, y, dx, dy, phase) }
    }

    static func key(_ down: Bool, _ code: UInt16, _ chars: String, _ flags: UInt) {
        if down { keys += 1 }
        if let desk = MacScreenHub.shared.bureau { desk.key(down, code, chars, flags); return }
        if let p = MacScreenHub.shared.process {
            let hex = chars.utf8.map { String(format: "%02x", $0) }.joined()
            p.send("key \(down ? 1 : 0) \(code) \(flags) \(hex)")
        } else {
            chars.withCString { henge_tl_app_key(down ? 1 : 0, code, $0, flags) }
        }
    }
}

/// The full-screen place a windowed Mac app runs in: loads it, enters its main, shows its windows.
struct MacAppScreen: View {
    /// The Mac app, or nil for World of Warcraft (`wow`).
    let app: MacApp?
    /// In a process of its own (MacProcess.swift) rather than inside Henge X.
    var separate = false
    /// World of Warcraft, in its own process (WoWFiles.swift, HengeWoWProcess): its flavor, Slashplayed's name for
    /// the game ("retail").
    var wow: String? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var process: MacProcess?
    @State private var status = "Loading…"
    @State private var started = false
    @State private var trackpad = UserDefaults.standard.object(forKey: MacScreenUIView.trackpadKey) as? Bool ?? false
    /// What the pointer button just switched to, said for a moment: in touch mode one finger scrolls and the pointer
    /// only jumps where a tap lands, which reads as a pointer that stopped working (2026-12-14).
    @State private var modeHint: String?
    private let screen = MacAppScreen.screenSize()

    /// The Mac's screen in points: the device's long side by short side, made a little larger than the device so
    /// a desktop app has room (it is shown scaled down to fit).
    static func screenSize() -> CGSize { screenSize(for: UIScreen.main.bounds.size) }

    /// A Mac screen for a view of this size: its shape, landscape, a little larger than its points on a phone's small
    /// screen; as large as its points on a tablet-sized one (the Duo open: 951x669, 2026-12-17).
    static func screenSize(for b: CGSize) -> CGSize {
        let long = max(b.width, b.height), short = min(b.width, b.height)
        let zoom: CGFloat = UIDevice.current.userInterfaceIdiom == .pad || short >= 600 ? 1.0 : 1.35
        return CGSize(width: (long * zoom).rounded(), height: (short * zoom).rounded())
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            MacScreenView(screen: screen).ignoresSafeArea()
            HStack(spacing: 10) {
                // Trackpad (fingers move the pointer) or touch (tap where to click).
                Button {
                    trackpad.toggle()
                    MacScreenHub.shared.view?.trackpad = trackpad
                    HengeLog.log("macapps", "pointer mode: \(trackpad ? "trackpad" : "touch")")
                    let hint = trackpad ? "Trackpad: your finger moves the pointer, a tap clicks"
                                        : "Touch: tap where to click, one finger scrolls"
                    modeHint = hint
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { if modeHint == hint { modeHint = nil } }
                } label: {
                    Image(systemName: trackpad ? "cursorarrow" : "hand.point.up.left")
                        .font(.system(size: 15, weight: .medium)).foregroundStyle(.white.opacity(0.9))
                        .frame(width: 38, height: 38).background(.black.opacity(0.45), in: Circle())
                }
                if !separate && wow == nil { MacMenuButton().frame(width: 38, height: 38) }
                Button { MacScreenHub.shared.view?.toggleKeyboard() } label: {
                    Image(systemName: "keyboard").font(.system(size: 15, weight: .medium)).foregroundStyle(.white.opacity(0.9))
                        .frame(width: 38, height: 38).background(.black.opacity(0.45), in: Circle())
                }
                if separate || wow != nil {
                    // Quits the app: its process ends.
                    Button { stopProcess(); dismiss() } label: {
                        Image(systemName: "xmark").font(.system(size: 15, weight: .medium)).foregroundStyle(.white.opacity(0.9))
                            .frame(width: 38, height: 38).background(.black.opacity(0.45), in: Circle())
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(14)
            if let modeHint {
                Text(modeHint).font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(.black.opacity(0.55), in: Capsule())
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom).padding(.bottom, 64)
            }
            if let process {
                MacProcessPresence(process: process)
                MacProcessStatus(process: process)
            } else if !started || !status.isEmpty {
                Text(status).font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(.black.opacity(0.55), in: Capsule()).padding(16)
            }
        }
        .statusBarHidden()
        .modifier(MacExternalScreenModifier())
        .task { await start() }
        .onDisappear { stopProcess() }
    }

    private func stopProcess() {
        guard separate || wow != nil else { return }
        process?.stop()
        MacScreenHub.shared.process = nil
        MacScreenHub.shared.processDrawsCursor = false
    }

    private func start() async {
        guard !started else { return }
        started = true
        // An external display, if there is one, is the Mac's screen: its view comes a moment after this screen does.
        var size = screen, scale = min(UIScreen.main.scale, 2) // 2x at most: the app draws in software
        for _ in 0..<15 where MacScreenHub.shared.external == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
        if let display = MacScreenHub.shared.external?.window?.windowScene?.screen {
            (size, scale) = MacExternalUIView.macScreen(for: display)
            HengeLog.log("macapps", "the Mac's screen is the external display: \(Int(size.width))x\(Int(size.height)) pt at \(scale)x")
        }
        MacScreenHub.shared.view?.screen = size
        MacScreenHub.shared.external?.screen = size
        if let wow {
            // On an external display the game draws at 2x on half the display's pixels in points (3840x2160 pixels:
            // 1920x1080 points), as on a Mac's Retina screen; its UI is sized as on a 1080p screen, sharp. It draws
            // its own pointer, so Henge X's arrow stays hidden there.
            if let display = MacScreenHub.shared.external?.window?.windowScene?.screen {
                let px = display.currentMode?.size ?? display.nativeBounds.size
                size = CGSize(width: (max(px.width, px.height) / 2).rounded(), height: (min(px.width, px.height) / 2).rounded())
                scale = 2
                MacScreenHub.shared.view?.screen = size
                MacScreenHub.shared.external?.screen = size
                HengeLog.log("wow", "on the external display: \(Int(size.width))x\(Int(size.height)) pt at 2x")
            }
            MacScreenHub.shared.processDrawsCursor = true
            // The game's folder (what the Mac sent moved in), then its process, which shows the game's window.
            let (home, hasClient) = await Task.detached(priority: .userInitiated) { WoWFiles.prepare() }.value
            guard let home, hasClient else {
                status = home == nil ? "Zereth has no shared folder for the game (no app group)."
                                     : "World of Warcraft isn't in Zereth yet: copy it from the Mac first."
                return
            }
            let p = MacProcess(appPath: nil, screen: size, scale: scale, extensionFile: "HengeWoWProcess.appex",
                               extra: ["flavor": wow, "home": home.path])
            p.onChange = { MacScreenHub.shared.view?.refresh() }
            MacScreenHub.shared.process = p
            process = p
            HengeLog.log("wow", "opening World of Warcraft (\(wow)) in a process of its own, screen \(Int(size.width))x\(Int(size.height)) pt at \(scale)x")
            p.start()
            return
        }
        guard let app else { return }
        if separate {
            // Where the app's process can read the app (the app group's container), then the process, which shows the
            // Mac's screen once it has one.
            let url = app.url
            let path = await Task.detached(priority: .userInitiated) { MacProcess.reachablePath(for: url) }.value
            let p = MacProcess(appPath: path, screen: size, scale: scale)
            p.onChange = { MacScreenHub.shared.view?.refresh() }
            MacScreenHub.shared.process = p
            process = p
            HengeLog.log("macapps", "opening \(app.name) in a process of its own (\(path)), screen \(Int(size.width))x\(Int(size.height)) pt at \(scale)x")
            p.start()
            return
        }
        henge_tl_app_set_screen(size.width, size.height, scale)
        henge_tl_app_on_change { MacScreenHub.shared.view?.refresh() }
        let path = app.url.path
        HengeLog.log("macapps", "opening \(app.name) with windows (\(path))")
        let failure: String? = await Task.detached(priority: .userInitiated) {
            var err = [CChar](repeating: 0, count: 512)
            return henge_tl_app_load(path, &err, err.count) == 0 ? nil : String(cString: err)
        }.value
        if let failure {
            HengeLog.log("macapps", "could not load \(app.name): \(failure)")
            status = "Could not open it: \(failure)"
            return
        }
        status = "Starting…"
        henge_tl_app_run_soon { rc in
            HengeLog.log("macapps", "the app's main returned \(rc)")
        }
        try? await Task.sleep(nanoseconds: 4_000_000_000)
        status = ""
    }
}

/// What the app's own process is doing, over its screen while it starts or when something went wrong.
private struct MacProcessStatus: View {
    @ObservedObject var process: MacProcess
    var body: some View {
        if !process.status.isEmpty {
            Text(process.status).font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(.black.opacity(0.55), in: Capsule()).padding(16)
        }
    }
}
