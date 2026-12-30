// A mouse's movement, one even step per frame of the display.
import QuartzCore
import UIKit

/// A Bluetooth mouse speaks about 110 times a second (gaps of 8.4 ms, up to 15; measured 2026-12-29 on a ROG Keris II
/// Ace), the external display shows 60 pictures: one frame got one packet and the next two, so the pointer went by
/// uneven steps (28% off their mean) and looked like fewer pictures than were shown. Here the movement is read once a
/// frame, 5 ms in the past, between the two packets around that moment, or carried on for at most 8 ms after the last
/// one: even steps (1%), and no later on average than before. The same way Android resamples touches.
@MainActor
final class MousePace: NSObject {
    let screen: UIScreen
    private let move: (Double, Double) -> Void
    private var link: CADisplayLink?
    /// Where the mouse has gone in all, at each of its last packets.
    private var path: [(t: CFTimeInterval, x: Double, y: Double)] = []
    private var given = (x: 0.0, y: 0.0)
    private static let late = 0.005, ahead = 0.008

    init(screen: UIScreen, move: @escaping (Double, Double) -> Void) {
        self.screen = screen
        self.move = move
        super.init()
        link = screen.displayLink(withTarget: self, selector: #selector(tick))
        let rate = Float(max(screen.maximumFramesPerSecond, 60))
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: rate, preferred: rate)
        link?.isPaused = true
        link?.add(to: .main, forMode: .common)
    }

    func stop() {
        settle()
        link?.invalidate()
        link = nil
    }

    func add(_ dx: Double, _ dy: Double, at t: CFTimeInterval) {
        guard let link else { return }
        let last = path.last ?? (t: t, x: given.x, y: given.y)
        // Movements of one packet come together: one place.
        if let l = path.last, t - l.t < 0.0015 {
            path[path.count - 1] = (t: l.t, x: l.x + dx, y: l.y + dy)
        } else {
            // After a rest, the mouse was still until about one packet ago.
            if path.isEmpty || t - last.t > 0.03 { path = [(t: t - 0.008, x: last.x, y: last.y)] }
            path.append((t: t, x: last.x + dx, y: last.y + dy))
        }
        if path.count > 12 { path.removeFirst(path.count - 12) }
        link.isPaused = false
    }

    /// All the movement so far, at once.
    func settle() {
        guard let l = path.last else { return }
        give(l.x, l.y)
    }

    @objc private func tick() {
        let now = CACurrentMediaTime()
        guard let l = path.last else { link?.isPaused = true; return }
        if now - l.t > 0.03 { // the mouse stopped: exactly where it is
            give(l.x, l.y)
            path = []
            given = (0, 0)
            link?.isPaused = true
            return
        }
        let at = now - Self.late
        guard path.count > 1 else { give(l.x, l.y); return }
        if at >= l.t {
            let b = path[path.count - 2], span = max(l.t - b.t, 0.004)
            // No further than what the last packet brought.
            let f = min(min(at - l.t, Self.ahead) / span, 1)
            give(l.x + (l.x - b.x) * f, l.y + (l.y - b.y) * f)
        } else {
            var i = path.count - 1
            while i > 1, path[i - 1].t > at { i -= 1 }
            let a = path[i - 1], b = path[i], f = min(max((at - a.t) / max(b.t - a.t, 0.0005), 0), 1)
            give(a.x + (b.x - a.x) * f, a.y + (b.y - a.y) * f)
        }
    }

    private func give(_ x: Double, _ y: Double) {
        let dx = x - given.x, dy = y - given.y
        guard dx != 0 || dy != 0 else { return }
        given = (x, y)
        move(dx, dy)
    }
}
