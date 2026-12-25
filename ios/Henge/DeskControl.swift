// SPDX-License-Identifier: GPL-2.0-or-later
// The desk's one button on the phone: the keyboard. A tap opens or closes it; held, a menu (touch or the mouse, and
// leaving full screen); dragged, it goes where the finger leaves it, kept for the next time. Above everything, touched
// directly whatever the pointer's mode (the desk lets every other touch through). The pointer clicks it too
// (BureauHub.controlButton), from the place this view reports.

import GameController
import SwiftUI
import UIKit

/// The button's place: its centre as fractions of where it may go (0 left or top, 1 right or bottom), so a desk of
/// another size, the phone folded or open, keeps it in the same corner.
enum DeskControlPlace {
    static let phoneKey = "HengeDeskButtonPlace"
    static let externalKey = "HengeDeskButtonPlaceExternal"
    static let stickKey = "HengeDeskStickPlace"
    /// The button bottom right, as before it moved; the stick on the left, above the game's chat.
    static func get(_ key: String) -> CGPoint {
        guard let a = UserDefaults.standard.array(forKey: key) as? [Double], a.count == 2 else {
            return key == stickKey ? CGPoint(x: 0, y: 0.45) : CGPoint(x: 1, y: 1)
        }
        return CGPoint(x: min(max(a[0], 0), 1), y: min(max(a[1], 0), 1))
    }
    static func set(_ p: CGPoint, _ key: String) {
        UserDefaults.standard.set([Double(min(max(p.x, 0), 1)), Double(min(max(p.y, 0), 1))], forKey: key)
    }
}

/// SwiftUI's place for the controls: an empty view that puts them straight on its window, over everything, the
/// window's size. Inside SwiftUI they were laid out in a frame the keyboard shrank, and that stayed shrunk once the
/// desk's keyboard had gone, so the button stayed up (17/12/2026).
struct DeskControlOverlay: UIViewRepresentable {
    func makeUIView(context: Context) -> DeskControlAnchor { DeskControlAnchor() }
    func updateUIView(_ view: DeskControlAnchor, context: Context) {}
    static func dismantleUIView(_ view: DeskControlAnchor, coordinator: ()) { view.control.removeFromSuperview() }
}

final class DeskControlAnchor: UIView {
    let control = DeskControlView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        control.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard let w = window else {
            control.removeFromSuperview()
            return
        }
        control.frame = w.bounds
        if control.superview !== w { w.addSubview(control) } else { w.bringSubviewToFront(control) }
    }
}

final class DeskControlView: UIView {
    static weak var shared: DeskControlView?
    static let size: CGFloat = 40
    static let margin: CGFloat = 14

    private let button = DeskControlButton(type: .custom)
    private let stick = DeskStickView()
    private let glass = UIVisualEffectView(effect: nil)
    /// The keyboard's frame in this view while it's up (its notifications; nil when down). The keyboard layout guide
    /// didn't come back down when the keyboard left for the desk's empty input view, and kept the button up.
    private var keyboard: CGRect?
    private var place = DeskControlPlace.get(DeskControlPlace.phoneKey)
    /// While a finger or the pointer drags it: its centre, free of the fractions until it is put down.
    private var dragCenter: CGPoint?
    private var dragFrom: CGPoint = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        Self.shared = self
        backgroundColor = .clear
        for name in [UIResponder.keyboardWillChangeFrameNotification, UIResponder.keyboardWillHideNotification,
                     MacScreenUIView.softKeyboardChanged] {
            NotificationCenter.default.addObserver(self, selector: #selector(keyboardChanged(_:)), name: name, object: nil)
        }

        glass.isUserInteractionEnabled = false
        glass.clipsToBounds = true
        addSubview(glass)
        addSubview(button)
        button.accessibilityLabel = "Keyboard"
        button.addAction(UIAction { _ in
            BureauHub.log("the desk's button: the keyboard (touch)")
            MacScreenHub.shared.view?.toggleKeyboard()
        }, for: .primaryActionTriggered)
        // Held: iOS's own menu (its look, its animation), as on any iPhone button.
        button.showsMenuAsPrimaryAction = false
        button.menu = UIMenu(children: [UIDeferredMenuElement.uncached { done in done(Self.menuItems()) }])
        button.isContextMenuInteractionEnabled = true
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.maximumNumberOfTouches = 1
        // Alongside the hold: a finger held for the menu that rolls a little must not take it away.
        pan.delegate = self
        button.addGestureRecognizer(pan)
        addSubview(stick)
        stick.owner = self
        restyle()
        NotificationCenter.default.addObserver(self, selector: #selector(stateChanged), name: BureauHub.stateChanged, object: nil)
        for name in [NSNotification.Name.GCControllerDidConnect, .GCControllerDidDisconnect] {
            NotificationCenter.default.addObserver(self, selector: #selector(stateChanged), name: name, object: nil)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            Self.shared = self
            stateChanged()
        } else if Self.shared === self {
            BureauHub.shared.phoneButton = nil
        }
    }

    /// The menu as it is now: the pointer's mode checked, leaving full screen when the front window is.
    private static func menuItems() -> [UIMenuElement] {
        let pointer = UserDefaults.standard.bool(forKey: MacScreenUIView.trackpadKey)
        let modes = UIMenu(options: .displayInline, children: [
            UIAction(title: DeskText.t("Touch"), image: UIImage(systemName: "hand.point.up.left"), state: pointer ? .off : .on) { _ in
                BureauScreen.setPointer(false)
            },
            UIAction(title: DeskText.t("Mouse"), image: UIImage(systemName: "cursorarrow"), state: pointer ? .on : .off) { _ in
                BureauScreen.setPointer(true)
            },
        ])
        guard BureauHub.shared.chromeHidden else { return [modes] }
        return [modes, UIAction(title: DeskText.t("Exit Full Screen"), image: UIImage(systemName: "arrow.down.right.and.arrow.up.left")) { _ in
            BureauHub.shared.exitFullScreen()
        }]
    }

    @objc private func stateChanged() {
        restyle()
        let show = BureauHub.shared.wantsStick
        if show == stick.isHidden {
            stick.isHidden = !show
            if !show { stick.release() }
            BureauHub.log("the touch stick: \(show ? "shown" : "hidden")")
        }
    }

    /// The look it was given last: restyled only when light or dark changes, since a new image or glass during a
    /// press would cut the press short.
    private var styledLight: Bool?

    private func restyle() {
        let light = DeskTheme.lightMode
        guard styledLight != light else { return }
        styledLight = light
        overrideUserInterfaceStyle = light ? .light : .dark
        if #available(iOS 26.0, *) {
            glass.effect = UIGlassEffect(style: .regular)
            DeskTheme.round(glass, Self.size / 2)
        } else {
            glass.effect = nil
            glass.backgroundColor = UIColor.black.withAlphaComponent(0.45)
            glass.layer.cornerRadius = Self.size / 2
        }
        let tint: UIColor = {
            if #available(iOS 26.0, *) { return light ? UIColor(white: 0.12, alpha: 1) : .white }
            return UIColor.white.withAlphaComponent(0.9)
        }()
        button.setImage(UIImage(systemName: "keyboard", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)), for: .normal)
        button.tintColor = tint
    }

    // MARK: place

    override func layoutSubviews() {
        super.layoutSubviews()
        let c = dragCenter.map { clamp($0) } ?? center(for: place)
        let f = CGRect(x: c.x - Self.size / 2, y: c.y - Self.size / 2, width: Self.size, height: Self.size)
        button.frame = f
        glass.frame = f
        let s = stick.dragCenter.map { clamp($0, DeskStickView.size) } ?? center(for: stick.place, DeskStickView.size)
        stick.frame = CGRect(x: s.x - DeskStickView.size / 2, y: s.y - DeskStickView.size / 2, width: DeskStickView.size, height: DeskStickView.size)
        report()
        // The keyboard's top for the hub (the game's box kept above it).
        BureauHub.shared.keyboardTop = keyboard?.minY
    }

    /// The keyboard came, went or changed: the controls go above it, or back where they belong, with it.
    @objc private func keyboardChanged(_ n: Notification) {
        guard let w = window else { return }
        // The desk's keys with no keyboard drawn (its empty input view): down, whatever frame iOS reports or doesn't
        // (closing it that way gave no frame that said so, and the button stayed up).
        if MacScreenHub.shared.view?.keyboardHidden == true || n.name == UIResponder.keyboardWillHideNotification {
            move(keyboard: nil, n)
            return
        }
        guard let end = n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        let space = w.windowScene?.screen.coordinateSpace ?? w.screen.coordinateSpace
        let r = convert(end, from: space)
        // Down: off the bottom, or too short to be a keyboard.
        let up = r.height > 60 && r.minY < bounds.maxY - 20
        move(keyboard: up ? r : nil, n)
    }

    private func move(keyboard now: CGRect?, _ n: Notification) {
        guard now != keyboard else { return }
        keyboard = now
        BureauHub.log((now.map { "the desk's button: the keyboard is up to \(Int($0.minY)) pt" } ?? "the desk's button: no keyboard")
                      + "; view \(Int(bounds.width))x\(Int(bounds.height)) in \(String(describing: type(of: superview as Any))), insets \(safeAreaInsets), window insets \(window?.safeAreaInsets ?? .zero)")
        let duration = n.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0.25
        UIView.animate(withDuration: max(0.1, duration)) {
            self.setNeedsLayout()
            self.layoutIfNeeded()
        }
    }

    /// Where the centre of a control of that size may go.
    private func range(_ size: CGFloat = DeskControlView.size, keyboard counts: Bool = true) -> CGRect {
        // The window's own insets (its corners and home indicator): this view's, given by SwiftUI's hosting view, also
        // count a keyboard, and kept counting it once the desk's keyboard had gone (the button stayed up).
        let insets = window?.safeAreaInsets ?? safeAreaInsets
        var a = bounds.inset(by: insets).insetBy(dx: Self.margin, dy: Self.margin)
        if counts, let k = keyboard { a.size.height = max(0, min(a.maxY, k.minY - Self.margin) - a.minY) }
        let r = a.insetBy(dx: size / 2, dy: size / 2)
        return r.width > 0 && r.height > 0 ? r : CGRect(x: a.midX, y: a.midY, width: 0, height: 0)
    }

    /// Its place on the whole screen; only pushed up when the keyboard would cover it.
    private func center(for p: CGPoint, _ size: CGFloat = DeskControlView.size) -> CGPoint {
        let r = range(size, keyboard: false)
        return clamp(CGPoint(x: r.minX + p.x * r.width, y: r.minY + p.y * r.height), size)
    }

    fileprivate func clamp(_ c: CGPoint, _ size: CGFloat = DeskControlView.size) -> CGPoint {
        let r = range(size)
        return CGPoint(x: min(max(c.x, r.minX), r.maxX), y: min(max(c.y, r.minY), r.maxY))
    }

    fileprivate func fraction(of c: CGPoint, _ size: CGFloat = DeskControlView.size) -> CGPoint {
        let r = range(size, keyboard: false)
        return CGPoint(x: r.width > 0 ? (c.x - r.minX) / r.width : 1, y: r.height > 0 ? (c.y - r.minY) / r.height : 1)
    }

    /// Its place in the window, for the pointer.
    private func report() {
        guard window != nil else { return }
        BureauHub.shared.phoneButton = button.convert(button.bounds, to: nil)
    }

    // MARK: moving it

    @objc private func panned(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: self)
        switch g.state {
        case .began, .changed:
            if dragCenter == nil {
                // Moving starts past 22 pt, never while the menu shows: a finger held for the menu rolls a little.
                guard !button.menuShowing, hypot(t.x, t.y) >= 22 else { return }
                begin()
            }
            drag(to: CGPoint(x: dragFrom.x + t.x, y: dragFrom.y + t.y))
        case .ended, .cancelled, .failed:
            end(how: "finger")
        default: break
        }
    }

    /// Moving starts from where it is.
    func begin() {
        dragFrom = button.center
        dragCenter = button.center
    }

    func drag(to c: CGPoint) {
        dragCenter = c
        setNeedsLayout()
        layoutIfNeeded()
    }

    /// The pointer moves it by a distance of the window's points.
    func drag(by d: CGPoint) {
        drag(to: CGPoint(x: dragFrom.x + d.x, y: dragFrom.y + d.y))
    }

    func end(how: String) {
        guard let c = dragCenter else { return }
        place = fraction(of: clamp(c))
        dragCenter = nil
        DeskControlPlace.set(place, DeskControlPlace.phoneKey)
        setNeedsLayout()
        layoutIfNeeded()
        BureauHub.log("the desk's button: moved by \(how) to \(String(format: "%.2f", place.x)), \(String(format: "%.2f", place.y))")
    }

    // MARK: touches

    /// Only the button and the stick take touches; the desk below gets every other one.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden else { return nil }
        if button.frame.insetBy(dx: -6, dy: -6).contains(point) { return button }
        if !stick.isHidden, stick.frame.contains(point),
           hypot(point.x - stick.frame.midX, point.y - stick.frame.midY) <= DeskStickView.size / 2 + 6 { return stick }
        return nil
    }
}

/// The touch stick over World of Warcraft: a gamepad's left stick (the game's process makes a virtual one), which moves
/// the character as a gamepad's does. A finger that moves steers at once; held still half a second, it carries the
/// stick elsewhere instead, kept for the next time.
final class DeskStickView: UIView {
    static let size: CGFloat = 104
    private static let knobSize: CGFloat = 46

    weak var owner: DeskControlView?
    fileprivate var place = DeskControlPlace.get(DeskControlPlace.stickKey)
    fileprivate var dragCenter: CGPoint?
    private let base = UIVisualEffectView(effect: nil)
    private let knob = UIView()
    private enum Mode { case undecided, steering, moving }
    private var mode = Mode.undecided
    private var touch: UITouch?
    private var start: CGPoint = .zero
    private var startCenter: CGPoint = .zero
    private var holdTimer: Timer?
    private var sent = CGPoint.zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        isHidden = true
        isMultipleTouchEnabled = false
        base.isUserInteractionEnabled = false
        base.clipsToBounds = true
        addSubview(base)
        knob.isUserInteractionEnabled = false
        knob.layer.cornerRadius = Self.knobSize / 2
        knob.layer.shadowColor = UIColor.black.cgColor
        knob.layer.shadowOpacity = 0.25
        knob.layer.shadowRadius = 4
        knob.layer.shadowOffset = CGSize(width: 0, height: 1)
        addSubview(knob)
        alpha = 0.85
        accessibilityLabel = "Movement stick"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        base.frame = bounds
        if #available(iOS 26.0, *) {
            base.effect = UIGlassEffect(style: .clear)
            DeskTheme.round(base, Self.size / 2)
        } else {
            base.effect = UIBlurEffect(style: .systemUltraThinMaterialDark)
            base.layer.cornerRadius = Self.size / 2
        }
        knob.backgroundColor = UIColor.white.withAlphaComponent(0.82)
        if mode != .steering { knob.frame = CGRect(x: (bounds.width - Self.knobSize) / 2, y: (bounds.height - Self.knobSize) / 2, width: Self.knobSize, height: Self.knobSize) }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard touch == nil, let t = touches.first else { return }
        touch = t
        mode = .undecided
        start = t.location(in: superview)
        startCenter = center
        holdTimer?.invalidate()
        holdTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.mode == .undecided, self.touch != nil else { return }
                self.mode = .moving
                self.dragCenter = self.startCenter
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                UIView.animate(withDuration: 0.15) { self.transform = CGAffineTransform(scaleX: 1.1, y: 1.1) }
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touch, touches.contains(t) else { return }
        let p = t.location(in: superview)
        let d = CGPoint(x: p.x - start.x, y: p.y - start.y)
        if mode == .undecided, hypot(d.x, d.y) > 6 {
            mode = .steering
            holdTimer?.invalidate()
        }
        switch mode {
        case .steering:
            steer(t.location(in: self))
        case .moving:
            dragCenter = CGPoint(x: startCenter.x + d.x, y: startCenter.y + d.y)
            owner?.setNeedsLayout()
            owner?.layoutIfNeeded()
        case .undecided:
            break
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { finish(touches) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { finish(touches) }

    private func finish(_ touches: Set<UITouch>) {
        guard let t = touch, touches.contains(t) else { return }
        if mode == .moving, let c = dragCenter, let o = owner {
            place = o.fraction(of: o.clamp(c, Self.size), Self.size)
            DeskControlPlace.set(place, DeskControlPlace.stickKey)
            dragCenter = nil
            UIView.animate(withDuration: 0.15) { self.transform = .identity }
            o.setNeedsLayout()
            BureauHub.log("the touch stick: moved to \(String(format: "%.2f", place.x)), \(String(format: "%.2f", place.y))")
        }
        release()
    }

    /// The finger lifted or the stick hidden: back to the middle, and the game told.
    func release() {
        holdTimer?.invalidate()
        touch = nil
        let wasSteering = mode == .steering
        mode = .undecided
        UIView.animate(withDuration: 0.12) { self.setNeedsLayout(); self.layoutIfNeeded() }
        if wasSteering || sent != .zero {
            sent = .zero
            BureauHub.shared.stick(0, 0)
        }
    }

    /// The knob under the finger, within the base; the game gets the direction (y up) and how far.
    private func steer(_ p: CGPoint) {
        let r = (Self.size - Self.knobSize) / 2
        var d = CGPoint(x: p.x - bounds.midX, y: p.y - bounds.midY)
        let len = hypot(d.x, d.y)
        if len > r { d = CGPoint(x: d.x / len * r, y: d.y / len * r) }
        knob.center = CGPoint(x: bounds.midX + d.x, y: bounds.midY + d.y)
        let v = CGPoint(x: d.x / r, y: -d.y / r)
        if hypot(v.x - sent.x, v.y - sent.y) >= 0.03 {
            if sent == .zero { BureauHub.log("the touch stick: steering") }
            sent = v
            BureauHub.shared.stick(v.x, v.y)
        }
    }
}

extension DeskControlView: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

/// The button, which knows when its menu shows (a drag then belongs to the menu), and says in the log each step of
/// iOS's menu, to see where it stops if it doesn't come.
final class DeskControlButton: UIButton {
    private(set) var menuShowing = false

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                         configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        let c = super.contextMenuInteraction(interaction, configurationForMenuAtLocation: location)
        BureauHub.log("the desk's button: held, iOS asks for its menu (\(c == nil ? "none given" : "given"))")
        return c
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willDisplayMenuFor configuration: UIContextMenuConfiguration,
                                         animator: (any UIContextMenuInteractionAnimating)?) {
        super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
        menuShowing = true
        BureauHub.log("the desk's button: its menu shows")
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration,
                                         animator: (any UIContextMenuInteractionAnimating)?) {
        super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
        menuShowing = false
    }

    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        if g is UIPanGestureRecognizer, menuShowing { return false }
        return super.gestureRecognizerShouldBegin(g)
    }
}
