// SPDX-License-Identifier: GPL-2.0-or-later
import CoreGraphics
import Foundation
import UIKit

/// The desk's windows kept on disk as they change, for Zereth to open again as it was left (BureauHub.reopenWindows).
/// Only the windows Zereth draws: a game or a Mac app isn't started again by itself. Private windows leave nothing.
@MainActor
final class BureauSession {
    struct Window: Codable, Equatable {
        var kind: String
        var key: String
        var frame: CGRect
        /// Full screen: the frame before.
        var saved: CGRect?
        var minimized: Bool
        var pages: [String]?
        var active: Int?
        var page: Int?
    }
    struct Desk: Codable, Equatable {
        var size: CGSize
        var windows: [Window]
    }

    /// Whether the last session's windows were already brought back (once per launch).
    var reopened = false
    private var timer: Timer?
    private var written: Desk?
    private var leaving: NSObjectProtocol?

    private static let file: URL = {
        let f = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        return f.appendingPathComponent("desk-windows.json")
    }()

    var last: Desk? { (try? Data(contentsOf: Self.file)).flatMap { try? JSONDecoder().decode(Desk.self, from: $0) } }

    /// Not after two launches in a row that didn't last: a page or a window may be what stops Zereth.
    func mayReopen() -> Bool {
        let key = "zereth.session.tries", tries = UserDefaults.standard.integer(forKey: key)
        guard tries < 2 else {
            UserDefaults.standard.removeObject(forKey: key)
            BureauHub.log("the last windows stay closed: Zereth stopped twice just after opening them")
            return false
        }
        UserDefaults.standard.set(tries + 1, forKey: key)
        Task {
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            UserDefaults.standard.removeObject(forKey: key)
        }
        return true
    }

    func start() {
        timer?.invalidate()
        let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.save() } }
        t.tolerance = 0.5
        RunLoop.main.add(t, forMode: .common)
        timer = t
        if leaving == nil {
            leaving = NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.save() }
            }
        }
    }

    /// The desk closes: what it had is written first.
    func stop() {
        save()
        timer?.invalidate()
        timer = nil
    }

    func save() {
        let hub = BureauHub.shared
        guard hub.running, reopened, hub.size.width > 0 else { return }
        var list: [Window] = []
        for e in hub.entries {
            guard e.kind != .mac, e.kind != .wow, e.browser?.isPrivate != true else { continue }
            var w = Window(kind: "\(e.kind)", key: e.key, frame: e.frame, saved: e.savedFrame, minimized: e.minimized)
            if let b = e.browser {
                // A tab without a page yet isn't kept, and the one shown is counted among those that are.
                let kept = b.tabs.enumerated().filter { $0.element.url != nil }
                w.pages = kept.compactMap { $0.element.url?.absoluteString }
                w.active = kept.firstIndex { $0.offset == b.active } ?? 0
            }
            if e.kind == .settings { w.page = hub.settings.page.rawValue }
            list.append(w)
        }
        let desk = Desk(size: hub.size, windows: list)
        guard desk != written, let data = try? JSONEncoder().encode(desk) else { return }
        try? data.write(to: Self.file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        written = desk
    }
}
