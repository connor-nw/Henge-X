import SwiftUI
import UniformTypeIdentifiers

/// Mac apps without macOS (experimental): apps and programs brought in from a .dmg or an .app and run through
/// Henge's translation layer (tl/), inside Henge, with no Mac started. Today that is command-line programs; an app
/// that draws with AppKit, SwiftUI or Mac Catalyst is listed with what it would need.
enum MacAppsFeature {
    static let key = "henge.macApps"
}

struct MacApp: Identifiable, Hashable {
    let url: URL
    let name: String
    let identifier: String
    let minMacOS: String
    let executable: String
    let arm64: Bool
    let intel: Bool
    let kind: Int32
    var id: String { url.path }

    /// A C `char[N]` field as a String, reading no further than the field even when it is not NUL-terminated
    /// (String(cString:) ran on past the end into whatever followed).
    private static func fixedString<T>(_ field: T) -> String {
        withUnsafeBytes(of: field) { raw in
            let bytes = raw.prefix { $0 != 0 }
            return String(decoding: bytes, as: UTF8.self)
        }
    }

    init?(url: URL) {
        var info = HengeTlInfo()
        var err = [CChar](repeating: 0, count: 256)
        guard henge_tl_info(url.path, &info, &err, err.count) == 0 else { return nil }
        self.url = url
        name = Self.fixedString(info.name)
        identifier = Self.fixedString(info.identifier)
        minMacOS = Self.fixedString(info.min_macos)
        executable = Self.fixedString(info.executable)
        arm64 = info.arm64 != 0
        intel = info.x86_64 != 0
        kind = info.kind
    }

    var canRun: Bool { kind == Int32(HENGE_TL_PROGRAM.rawValue) }
    /// An AppKit app opens against Henge's own AppKit (experimental: browsers built on Chromium are what it is made for).
    var canOpenWindowed: Bool { kind == Int32(HENGE_TL_APPKIT.rawValue) && arm64 }

    var verdict: (title: String, detail: String) {
        switch UInt32(kind) {
        case HENGE_TL_PROGRAM.rawValue:
            return ("Runs without macOS (experimental)",
                    "A program without windows: Zereth loads it into itself and runs it, with no Mac started.")
        case HENGE_TL_SWIFTUI.rawValue:
            return ("Not yet: a SwiftUI app",
                    "iOS has the SwiftUI it calls, but starting it as an app inside Zereth isn't done yet. It runs in a Mac.")
        case HENGE_TL_CATALYST.rawValue:
            return ("Not yet: a Mac Catalyst app",
                    "It's built from an iPad app's code, so most of what it calls exists on iOS, but starting it inside Zereth isn't done yet. It runs in a Mac.")
        case HENGE_TL_APPKIT.rawValue:
            return ("Experimental: an AppKit app",
                    "It draws its windows with AppKit, which iOS doesn't have; Zereth stands in its own. Made for browsers built on Chromium (Chromium, apps built with Electron or CEF); others may stop early.")
        default:
            return ("Intel only",
                    "It has no Apple silicon code. A Mac with Rosetta runs it; Zereth can't yet.")
        }
    }

    var kindSymbol: String {
        switch UInt32(kind) {
        case HENGE_TL_PROGRAM.rawValue: return "terminal"
        case HENGE_TL_INTEL.rawValue: return "cpu"
        default: return "macwindow"
        }
    }
}

@MainActor
final class MacAppsStore: ObservableObject {
    static let shared = MacAppsStore()
    @Published private(set) var apps: [MacApp] = []
    @Published var busy: String?
    @Published var problem: String?
    /// What each app takes on this iPhone, by its path ("wow" for the game), measured when Settings › Apps opens.
    @Published private(set) var sizes: [String: Int64] = [:]

    static var folder: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("Mac Apps", isDirectory: true)
    }

    /// The apps brought in, read again; with `measuring`, what each takes too (Settings › Apps).
    func reload(measuring: Bool = false) {
        let folder = Self.folder
        Task.detached(priority: .userInitiated) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            let found = items.filter { !$0.lastPathComponent.hasPrefix(".") && $0.pathExtension != "txt" }
                .compactMap(MacApp.init(url:))
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            await MainActor.run {
                self.apps = found
                if measuring { self.measure() }
            }
        }
    }

    /// Measures what each app and the game take, off the main thread (the game's data is tens of thousands of files).
    func measure() {
        let urls = self.apps.map(\.url)
        Task.detached(priority: .utility) {
            var found: [String: Int64] = [:]
            for url in urls { found[url.path] = WoWFiles.allocated(url) }
            if WoWFiles.installed { found["wow"] = WoWFiles.size() }
            let done = found
            await MainActor.run { self.sizes = done }
        }
    }

    /// A .dmg (its apps and programs are copied out), an .app, or a lone program.
    func bring(in url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        busy = "Bringing in \(url.lastPathComponent)…"
        problem = nil
        let folder = Self.folder
        Task.detached(priority: .userInitiated) {
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var trouble: String?
            if url.pathExtension.lowercased() == "dmg" {
                var err = [CChar](repeating: 0, count: 512)
                let copied = henge_tl_import_dmg(url.path, folder.path, &err, err.count)
                if copied <= 0 { trouble = String(cString: err) }
                HengeLog.log("macapps", "\(url.lastPathComponent): \(copied) items copied\(copied <= 0 ? " (\(String(cString: err)))" : "")")
            } else {
                let to = folder.appendingPathComponent(url.lastPathComponent)
                try? FileManager.default.removeItem(at: to)
                do { try FileManager.default.copyItem(at: url, to: to) } catch { trouble = error.localizedDescription }
                if trouble == nil, MacApp(url: to) == nil {
                    try? FileManager.default.removeItem(at: to)
                    trouble = "\(url.lastPathComponent) isn't a Mac app or program."
                }
            }
            let found = trouble
            await MainActor.run {
                self.busy = nil
                self.problem = found
                self.reload()
            }
        }
    }

    func addSamples() {
        guard let samples = Bundle.main.url(forResource: "tl-samples", withExtension: "dmg") else {
            problem = "This build has no sample programs."
            return
        }
        bring(in: samples)
    }

    /// The app taken out of Henge X whole, as an app deleted on an iPhone: its bundle, the copy its process ran from
    /// (the app group's), and what it kept in the desk's home (its Library folders, found by its bundle identifier or
    /// its name). The desk's own folders (Downloads, Documents, Desktop) are left as they are.
    func delete(_ app: MacApp) {
        let url = app.url, output = Self.output(for: app)
        Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var gone: [String] = []
            func size(_ u: URL) -> Int64 {
                var total: Int64 = 0
                if let e = fm.enumerator(at: u, includingPropertiesForKeys: [.totalFileAllocatedSizeKey]) {
                    for case let f as URL in e {
                        total += Int64((try? f.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0)
                    }
                }
                return total
            }
            func remove(_ u: URL) {
                guard fm.fileExists(atPath: u.path) else { return }
                let mb = size(u) / 1_000_000
                if (try? fm.removeItem(at: u)) != nil { gone.append("\(u.lastPathComponent) (\(mb) MB)") }
            }
            let info = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist"))
            let bundleID = (info?["CFBundleIdentifier"] as? String)?.lowercased()
            let name = url.deletingPathExtension().lastPathComponent.lowercased()
            remove(url)
            remove(output)
            if let id = Bundle.main.bundleIdentifier,
               let group = fm.containerURL(forSecurityApplicationGroupIdentifier: "group." + id) {
                remove(group.appendingPathComponent("Mac Apps", isDirectory: true).appendingPathComponent(url.lastPathComponent))
            }
            if let library = BureauHub.home?.appendingPathComponent("Library", isDirectory: true) {
                for sub in ["Application Support", "Caches", "Preferences", "Saved Application State", "HTTPStorages", "WebKit", "Logs"] {
                    let dir = library.appendingPathComponent(sub, isDirectory: true)
                    for item in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
                        let n = item.lastPathComponent.lowercased()
                        let mine = (bundleID.map { n.hasPrefix($0) } ?? false) || n == name || n.hasPrefix(name + ".")
                            || n.hasPrefix(name + " ")
                        if mine { remove(item) }
                    }
                }
            }
            HengeLog.log("macapps", "\(url.lastPathComponent) deleted: \(gone.isEmpty ? "nothing found" : gone.joined(separator: ", "))")
            await MainActor.run { self.reload() }
        }
    }

    /// What a program printed, beside it (visible in Files, for a run that ended Henge).
    static func output(for app: MacApp) -> URL {
        folder.appendingPathComponent("\(app.url.lastPathComponent) output.txt")
    }
}

/// The list: what was brought in, and a way to bring in more.
struct MacAppsView: View {
    @ObservedObject private var store = MacAppsStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var picking = false
    @State private var showWoW = false
    @State private var showDesk = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    Text("Mac apps and programs run here through Zereth's own translation layer, with no Mac started. Programs without windows run today; apps with windows are next. Experimental.")
                        .font(.system(size: 14)).foregroundStyle(Desk.dim)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4).padding(.bottom, 12)
                    if let busy = store.busy { NoticeRow(symbol: "arrow.down.circle.fill", text: busy) }
                    if let problem = store.problem { NoticeRow(symbol: "exclamationmark.triangle.fill", text: problem, tint: Desk.warn) }
                    if store.apps.isEmpty && store.busy == nil {
                        VStack(spacing: 10) {
                            Image(systemName: "shippingbox").font(.system(size: 34)).foregroundStyle(Desk.faint)
                            Text("Nothing here yet").font(.system(size: 17, weight: .semibold))
                            Text("Bring in a .dmg or an .app from Files, or try Zereth's sample programs.")
                                .font(.system(size: 14)).foregroundStyle(Desk.dim).multilineTextAlignment(.center)
                        }
                        .padding(28).frame(maxWidth: .infinity).deskCard()
                    }
                    ForEach(store.apps) { app in
                        NavigationLink(value: app) { MacAppRow(app: app) }.buttonStyle(.plain).padding(.bottom, 10)
                    }
                    Button("Add the Sample Programs") { store.addSamples() }
                        .buttonStyle(DeskButtonStyle()).padding(.top, 8)
                    // The desktop on an external display: several apps at once, a Dock and Files (Bureau.swift).
                    Button("Desktop on the External Display (experimental)") { showDesk = true }
                        .buttonStyle(DeskButtonStyle()).padding(.top, 8)
                        .fullScreenCover(isPresented: $showDesk) { BureauScreen() }
                    // World of Warcraft in a process of its own, with Slashplayed's runtime (WoWFiles.swift).
                    Button("World of Warcraft (experimental)") { showWoW = true }
                        .buttonStyle(DeskButtonStyle()).padding(.top, 8)
                        .fullScreenCover(isPresented: $showWoW) { WoWScreen(flavor: WoWFiles.flavor) }
                }
                .padding(.horizontal, 16).padding(.vertical, 12).deskColumn()
            }
            .background(Desk.page)
            .navigationTitle("Mac Apps")
            .navigationDestination(for: MacApp.self) { MacAppRunView(app: $0) }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button { picking = true } label: { Image(systemName: "plus") }.accessibilityLabel("Bring in a Mac app")
                }
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.diskImage, .applicationBundle, .folder, .unixExecutable, .data]) { result in
                if case let .success(url) = result { store.bring(in: url) }
            }
            .onAppear { store.reload() }
        }
    }
}

private struct MacAppRow: View {
    let app: MacApp
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: app.kindSymbol).font(.system(size: 22)).foregroundStyle(app.canRun ? Desk.accent : Desk.faint).frame(width: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text(app.name).font(.system(size: 17, weight: .semibold)).foregroundStyle(Desk.text).lineLimit(1)
                Text(app.verdict.title).font(.system(size: 13)).foregroundStyle(app.canRun ? Desk.good : Desk.dim).lineLimit(1)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Desk.faint)
        }
        .padding(16).deskCard()
    }
}

/// One app or program: what it is, and Run for a program, with what it printed.
struct MacAppRunView: View {
    let app: MacApp
    @ObservedObject private var store = MacAppsStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var running = false
    @State private var output = ""
    @State private var result: String?
    @State private var confirmDelete = false
    @State private var showScreen = false
    @State private var showProcessScreen = false

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(app.verdict.title).font(.system(size: 17, weight: .semibold)).foregroundStyle(app.canRun ? Desk.good : Desk.text)
                    Text(app.verdict.detail).font(.system(size: 14)).foregroundStyle(Desk.dim)
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(17).deskCard()

                DeskHeading("About")
                VStack(alignment: .leading, spacing: 6) {
                    if !app.identifier.isEmpty { LabeledContent("Identifier", value: app.identifier) }
                    LabeledContent("Code", value: [app.arm64 ? "Apple silicon" : nil, app.intel ? "Intel" : nil].compactMap { $0 }.joined(separator: " and "))
                    if !app.minMacOS.isEmpty { LabeledContent("Needs macOS", value: app.minMacOS + " or later") }
                }
                .font(.system(size: 15)).padding(17).deskCard()

                if app.canRun {
                    Button(running ? "Running…" : "Run") { run() }
                        .buttonStyle(DeskButtonStyle()).disabled(running || (result == nil && henge_tl_ran_program() != 0)).padding(.top, 16)
                    Text("Programs run inside Zereth, one per launch. After one has run, quit Zereth and open it again to run another or to start a Mac.")
                        .font(.system(size: 13)).foregroundStyle(Desk.dim).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                    if result != nil || !output.isEmpty {
                        DeskHeading("Output")
                        VStack(alignment: .leading, spacing: 8) {
                            Text(output.isEmpty ? "(nothing printed)" : output)
                                .font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if let result { Text(result).font(.system(size: 13, weight: .semibold)).foregroundStyle(Desk.dim) }
                        }
                        .padding(17).deskCard()
                    }
                }
                if app.canOpenWindowed {
                    Button("Open (experimental)") { showScreen = true }
                        .buttonStyle(DeskButtonStyle()).disabled(henge_tl_ran_program() != 0).padding(.top, 16)
                    Text("It runs inside Zereth, one app per launch, without a Mac. Tap to click, scroll with one finger, drag with two, hold for a right click; the keyboard button brings up the keyboard. Quit Zereth (swipe it away) to stop it.")
                        .font(.system(size: 13)).foregroundStyle(Desk.dim).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                    Button("Open in a Separate Process (experimental)") { showProcessScreen = true }
                        .buttonStyle(DeskButtonStyle()).padding(.top, 16)
                        .fullScreenCover(isPresented: $showProcessScreen) { MacAppScreen(app: app, separate: true) }
                    Text("It runs in a process of its own, beside Zereth, with as much memory as Zereth has; the close button quits it. Needs Zereth's built-in JIT.")
                        .font(.system(size: 13)).foregroundStyle(Desk.dim).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                }
                Button("Delete", role: .destructive) { confirmDelete = true }.padding(.top, 24)
            }
            .padding(.horizontal, 16).padding(.vertical, 12).deskColumn()
        }
        .background(Desk.page)
        .navigationTitle(app.name)
        .fullScreenCover(isPresented: $showScreen) { MacAppScreen(app: app) }
        .confirmationDialog("Delete \(app.name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { store.delete(app); dismiss() }
        }
    }

    private func run() {
        running = true
        result = nil
        output = ""
        let exe = app.executable, out = MacAppsStore.output(for: app)
        HengeLog.log("macapps", "running \(app.name) (\(exe))")
        Task.detached(priority: .userInitiated) {
            var err = [CChar](repeating: 0, count: 512)
            let rc = henge_tl_run(exe, out.path, &err, err.count)
            let text = (try? String(contentsOf: out, encoding: .utf8)) ?? ""
            let why = String(cString: err)
            HengeLog.log("macapps", "\(exe) returned \(rc)\(why.isEmpty ? "" : ": \(why)")")
            await MainActor.run {
                output = String(text.suffix(20000))
                result = rc == -1 && !why.isEmpty ? "Could not run it: \(why)" : "Finished with code \(rc)."
                running = false
            }
        }
    }
}
