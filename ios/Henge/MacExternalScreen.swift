import SwiftUI
import UIKit

/// A Mac app on an external display (the desk: a monitor on the phone's USB-C): the app's windows and the Mac's pointer
/// fill the display, and the phone stays the trackpad and the keyboard (MacScreenUIView moves its stage's windows here
/// while a display is attached). The Mac's screen is sized from the display when the app starts (MacAppScreen.start).
final class MacExternalUIView: UIView {
    /// The app's windows, in the Mac's points, origin at the bottom left (as MacScreenUIView's stage).
    let stage = CALayer()
    private let arrow = CAShapeLayer()
    var screen = CGSize(width: 1920, height: 1080) {
        didSet { setNeedsLayout() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        isUserInteractionEnabled = false
        stage.anchorPoint = .zero
        stage.isGeometryFlipped = true
        stage.masksToBounds = true
        stage.backgroundColor = UIColor(white: 0.16, alpha: 1).cgColor
        layer.addSublayer(stage)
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
        arrow.isHidden = true
        stage.addSublayer(arrow)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The whole Mac screen, as large as the display allows, centred.
    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let s = min(bounds.width / max(screen.width, 1), bounds.height / max(screen.height, 1))
        stage.bounds = CGRect(origin: .zero, size: screen)
        stage.transform = CATransform3DMakeScale(s, s, 1)
        stage.position = CGPoint(x: (bounds.width - screen.width * s) / 2, y: (bounds.height - screen.height * s) / 2)
        CATransaction.commit()
    }

    /// A window's origin on the Mac's screen moved to the display's nearest pixel: at 1.5x a whole point can fall
    /// between two pixels, and a window placed there would be resampled (blurred).
    func snapped(_ p: CGPoint) -> CGPoint {
        let s = min(bounds.width / max(screen.width, 1), bounds.height / max(screen.height, 1)) * traitCollection.displayScale
        guard s > 0 else { return p }
        return CGPoint(x: (p.x * s).rounded() / s, y: (p.y * s).rounded() / s)
    }

    /// The pointer at a point of the Mac's screen (points, origin bottom left). The arrow's tip is its anchor, and the
    /// stage is flipped, so the arrow is drawn the right way up by flipping it back.
    func showCursor(_ p: CGPoint) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        arrow.isHidden = false
        arrow.transform = CATransform3DMakeScale(1, -1, 1)
        arrow.position = p
        CATransaction.commit()
    }

    func hideCursor() {
        arrow.isHidden = true
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard let screen = window?.windowScene?.screen else {
            if MacScreenHub.shared.external === self { MacScreenHub.shared.external = nil }
            MacScreenHub.shared.view?.refresh()
            return
        }
        MacExternalUIView.logModes(screen)
        MacExternalUIView.chooseLargestMode(screen)
        MacScreenHub.shared.external = self
        MacScreenHub.shared.view?.externalChanged()
    }

    /// What the display offers the phone, for the log: every mode, the one in use, how iOS scales it.
    static func logModes(_ screen: UIScreen) {
        let modes = screen.availableModes.map { "\(Int($0.size.width))x\(Int($0.size.height))" }.joined(separator: ", ")
        let current = screen.currentMode.map { "\(Int($0.size.width))x\(Int($0.size.height))" } ?? "?"
        HengeLog.log("display", "external display for Mac apps: \(Int(screen.bounds.width))x\(Int(screen.bounds.height)) pt, "
                         + "scale \(screen.scale), native \(Int(screen.nativeBounds.width))x\(Int(screen.nativeBounds.height)) px "
                         + "(native scale \(screen.nativeScale)), mode in use \(current), \(screen.maximumFramesPerSecond) Hz; "
                         + "modes offered: \(modes)")
    }

    /// The display at the largest mode the phone offers it in the display's own shape (an external screen's mode can
    /// be chosen; the phone's own cannot). Other shapes are left out: a Studio Display offers 4096x2160 (wider than
    /// its panel, refused when asked) and 2560x2880 (half of its 5K panel). Logged either way.
    static func chooseLargestMode(_ screen: UIScreen) {
        guard let current = screen.currentMode else { return }
        let shape = screen.preferredMode?.size ?? current.size
        let ratio = shape.width / max(shape.height, 1)
        let same = screen.availableModes.filter { abs($0.size.width / max($0.size.height, 1) - ratio) < 0.01 }
        guard let best = same.max(by: { $0.size.width * $0.size.height < $1.size.width * $1.size.height }) else { return }
        guard current.size != best.size else {
            HengeLog.log("display", "external display already at its largest mode, \(Int(best.size.width))x\(Int(best.size.height))")
            return
        }
        screen.currentMode = best
        let now = screen.currentMode.map { "\(Int($0.size.width))x\(Int($0.size.height))" } ?? "?"
        HengeLog.log("display", "external display mode \(Int(current.size.width))x\(Int(current.size.height)) -> asked "
                         + "\(Int(best.size.width))x\(Int(best.size.height)), now \(now)")
    }

    /// The width in points of the Mac's screen on an external display (Settings > Mac Apps), its "looks like": the
    /// display's full pixels are drawn whatever it is (3840 on a 4K display: 1x; 2560: 1.5x, text at a Mac's size).
    static let widthKey = "henge.mac.externalWidth"
    static let defaultWidth = 3840

    /// The Mac's screen for a display (points, and the scale its windows draw at): the width chosen in Settings, never
    /// more than the display's pixels, drawn at the display's full resolution.
    static func macScreen(for screen: UIScreen) -> (size: CGSize, scale: CGFloat) {
        let px = screen.currentMode?.size ?? screen.nativeBounds.size
        let long = max(px.width, px.height), short = min(px.width, px.height)
        let asked = UserDefaults.standard.object(forKey: widthKey) as? Int ?? defaultWidth
        let scale = max(1, long / CGFloat(max(asked, 640)))
        return (CGSize(width: (long / scale).rounded(), height: (short / scale).rounded()), scale)
    }
}

struct MacExternalScreenView: UIViewRepresentable {
    func makeUIView(context: Context) -> MacExternalUIView { MacExternalUIView() }
    func updateUIView(_ v: MacExternalUIView, context: Context) {}
}

/// Gives a Mac app's screen the external display, when there is one. iOS 27 hands that display only to a scene
/// accessory (as ExternalMacDisplayModifier does for a Mac session); built without the iOS 27 SDK, the app has none.
struct MacExternalScreenModifier: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
#if HENGE_SCENE_ACCESSORY
        if #available(iOS 27.0, *) {
            content.sceneAccessory {
                ExternalNonInteractiveAccessory {
                    MacExternalScreenView()
                        .background(.black)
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
