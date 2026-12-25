import SwiftUI
import AVFAudio

@main
struct HengeApp: App {
    /// Answers for external display scenes before iOS 27 (LegacyExternalDisplay.swift).
    @UIApplicationDelegateAdaptor(HengeAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Order matters: HengeLog takes over stderr, so the engine's and the JIT
        // allocator's first lines land in Documents/henge.log too.
        HengeLog.start()
        HengeLog.log("boot", "address space: \(henge_largest_reservation_gb()) GB can be reserved in one piece")
        EngineTuning.apply()
        HengeLog.logFootprint("app-launch")
        JITBootstrap.noteLaunchState()
        HengeLog.log("app", "increased memory limit: \(Entitlements.increasedMemory ? "yes" : "no"); extended addressing: \(Entitlements.extendedAddressing ? "yes" : "no"); limit \(Entitlements.memoryLimitAtLaunch >> 20) MB")
        // Without the guard, a brk no debugger answers kills the app instead of failing.
        JITBootstrap.installTrapGuard()
        try? AVAudioSession.sharedInstance().setCategory(.playback, options: [.mixWithOthers])
        MacOSCleanup.run()
        // The display question: does this iOS have Apple's paravirtualized graphics at all?
        for path in ["/System/Library/Frameworks/ParavirtualizedGraphics.framework/ParavirtualizedGraphics",
                     "/System/Library/PrivateFrameworks/ParavirtualizedGraphics.framework/ParavirtualizedGraphics"] {
            HengeLog.log("app", "\(path): \(dlopen(path, RTLD_LAZY) != nil ? "present" : "absent")")
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .onContinueUserActivity(BureauPasswords.activity) { BureauPasswords.shared.receive($0) }
                .onOpenURL { url in HengeLog.log("app", "opened with \(url.absoluteString)") } // henge:// back from LocalDevVPN
        }
    }
}

/// Henge X opens on its desk (Bureau.swift), on the phone or on an external display: Files, Helium, World of Warcraft
/// and the Mac apps brought in, each in a process of its own. Since 2026-12-17 there is no macOS to install or start,
/// so no tabs: the desk's gear button opens Settings (JIT, Mac apps, the log).
struct RootView: View {
    /// The tabs Henge X had while it ran macOS; HomeView still names them until the macOS screens leave the sources.
    enum Tab: Hashable { case macs, install, settings }

    var body: some View {
        BureauScreen()
            .background(WindowStyle(style: .dark))
            .onOpenURL { url in if url.host == "desk" { HengeLog.log("desk", "henge://desk: the desk is already up") } }
            .task {
                // The Dock lists the Mac apps brought in: read them before the desk comes up.
                MacAppsStore.shared.reload()
                let args = ProcessInfo.processInfo.arguments
                HengeLog.log("app", "launch arguments: \(args.dropFirst().joined(separator: " "))")
            }
    }
}

extension View {
    /// Husk's screens are written against an iOS 15 shim; Henge needs iOS 17, so this is the real thing.
    func hengeDestination<D: Hashable, C: View>(for data: D.Type, @ViewBuilder destination: @escaping (D) -> C) -> some View {
        navigationDestination(for: data, destination: destination)
    }
}
