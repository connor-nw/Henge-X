// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

/// World of Warcraft: its process's own view controller (HengeWoWProcess.appex), which iOS shows here as it shows a
/// share extension's. The game's window is in that process's scene, so the game draws there and Slashplayed's own
/// input (third_party/slashplayed) runs there.
///
/// On the phone, the view controller fills the screen and the touches, the pointer, the keys and the mouse go to it
/// directly (2026-12-14: 6.4 ms from the finger to that process). With an external display on the phone's USB-C, the
/// view controller fills the display instead (iOS gives that display only to a scene accessory, where nothing is
/// touched), at half the display's pixels in points shown at 2x: the game draws at 2x, as on a Mac's Retina screen.
/// The phone is then its trackpad and keyboard (MacScreenView), which Henge X sends to the process as AppKit events
/// (HengeProcessLink: "mouse", "scroll", "key"); a gamepad goes to the process directly.
struct WoWScreen: View {
    let flavor: String
    @Environment(\.dismiss) private var dismiss
    @State private var process: MacProcess?
    @State private var status = "Getting the game ready…"
    @State private var started = false
    /// The game on the external display (decided when it starts), its size there in points.
    @State private var external: CGSize?
    @State private var trackpad = UserDefaults.standard.object(forKey: MacScreenUIView.trackpadKey) as? Bool ?? false

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            if let external {
                // The phone as the trackpad and keyboard of the game on the display.
                MacScreenView(screen: external).ignoresSafeArea()
                if let process { WoWStatus(process: process) }
                HStack(spacing: 10) {
                    Button {
                        trackpad.toggle()
                        MacScreenHub.shared.view?.trackpad = trackpad
                    } label: {
                        Image(systemName: trackpad ? "cursorarrow" : "hand.point.up.left")
                            .font(.system(size: 15, weight: .medium)).foregroundStyle(.white.opacity(0.9))
                            .frame(width: 38, height: 38).background(.black.opacity(0.45), in: Circle())
                    }
                    Button { MacScreenHub.shared.view?.toggleKeyboard() } label: {
                        Image(systemName: "keyboard").font(.system(size: 15, weight: .medium)).foregroundStyle(.white.opacity(0.9))
                            .frame(width: 38, height: 38).background(.black.opacity(0.45), in: Circle())
                    }
                    Button { quit() } label: {
                        Image(systemName: "xmark").font(.system(size: 15, weight: .medium)).foregroundStyle(.white.opacity(0.9))
                            .frame(width: 38, height: 38).background(.black.opacity(0.45), in: Circle())
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(14)
            } else {
                if let process {
                    WoWProcessView(process: process)
                } else if !status.isEmpty {
                    WoWNote(text: status)
                }
                // Quits the game: its process ends. Small, in the corner WoW leaves least used.
                Button { quit() } label: {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
                        .frame(width: 28, height: 28).background(.black.opacity(0.35), in: Circle())
                }
                .padding(.leading, 10).padding(.top, 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .modifier(WoWExternalModifier(process: external != nil ? process : nil))
        .task { await start() }
        .onDisappear { stop() }
    }

    private func quit() {
        stop()
        dismiss()
    }

    private func stop() {
        process?.stop()
        if external != nil {
            MacScreenHub.shared.process = nil
            MacScreenHub.shared.processDrawsCursor = false
        }
    }

    private func start() async {
        guard !started else { return }
        started = true
        // The display's accessory comes a moment after this screen does.
        for _ in 0..<15 where WoWExternal.shared.screen == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
        let display = WoWExternal.shared.screen
        let (home, hasClient) = await Task.detached(priority: .userInitiated) { WoWFiles.prepare() }.value
        guard let home, hasClient else {
            status = home == nil ? "Henge X has no shared folder for the game (no app group)."
                                 : "World of Warcraft isn't in Henge X yet: copy it from the Mac first."
            return
        }
        var extra: [String: Any] = ["flavor": flavor, "home": home.path, "scene": true]
        var size: CGSize?
        if let display {
            let pt = display.bounds.size
            size = CGSize(width: (max(pt.width, pt.height) / 2).rounded(), height: (min(pt.width, pt.height) / 2).rounded())
            extra["scale"] = 2
        }
        let p = MacProcess(appPath: nil, extensionFile: "HengeWoWProcess.appex", extra: extra, asView: true)
        if let size {
            MacScreenHub.shared.process = p
            MacScreenHub.shared.processDrawsCursor = true
            external = size
            MacScreenHub.shared.view?.screen = size
            HengeLog.log("wow", "opening World of Warcraft (\(flavor)) on the external display: \(Int(size.width))x\(Int(size.height)) pt at 2x, the phone as its trackpad")
        } else {
            HengeLog.log("wow", "opening World of Warcraft (\(flavor)) in its process's own window")
        }
        process = p
        p.start()
    }
}

/// The external display, while the game's screen is up: set by the accessory's view once it is on that display.
@MainActor final class WoWExternal {
    static let shared = WoWExternal()
    weak var screen: UIScreen?
}

/// The game's view controller on the external display, at half the display's points scaled 2x.
private struct WoWExternalModifier: ViewModifier {
    let process: MacProcess?

    @ViewBuilder
    func body(content: Content) -> some View {
#if HENGE_SCENE_ACCESSORY
        if #available(iOS 27.0, *) {
            content.sceneAccessory {
                ExternalNonInteractiveAccessory {
                    WoWExternalContent(process: process)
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

private struct WoWExternalContent: View {
    let process: MacProcess?
    var body: some View {
        ZStack {
            WoWExternalMark()
            if let process { WoWExternalRemote(process: process) }
        }
    }
}

private struct WoWExternalRemote: View {
    @ObservedObject var process: MacProcess
    var body: some View {
        if let remote = process.remote {
            ScaledRemoteControllerView(controller: remote, scale: 2)
        }
    }
}

/// Marks the external display as there (WoWExternal), from its accessory.
private struct WoWExternalMark: UIViewRepresentable {
    final class Mark: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let screen = window?.windowScene?.screen {
                WoWExternal.shared.screen = screen
                HengeLog.log("wow", "external display: \(Int(screen.bounds.width))x\(Int(screen.bounds.height)) pt at \(screen.scale)x")
            } else {
                WoWExternal.shared.screen = nil
            }
        }
    }
    func makeUIView(context: Context) -> Mark { Mark() }
    func updateUIView(_ v: Mark, context: Context) {}
}

/// Another process's view controller, at 1/scale of this view's size in points, drawn scale times larger: its scene
/// is that size, and what it draws at that scale fills this view pixel for pixel.
struct ScaledRemoteControllerView: UIViewControllerRepresentable {
    let controller: UIViewController
    let scale: CGFloat

    final class Box: UIViewController {
        var child: UIViewController?
        var scale: CGFloat = 1
        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            guard let v = child?.view else { return }
            let b = view.bounds
            v.transform = .identity
            v.bounds = CGRect(x: 0, y: 0, width: (b.width / scale).rounded(), height: (b.height / scale).rounded())
            v.center = CGPoint(x: b.midX, y: b.midY)
            v.transform = CGAffineTransform(scaleX: scale, y: scale)
        }
    }

    func makeUIViewController(context: Context) -> Box {
        let box = Box()
        box.scale = scale
        box.view.backgroundColor = .black
        box.addChild(controller)
        box.view.addSubview(controller.view)
        controller.didMove(toParent: box)
        box.child = controller
        return box
    }

    func updateUIViewController(_ box: Box, context: Context) {}
}

/// The process's view controller, once iOS gives it, and the process's status while it has one. Observed here: the
/// screen above holds the process without watching it, so a status shown there stayed as it first was (2026-12-14,
/// "Asking iOS for the process's own window…" over the whole game).
private struct WoWProcessView: View {
    @ObservedObject var process: MacProcess
    var body: some View {
        ZStack {
            if let remote = process.remote {
                RemoteControllerView(controller: remote).ignoresSafeArea()
            }
            if !process.status.isEmpty {
                WoWNote(text: process.status)
            }
        }
    }
}

private struct WoWStatus: View {
    @ObservedObject var process: MacProcess
    var body: some View {
        if !process.status.isEmpty { WoWNote(text: process.status) }
    }
}

private struct WoWNote: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 14, weight: .medium)).foregroundStyle(.white.opacity(0.85))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(.black.opacity(0.6), in: Capsule())
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom).padding(.bottom, 24)
            .allowsHitTesting(false)
    }
}
