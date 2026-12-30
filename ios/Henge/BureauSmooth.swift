// How smooth the desk really is on its display: when each picture was shown, from the display itself.
import Metal
import QuartzCore
import UIKit

/// A display link counts the pictures the app was asked for, not those that were shown: when iOS's compositor is late
/// (a 4K desk with glass, shadows and pages), the app still ticks at 60 Hz. So a tiny Metal layer is shown with the
/// desk, and each of its pictures says when it reached the screen (MTLDrawable.presentedTime). While it runs the pointer
/// goes round, unless the desk is to be measured still. Run from the desk's remote (POST /smooth), never on its own.
@MainActor
final class BureauSmooth: NSObject {
    static let shared = BureauSmooth()
    private(set) var last: [String: Any] = [:]
    private var link: CADisplayLink?
    /// Two, in turn: with one and its three drawables, pictures that take three frames to be shown would cap the count
    /// themselves (2 in flight gave exactly 40 a second, 2026-12-29).
    private var layers: [CAMetalLayer] = []
    private var commands: MTLCommandQueue?
    private var ticks: [CFTimeInterval] = []
    private var tickCost: [Double] = []
    private var until: CFTimeInterval = 0
    private var began: CFTimeInterval = 0
    private var moving = true, mouse = false
    /// Where the pointer was at each frame.
    private var places: [CGPoint] = []
    private var home = CGPoint.zero
    private var off: Set<String> = []
    private let box = Shown()
    private let queue = DispatchQueue(label: "henge.desk.smooth", qos: .userInteractive)

    /// Filled from Metal's threads.
    private final class Shown: @unchecked Sendable {
        private let lock = NSLock()
        private var times: [CFTimeInterval] = [], waits: [Double] = [], pending = 0, dropped = 0, skipped = 0
        func reset() { lock.lock(); times = []; waits = []; pending = 0; dropped = 0; skipped = 0; lock.unlock() }
        func start() -> Bool {
            lock.lock(); defer { lock.unlock() }
            guard pending < 6 else { skipped += 1; return false }
            pending += 1
            return true
        }
        func cancel() { lock.lock(); pending -= 1; lock.unlock() }
        func shown(_ t: CFTimeInterval, asked: CFTimeInterval) {
            lock.lock(); defer { lock.unlock() }
            pending -= 1
            if t > 0 { times.append(t); waits.append((t - asked) * 1000) } else { dropped += 1 }
        }
        /// When pictures were shown (two at the same moment count once), how long each waited, dropped, not asked.
        var all: ([CFTimeInterval], [Double], Int, Int) {
            lock.lock(); defer { lock.unlock() }
            var once: [CFTimeInterval] = []
            for t in times.sorted() where once.last.map({ t - $0 > 0.002 }) ?? true { once.append(t) }
            return (once, waits.sorted(), dropped, skipped)
        }
    }

    /// `off`: what the desk leaves out meanwhile (glass, shadows, windows, wallpaper), to find what costs.
    /// `mouse`: the pointer moved as a Bluetooth mouse moves it, by its packets, rather than set at each frame.
    func run(seconds: Double, moving: Bool, off: Set<String>, mouse: Bool = false) -> Bool {
        let hub = BureauHub.shared
        guard link == nil, let view = hub.view, let window = view.window, let screen = window.windowScene?.screen,
              let device = MTLCreateSystemDefaultDevice(), let commands = device.makeCommandQueue() else { return false }
        layers = (0..<2).map { i in
            let l = CAMetalLayer()
            l.device = device
            l.pixelFormat = .bgra8Unorm
            l.framebufferOnly = true
            l.frame = CGRect(x: 8 * i, y: 0, width: 8, height: 8)
            l.drawableSize = CGSize(width: 8, height: 8)
            l.zPosition = 100_001
            window.layer.addSublayer(l)
            return l
        }
        self.commands = commands
        self.moving = moving && !mouse
        self.mouse = mouse
        places = []
        self.off = off
        home = hub.cursor
        ticks = []
        tickCost = []
        box.reset()
        view.leaveOut(off)
        began = CACurrentMediaTime()
        until = began + min(max(seconds, 1), 20)
        guard let d = screen.displayLink(withTarget: self, selector: #selector(tick(_:))) else {
            finish()
            return false
        }
        let rate = Float(screen.maximumFramesPerSecond)
        d.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
        d.add(to: .main, forMode: .common)
        link = d
        if mouse { play(until: until, radius: 330) }
        return true
    }

    /// A circle at an even speed, told as the ROG Keris II Ace told its movements (2026-12-29): packets 8.4 ms apart
    /// (median), 13.1 at 90%, 15 at 98%, two movements in two packets out of three.
    private func play(until end: CFTimeInterval, radius: Double) {
        let gaps: [(Double, Double)] = [(0, 2.5), (0.1, 4.5), (0.5, 8.4), (0.9, 13.1), (0.98, 15), (1, 17)]
        DispatchQueue.global(qos: .userInteractive).async {
            let start = CACurrentMediaTime()
            var last = CGPoint(x: radius, y: 0)
            while CACurrentMediaTime() < end {
                let u = Double.random(in: 0..<1), i = gaps.lastIndex { $0.0 <= u } ?? 0, a = gaps[i], b = gaps[min(i + 1, gaps.count - 1)]
                Thread.sleep(forTimeInterval: (a.1 + (b.1 - a.1) * (u - a.0) / max(b.0 - a.0, 0.001)) / 1000)
                let turn = (CACurrentMediaTime() - start) * .pi
                let p = CGPoint(x: cos(turn) * radius, y: sin(turn) * radius)
                let dx = Double(p.x - last.x), dy = Double(p.y - last.y), parts = Double.random(in: 0..<1) < 0.67 ? 2 : 1
                last = p
                for _ in 0..<parts {
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { MacScreenHub.shared.view?.playMouse(dx / Double(parts), dy / Double(parts)) }
                    }
                }
            }
        }
    }

    @objc private func tick(_ d: CADisplayLink) {
        let now = CACurrentMediaTime()
        guard now < until else { finish(); return }
        ticks.append(d.timestamp)
        let hub = BureauHub.shared
        places.append(hub.cursor)
        if moving {
            let a = (now - began) * 2 * .pi / 2 // one turn in 2 s
            hub.pointer(at: CGPoint(x: hub.size.width / 2 + cos(a) * hub.size.width * 0.3, y: hub.size.height / 2 + sin(a) * hub.size.height * 0.3))
            tickCost.append((CACurrentMediaTime() - now) * 1000)
        }
        guard let commands, layers.count == 2, box.start() else { return }
        let shade = Double(ticks.count % 2) * 0.2
        let box = self.box
        nonisolated(unsafe) let target = layers[ticks.count % 2]
        nonisolated(unsafe) let line = commands
        queue.async {
            guard let drawable = target.nextDrawable(), let buffer = line.makeCommandBuffer() else { box.cancel(); return }
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = drawable.texture
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            pass.colorAttachments[0].clearColor = MTLClearColor(red: shade, green: shade, blue: shade, alpha: 1)
            guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { box.cancel(); return }
            encoder.endEncoding()
            drawable.addPresentedHandler { box.shown($0.presentedTime, asked: now) }
            buffer.present(drawable)
            buffer.commit()
        }
    }

    private func finish() {
        link?.invalidate()
        link = nil
        layers.forEach { $0.removeFromSuperlayer() }
        layers = []
        let hub = BureauHub.shared
        hub.view?.leaveOut([])
        if moving { hub.pointer(at: home) }
        let (shown, waits, dropped, skipped) = box.all
        func gaps(_ t: [CFTimeInterval]) -> [Double] { zip(t.dropFirst(), t).map { ($0 - $1) * 1000 }.sorted() }
        func rate(_ t: [CFTimeInterval]) -> Double {
            guard t.count > 1, let a = t.first, let b = t.last, b > a else { return 0 }
            return (Double(t.count - 1) / (b - a) * 10).rounded() / 10
        }
        func at(_ g: [Double], _ q: Double) -> Double { g.isEmpty ? 0 : (g[min(Int(Double(g.count) * q), g.count - 1)] * 10).rounded() / 10 }
        let g = gaps(shown), t = gaps(ticks), info = ProcessInfo.processInfo
        // How even the pointer's steps are, from frame to frame (the first and last left out).
        let steps = zip(places.dropFirst(16).dropLast(4), places.dropFirst(15)).map { hypot($0.x - $1.x, $0.y - $1.y) }
        let mean = steps.reduce(0, +) / CGFloat(max(steps.count, 1))
        let uneven = mean > 0 ? sqrt(steps.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / CGFloat(steps.count)) / mean * 100 : 0
        last = ["steps uneven %": (Double(uneven) * 10).rounded() / 10, "mouse": mouse, "paced": MacScreenUIView.pacing, "shown per second": rate(shown), "asked per second": rate(ticks), "dropped": dropped, "not asked": skipped,
                "wait ms": ["median": at(waits, 0.5), "95%": at(waits, 0.95), "longest": waits.last ?? 0],
                "gap ms": ["median": at(g, 0.5), "95%": at(g, 0.95), "longest": g.last ?? 0],
                "app gap ms": ["median": at(t, 0.5), "95%": at(t, 0.95), "longest": t.last ?? 0],
                "move ms": ["median": at(tickCost.sorted(), 0.5), "longest": tickCost.max() ?? 0],
                "moving": moving, "left out": off.sorted(), "heat": info.thermalState.rawValue, "low power": info.isLowPowerModeEnabled]
        BureauHub.log("smooth: \(rate(shown)) pictures/s shown, \(rate(ticks)) asked; gaps \(at(g, 0.5)) ms median, \(at(g, 0.95)) ms at 95%; shown \(at(waits, 0.5)) ms after; "
                      + "pointer steps \(String(format: "%.1f", Double(uneven)))% uneven\(mouse ? ", as a mouse" : "")\(MacScreenUIView.pacing ? "" : ", not paced"); "
                      + "left out: \(off.isEmpty ? "nothing" : off.sorted().joined(separator: ", ")); heat \(info.thermalState.rawValue), low power \(info.isLowPowerModeEnabled)")
    }
}
