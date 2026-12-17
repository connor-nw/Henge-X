// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import QuartzCore

/// A Mac app in a process of its own (experimental): Henge X's second process, PlugIns/HengeMacProcess.appex, started
/// the way the JIT helper is (JITBuiltIn.swift). One per app: a Mac app opened this way leaves Henge X free to open
/// another, and iOS gives the process as much memory and address space as Henge X has.
///
/// Henge X's JIT helper attaches to the process and grants it executable memory; the process runs the app with the same
/// code an app opened inside Henge X runs with (HengeMacProcess.m), and puts the Mac's screen in a Core Animation
/// context of its own, which Henge X shows with a CALayerHost (MacScreenUIView, HostedContextView). Both verified on an
/// iPhone Duo on 2026-12-14 (Settings > Mac Apps > Test a separate process).
///
/// The process connects back to a loopback port Henge X listens on (passed in the request with the app): a control
/// connection, first line "hello <pid>", then "context <id>", "status <text>", "jit ok" or "jit failed" and "log <text>";
/// and one that is its stderr, first line "stderr". Both go to Henge X's log (category "mac-process"). Henge X sends the
/// input on the control connection; closing it ends the process.
@MainActor
final class MacProcess: ObservableObject {
    static let extensionFile = "HengeMacProcess.appex"

    @Published private(set) var status = ""
    @Published private(set) var contextID: UInt32 = 0
    @Published private(set) var running = false
    /// The window test: the process's own view controller, hosted here, once iOS gives it.
    @Published private(set) var remote: UIViewController?
    /// The app's windows on its screen, as the process last reported them ("windows" lines; the Mac's points, origin at
    /// the bottom left), back to front: where a click is for this app, and which windows Henge X's desktop gives a
    /// title bar (`titled`: the app's own windows, not its menus, tooltips or bubbles).
    private(set) var windows: [MacProcessWindow] = []
    /// The context arrived or the process ended: what shows it redraws.
    var onChange: (() -> Void)?
    /// The game's text box with focus, in fractions of the game (origin bottom left), or nil when none has it.
    var onKeyboard: ((CGRect?) -> Void)?

    private let appPath: String?
    private let screen: CGSize
    private let scale: CGFloat
    /// The extension to start (PlugIns/), and what its request carries besides the port and the screen.
    private let extensionFile: String
    private let extra: [String: Any]
    /// As a view controller of the process's own (the window test), not a request.
    private let asView: Bool
    /// The Settings test: a panel, and JIT.
    private var isTest: Bool { appPath == nil && extra.isEmpty }
    private var listener: Int32 = -1
    private var control: Int32 = -1
    private var found: AnyObject?   // the NSExtension, kept for the request's life
    private var pid: Int32 = 0
    private let output = DispatchQueue(label: "henge.mac-process.input")

    /// `appPath` nil and nothing `extra`: the test (a panel, and JIT).
    init(appPath: String?, screen: CGSize = .zero, scale: CGFloat = 1,
         extensionFile: String = MacProcess.extensionFile, extra: [String: Any] = [:], asView: Bool = false) {
        // The Mac process is always asked for its view: a process with a view on screen is in the foreground, and only
        // there may it play sound (HengeMacProcess.m). Henge X shows that view, a point in size, with
        // MacProcessPresence or the desktop.
        self.asView = asView || extensionFile == MacProcess.extensionFile
        self.appPath = appPath
        self.screen = screen
        self.scale = scale
        self.extensionFile = extensionFile
        self.extra = extra
    }

    nonisolated static func log(_ message: String) { HengeLog.log("mac-process", message) }

    func start() {
        guard !running else { return }
        contextID = 0
        guard let url = Bundle.main.builtInPlugInsURL?.appendingPathComponent(extensionFile),
              let identifier = Bundle(url: url)?.bundleIdentifier else {
            fail("This installation has no Mac process extension. Reinstall Henge X and keep its app extensions.")
            return
        }
        guard let port = listen() else {
            fail("Henge X could not open a loopback port for the app's process.")
            return
        }
        if NSClassFromString("NSExtension") == nil {
            dlopen("/System/Library/Frameworks/ExtensionFoundation.framework/ExtensionFoundation", RTLD_NOW)
        }
        guard let extensionClass = NSClassFromString("NSExtension") else {
            fail("iOS did not provide the extension API.")
            return
        }
        let factory = unsafeBitCast(extensionClass as AnyObject, to: NSExtensionClassShim.self)
        let ext: AnyObject
        do { ext = try factory.extension(withIdentifier: identifier) } catch {
            fail("The Mac process extension (\(identifier)) was not found: \(error.localizedDescription)")
            return
        }
        found = ext
        running = true
        status = "Starting the app's process…"
        Self.log("starting \(identifier) for \(appPath ?? (isTest ? "the test" : extensionFile)), loopback port \(port)")
        let shim = unsafeBitCast(ext, to: NSExtensionShim.self)
        shim.setRequestCancellationBlock { [weak self] _, error in
            let why = "cancelled: \(error?.localizedDescription ?? "no reason given")"
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.ended(why) } }
        }
        shim.setRequestInterruptionBlock { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.ended("interrupted") } }
        }
        var request: [String: Any] = extra
        request["port"] = Int(port)
        if screen != .zero {
            request["width"] = Double(screen.width)
            request["height"] = Double(screen.height)
            request["scale"] = Double(scale)
        }
        if let appPath {
            request["app"] = appPath
            request["jitMB"] = JITBootstrap.jitBytes >> 20
        }
        let item = NSExtensionItem()
        item.userInfo = ["henge-mac-process": request]
        if asView {
            guard (ext as? NSObject)?.responds(to: NSSelectorFromString("instantiateViewControllerWithInputItems:connectionHandler:")) == true else {
                fail("This iOS can't show an extension's own view controller.")
                return
            }
            guard let hostClass = Self.ensureHostClass() else {
                fail("Henge X has no host view controller class for this kind of extension.")
                return
            }
            Self.log("own window: host class \(hostClass)")
            status = "Asking iOS for the process's own window…"
            shim.instantiateViewController(withInputItems: [item]) { [weak self] uuid, controller, error in
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    guard let self else { return }
                    guard let uuid, let controller else {
                        self.fail("iOS gave no window for the process: \(error?.localizedDescription ?? "no reason given")")
                        return
                    }
                    self.pid = shim.pid(forRequestIdentifier: uuid)
                    Self.log("own window: pid \(self.pid), hosted as \(type(of: controller))")
                    self.status = ""
                    self.remote = controller
                    self.onChange?()
                    // The Mac process waits for JIT from the start (the WoW process asks for it after the sign-in).
                    if self.extensionFile == MacProcess.extensionFile {
                        self.status = "Turning on JIT for the app's process…"
                        self.enableJIT(for: self.pid)
                    }
                } }
            }
            return
        }
        shim.beginExtensionRequest(withInputItems: [item]) { [weak self] uuid in
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let self else { return }
                guard let uuid else {
                    self.fail("The app's process did not start.")
                    return
                }
                self.pid = shim.pid(forRequestIdentifier: uuid)
                Self.log("the process is pid \(self.pid)")
                self.status = "Turning on JIT for the app's process…"
                self.enableJIT(for: self.pid)
            } }
        }
    }

    func stop() {
        guard running else { return }
        Self.log("stopping process \(pid)")
        closeSockets()
        if let found, pid > 0 {
            let shim = unsafeBitCast(found, to: NSExtensionShim.self)
            let pid = self.pid
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                if Darwin.kill(pid, 0) == 0 { shim.kill(SIGKILL) }
            }
        }
        ended("stopped")
    }

    /// A picture of the app's screen, written by the process to a PNG at `path` (the desktop's screenshot for Claude);
    /// `done` says whether it came, within 4 s.
    private var snapshotWaiters: [String: (Bool) -> Void] = [:]
    func snapshot(to path: String, done: @escaping (Bool) -> Void) {
        guard running, control >= 0 else { done(false); return }
        snapshotWaiters[path] = done
        send("snapshot \(path)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            MainActor.assumeIsolated { self?.snapshotWaiters.removeValue(forKey: path)?(false) }
        }
    }

    /// A window moved by Henge X (its title bar), shown there at once, before the process reports where it went.
    func moveWindow(_ index: Int, to origin: CGPoint) {
        guard index >= 0, index < windows.count else { return }
        windows[index].frame.origin = origin
        send("winorigin \(index) \(origin.x) \(origin.y)")
    }

    /// A window given a new frame by Henge X (resized, or full screen: `free`, past the edges the app otherwise keeps
    /// clear of), shown there at once; `send` false only keeps it here (while a resize goes on, a few sizes a second).
    func setWindowFrame(_ index: Int, _ frame: CGRect, free: Bool, send now: Bool) {
        guard index >= 0, index < windows.count else { return }
        windows[index].frame = frame
        guard now else { return }
        send("winframe \(index) \(frame.minX) \(frame.minY) \(frame.width) \(frame.height) \(free ? 1 : 0)")
    }

    /// One line of input to the process (see the type's description).
    func send(_ line: String) {
        let fd = control
        guard fd >= 0 else { return }
        let data = Array((line + "\n").utf8)
        output.async {
            var off = 0
            while off < data.count {
                let n = data[off...].withUnsafeBufferPointer { Darwin.write(fd, $0.baseAddress, $0.count) }
                if n <= 0 { break }
                off += n
            }
        }
    }

    /// The host's side of the extension point's view controller: iOS names it in the extension point
    /// (com.apple.ar.viewer: ARViewerRemoteViewController) and the host must have the class, or UIKit throws and the
    /// host ends (2026-12-14, 20:11). It is AR Quick Look's, in a system framework that Henge X doesn't load by
    /// itself; if none of those has it, a remote view controller of that name made here does (UIKit's
    /// _UIRemoteViewController, with no interface of its own). Where it came from, or nil.
    private static func ensureHostClass() -> String? {
        let name = "ARViewerRemoteViewController"
        func origin(_ c: AnyClass) -> String { class_getImageName(c).map { String(cString: $0) } ?? "?" }
        if let c = NSClassFromString(name) { return "\(name), already loaded (\(origin(c)))" }
        for path in ["/System/Library/PrivateFrameworks/AssetViewer.framework/AssetViewer",
                     "/System/Library/Frameworks/QuickLook.framework/QuickLook",
                     "/System/Library/PrivateFrameworks/QuickLookSupport.framework/QuickLookSupport",
                     "/System/Library/Frameworks/ARKit.framework/ARKit",
                     "/System/Library/PrivateFrameworks/ARKitUI.framework/ARKitUI",
                     "/System/Library/Frameworks/RealityKit.framework/RealityKit"] {
            guard dlopen(path, RTLD_NOW) != nil else { continue }
            if let c = NSClassFromString(name) { return "\(name) from \(origin(c))" }
        }
        guard let base = NSClassFromString("_UIRemoteViewController"),
              let made = objc_allocateClassPair(base, name, 0) else { return nil }
        objc_registerClassPair(made)
        return "\(name), made here (a _UIRemoteViewController)"
    }

    private func enableJIT(for pid: Int32) {
        guard let pairing = try? JITPairingFileStore.data(), let script = JITBootstrap.scriptBase64 else {
            Self.log("JIT: no pairing file or JIT script")
            status = "No pairing file: JIT can't be turned on for the app's process."
            return
        }
        RemotePairingPortDiscovery.resolve { port in
            HengeBuiltInJIT.send(
                .enable(targetPID: pid, pairingData: pairing, scriptBase64: script, rsdPort: port),
                started: { Self.log("JIT: helper started for pid \(pid)") },
                completion: { [weak self] result in
                    switch result {
                    case .success(let response):
                        Self.log("JIT: helper finished for pid \(pid): \(response.message)")
                    case .failure(let error):
                        Self.log("JIT: helper failed for pid \(pid): \(error.localizedDescription)")
                        self?.status = "The JIT helper failed: \(error.localizedDescription)"
                    }
                })
        }
    }

    private func received(_ line: String) {
        let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard let command = parts.first else { return }
        let rest = parts.count > 1 ? parts[1] : ""
        switch command {
        case "log":
            Self.log(rest)
        case "hello":
            Self.log("connected: pid \(rest)")
        case "context":
            contextID = UInt32(rest) ?? 0
            Self.log(contextID == 0 ? "the process made no display context" : "showing the process's context \(contextID)")
            onChange?()
        case "status":
            status = rest
        case "snapshot":
            let ok = rest.hasPrefix("1 ")
            snapshotWaiters.removeValue(forKey: String(rest.dropFirst(2)))?(ok)
        case "windows":
            let n = rest.split(separator: " ").compactMap { Double($0) }
            windows = stride(from: 0, to: n.count - 4, by: 5).map {
                MacProcessWindow(frame: CGRect(x: n[$0], y: n[$0 + 1], width: n[$0 + 2], height: n[$0 + 3]), titled: n[$0 + 4] != 0)
            }
            onChange?()
        case "keyboard":
            // One of the game's text boxes gained focus (its place, in fractions of the game, origin bottom left) or
            // lost it: the desk's keyboard types for the game (World of Warcraft's SPKeyboard addon).
            let n = rest.split(separator: " ").compactMap { Double($0) }
            if n.first == 1, n.count >= 5 {
                onKeyboard?(CGRect(x: n[1], y: n[2], width: n[3], height: n[4]))
            } else {
                onKeyboard?(nil)
            }
        case "jit-request":
            // The process asks once nothing more waits on the person (the WoW process: after the sign-in).
            Self.log("JIT: the process asks for it")
            enableJIT(for: pid)
        case "jit":
            if isTest { status = rest == "ok" ? "Code written by the separate process runs." : "JIT failed in the separate process." }
            Self.log("JIT in the separate process: \(rest)")
        default:
            Self.log("unknown line: \(line)")
        }
    }

    private func fail(_ message: String) {
        Self.log(message)
        status = message
        closeSockets()
        running = false
        found = nil
    }

    private func ended(_ why: String) {
        guard running else { return }
        Self.log("the process ended (\(why))")
        closeSockets()
        running = false
        found = nil
        pid = 0
        contextID = 0
        if !status.hasPrefix("Code written") { status = "The app's process ended (\(why))." }
        onChange?()
    }

    private func closeSockets() {
        if control >= 0 { shutdown(control, SHUT_RDWR); close(control); control = -1 }
        if listener >= 0 { shutdown(listener, SHUT_RDWR); close(listener); listener = -1 }
    }

    /// Listens on 127.0.0.1 (a port iOS picks) for the process's two connections, and reads each.
    private func listen() -> UInt16? {
        let s = socket(AF_INET, SOCK_STREAM, 0)
        guard s >= 0 else { return nil }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { a in
                bind(s, a, len) == 0 && Darwin.listen(s, 2) == 0 && getsockname(s, a, &len) == 0
            }
        }
        guard ok else { close(s); return nil }
        listener = s
        let port = UInt16(bigEndian: addr.sin_port)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            for _ in 0..<2 {
                let c = accept(s, nil, nil)
                guard c >= 0 else { return }
                var yes: Int32 = 1
                setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
                Thread.detachNewThread { [weak self] in MacProcess.read(c, process: self) }
            }
        }
        return port
    }

    /// One connection's lines: the control connection's go to `received`, the stderr one's to the log.
    nonisolated private static func read(_ fd: Int32, process: MacProcess?) {
        var role: String?
        var pending = Data()
        var buffer = [UInt8](repeating: 0, count: 16384)
        while true {
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n <= 0 { break }
            pending.append(buffer, count: n)
            while let nl = pending.firstIndex(of: 0x0A) {
                let line = String(decoding: pending[pending.startIndex..<nl], as: UTF8.self)
                pending.removeSubrange(pending.startIndex...nl)
                if role == nil {
                    role = line == "stderr" ? "stderr" : "control"
                    if role == "control" {
                        DispatchQueue.main.async { [weak process] in MainActor.assumeIsolated { process?.control = fd } }
                    } else { continue }
                }
                if role == "stderr" {
                    log(line)
                } else {
                    DispatchQueue.main.async { [weak process] in MainActor.assumeIsolated { process?.received(line) } }
                }
            }
        }
        if role == "stderr" {
            close(fd)
        } else {
            DispatchQueue.main.async { [weak process] in MainActor.assumeIsolated { process?.ended("connection closed") } }
        }
    }

    /// The app's bundle where the process can read it: the app group's container, which Henge X and its extensions
    /// share (sideloaders give an app and its extensions one group, group.<the app's identifier>), else where it is.
    /// The copy is a clone (APFS), made again when the app changed. Off the main thread.
    nonisolated static func reachablePath(for app: URL) -> String {
        guard let id = Bundle.main.bundleIdentifier,
              let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group." + id) else {
            log("no app group container: the process gets the app where it is")
            return app.path
        }
        let fm = FileManager.default
        let folder = group.appendingPathComponent("Mac Apps", isDirectory: true)
        let copy = folder.appendingPathComponent(app.lastPathComponent)
        func modified(_ u: URL) -> Date? { (try? fm.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date }
        if let have = modified(copy), let source = modified(app), have >= source { return copy.path }
        let t = Date()
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try? fm.removeItem(at: copy)
        do {
            try fm.copyItem(at: app, to: copy)
            log("copied \(app.lastPathComponent) to the app group's container in \(Int(Date().timeIntervalSince(t) * 1000)) ms")
            return copy.path
        } catch {
            log("could not copy \(app.lastPathComponent) to the app group's container: \(error.localizedDescription)")
            return app.path
        }
    }
}

/// A window of a Mac app in its own process, as the process reports it.
struct MacProcessWindow {
    var frame: CGRect
    var titled: Bool
}

/// A Mac app's process's own view, shown as a clear point in a corner: it keeps the process in the foreground, where it
/// may play sound (HengeMacProcess.m). What the app draws comes through its Core Animation context.
struct MacProcessPresence: View {
    @ObservedObject var process: MacProcess
    var body: some View {
        if let remote = process.remote {
            RemotePresenceView(controller: remote).frame(width: 2, height: 2).allowsHitTesting(false)
        }
    }
}

private struct RemotePresenceView: UIViewControllerRepresentable {
    let controller: UIViewController
    func makeUIViewController(context: Context) -> UIViewController {
        let box = UIViewController()
        box.view.backgroundColor = .clear
        box.view.isUserInteractionEnabled = false
        box.addChild(controller)
        controller.view.frame = box.view.bounds
        controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        box.view.addSubview(controller.view)
        controller.didMove(toParent: box)
        return box
    }
    func updateUIViewController(_ box: UIViewController, context: Context) {}
}

/// Another process's Core Animation context, shown here (CALayerHost, private): what the separate process draws.
struct HostedContextView: UIViewRepresentable {
    let contextID: UInt32

    final class HostView: UIView {
        private var host: CALayer?
        private var shown: UInt32 = 0

        func show(_ id: UInt32) {
            guard id != shown else { return }
            host?.removeFromSuperlayer()
            host = nil
            shown = id
            guard id != 0, let h = MacProcessDisplay.host(id) else { return }
            h.frame = bounds
            layer.addSublayer(h)
            host = h
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            host?.frame = bounds
        }
    }

    func makeUIView(context: Context) -> HostView {
        let v = HostView()
        v.backgroundColor = .clear
        v.clipsToBounds = true
        return v
    }

    func updateUIView(_ view: HostView, context: Context) { view.show(contextID) }
}

enum MacProcessDisplay {
    @MainActor private static var logged: UInt32 = 0
    /// A layer showing another process's context (CALayerHost), nil if this iOS has none.
    @MainActor static func host(_ contextID: UInt32) -> CALayer? {
        guard let hostClass = NSClassFromString("CALayerHost") as? CALayer.Type else {
            MacProcess.log("display: this iOS has no CALayerHost")
            return nil
        }
        let h = hostClass.init()
        h.setValue(NSNumber(value: contextID), forKey: "contextId")
        h.anchorPoint = .zero
        // Touches on the hosted context stay Henge X's (the process's own context also says it ignores hit tests).
        let allows = NSSelectorFromString("setAllowsHitTesting:")
        if h.responds(to: allows) { h.setValue(false, forKey: "allowsHitTesting") }
        if logged != contextID {
            logged = contextID
            MacProcess.log("display: hosting context \(contextID)\(h.responds(to: allows) ? ", hit testing off" : ", no allowsHitTesting")")
        }
        return h
    }
}

/// A view controller of another process (UIKit's remote view controller), as a child that fills this view.
struct RemoteControllerView: UIViewControllerRepresentable {
    let controller: UIViewController

    func makeUIViewController(context: Context) -> UIViewController {
        let box = UIViewController()
        box.view.backgroundColor = .black
        box.addChild(controller)
        controller.view.frame = box.view.bounds
        controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        box.view.addSubview(controller.view)
        controller.didMove(toParent: box)
        return box
    }

    func updateUIViewController(_ box: UIViewController, context: Context) {}
}

/// Settings > Mac Apps > Test a separate process: a process with a panel, and JIT.
struct MacProcessTestView: View {
    @StateObject private var test = MacProcess(appPath: nil)
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Text("Henge X starts a second process, turns on JIT in it, and shows what it draws below. If a blue panel appears that says \"JIT: works\", a Mac app can run in a process of its own.")
                    .font(.footnote).foregroundStyle(.secondary)
                HostedContextView(contextID: test.contextID)
                    .frame(width: 480, height: 270)
                    .overlay(alignment: .topLeading) { MacProcessPresence(process: test) }
                    .background(RoundedRectangle(cornerRadius: 16).strokeBorder(.secondary, style: StrokeStyle(lineWidth: 1, dash: [6])))
                Text(test.status).font(.callout)
                HStack {
                    Button("Start") { test.start() }.disabled(test.running)
                    Button("Stop", role: .destructive) { test.stop() }.disabled(!test.running)
                }
                .buttonStyle(.bordered)
                Spacer()
            }
            .padding()
            .navigationTitle("Separate Process")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { test.stop(); dismiss() } } }
            .onAppear { test.start() }
        }
    }
}
