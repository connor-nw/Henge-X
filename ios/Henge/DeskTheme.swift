import UIKit
import Network

/// The desk's look (2026-12-17, Henge X made to look like macOS 27): its wallpaper, one of those that come with Henge X
/// (Resources/wallpaper-*.jpg, made for it) or a photo, and how clear its glass is, from clear to tinted, as macOS 27's
/// slider does. Settings changes them; the desk follows (`changed`).
enum DeskTheme {
    static let changed = Notification.Name("HengeDeskThemeChanged")
    static let wallpaperKey = "henge.desk.wallpaper"
    static let glassKey = "henge.desk.glass"
    /// Light, dark, or as the iPhone is (the default), as macOS's Appearance setting.
    static let appearanceKey = "henge.desk.appearance"
    enum Appearance: String, CaseIterable { case light, dark, auto }
    /// The wallpaper that is a photo the person chose.
    static let photoID = "photo"
    /// The phone's own wallpaper, light and dark, as the Mac copied it in (Library/desk-wallpapers/device-light.jpg and
    /// device-dark.jpg, ~/Downloads/fond-iphone.sh; never in this repository): the default when there, the light one
    /// or the dark one as the phone's appearance is, as macOS's dynamic wallpapers follow the Mac's.
    static let deviceID = "device"

    struct Wallpaper: Identifiable, Hashable {
        let id: String
        let name: String
        /// Light enough that the menu bar's text and the Dock's dots go dark over it.
        let light: Bool
    }

    static var wallpapers: [Wallpaper] {
        (hasDevice ? [Wallpaper(id: deviceID, name: "iPhone", light: false)] : []) + bundled
    }

    private static let bundled = [
        Wallpaper(id: "crepuscule", name: "Crépuscule", light: false),
        Wallpaper(id: "nacre", name: "Nacre", light: true),
        Wallpaper(id: "lagon", name: "Lagon", light: false),
        Wallpaper(id: "graphite", name: "Graphite", light: false),
        Wallpaper(id: "aurore", name: "Aurore", light: false),
    ]

    static var currentID: String { UserDefaults.standard.string(forKey: wallpaperKey) ?? (hasDevice ? deviceID : "crepuscule") }

    private static func deviceURL(_ dark: Bool) -> URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("desk-wallpapers/device-\(dark ? "dark" : "light").jpg")
    }

    static var hasDevice: Bool {
        FileManager.default.fileExists(atPath: deviceURL(true).path) || FileManager.default.fileExists(atPath: deviceURL(false).path)
    }

    /// The phone's appearance (not the external display's, which is always dark).
    private static var phoneDark: Bool { UIScreen.main.traitCollection.userInterfaceStyle == .dark }
    private static var shownDark: Bool?

    /// Light mode (Settings › Appearance, or the iPhone's when Auto): the glass light, as a Mac's Dock and menus.
    static var lightMode: Bool {
        switch appearance {
        case .light: return true
        case .dark: return false
        case .auto: return !phoneDark
        }
    }

    /// Called every second: the glass, and the phone's own wallpaper, follow the phone going light or dark.
    static func followAppearance() {
        let dark = phoneDark
        defer { shownDark = dark }
        guard let shown = shownDark, shown != dark else { return }
        if currentID == deviceID { cache = nil }
        NotificationCenter.default.post(name: changed, object: nil)
    }

    /// The file a wallpaper is in.
    private static func fileURL(_ id: String) -> URL? {
        if id == photoID { return photoURL }
        if id == deviceID {
            let dark = !lightMode, want = deviceURL(dark), other = deviceURL(!dark)
            return FileManager.default.fileExists(atPath: want.path) ? want : other
        }
        return Bundle.main.url(forResource: "wallpaper-\(id)", withExtension: "jpg")
    }

    /// 0 clear … 1 tinted; macOS starts clear.
    static var glass: CGFloat { CGFloat(UserDefaults.standard.object(forKey: glassKey) as? Double ?? 0) }

    static var appearance: Appearance {
        Appearance(rawValue: UserDefaults.standard.string(forKey: appearanceKey) ?? "") ?? .auto
    }

    static func setAppearance(_ a: Appearance) {
        UserDefaults.standard.set(a.rawValue, forKey: appearanceKey)
        cache = nil
        NotificationCenter.default.post(name: changed, object: nil)
    }

    static var photoURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Desk", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("wallpaper.jpg")
    }

    private static var cache: (id: String, image: UIImage, light: Bool)?

    /// The wallpaper now chosen, decoded for display (cached until it changes).
    static var image: UIImage? {
        let id = currentID, key = id == deviceID ? (lightMode ? "device-light" : "device-dark") : id
        if let cache, cache.id == key { return cache.image }
        guard let image = load(id) else { return nil }
        let light = bundled.first { $0.id == id }?.light ?? isLight(image)
        cache = (key, image, light)
        return image
    }

    static var isLight: Bool {
        _ = image
        return cache?.light ?? false
    }

    private static func load(_ id: String) -> UIImage? {
        guard let url = fileURL(id), let image = UIImage(contentsOfFile: url.path) else {
            return id == "crepuscule" ? nil : load("crepuscule")
        }
        return image
    }

    /// A photo's top band (where the menu bar is): light, for dark words, only when bright (macOS keeps white words
    /// over a mid-tone sky).
    private static func isLight(_ image: UIImage) -> Bool {
        guard let cg = image.cgImage else { return false }
        let w = 32, h = 4
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return false }
        let band = CGRect(x: 0, y: 0, width: cg.width, height: max(cg.height / 12, 1))
        guard let top = cg.cropping(to: band) else { return false }
        ctx.draw(top, in: CGRect(x: 0, y: 0, width: w, height: h))
        var sum = 0.0
        for i in stride(from: 0, to: px.count, by: 4) {
            sum += 0.2126 * Double(px[i]) + 0.7152 * Double(px[i + 1]) + 0.0722 * Double(px[i + 2])
        }
        return sum / Double(w * h) > 195
    }

    private static var thumbs: [String: UIImage] = [:]

    static func thumbnail(_ id: String) -> UIImage? {
        let cached = id != photoID && id != deviceID
        if cached, let t = thumbs[id] { return t }
        guard let url = fileURL(id), let image = UIImage(contentsOfFile: url.path) else { return nil }
        let t = image.preparingThumbnail(of: CGSize(width: 384, height: 216)) ?? image
        if cached { thumbs[id] = t }
        return t
    }

    static func setWallpaper(_ id: String) {
        UserDefaults.standard.set(id, forKey: wallpaperKey)
        cache = nil
        HengeLog.log("desk", "wallpaper: \(id)")
        NotificationCenter.default.post(name: changed, object: nil)
    }

    /// A photo as the wallpaper: kept at most 3840 pixels wide, as a JPEG.
    static func setPhoto(_ data: Data) -> Bool {
        guard let image = UIImage(data: data) else { return false }
        let scale = min(1, 3840 / max(image.size.width * image.scale, 1))
        let size = CGSize(width: (image.size.width * image.scale * scale).rounded(),
                          height: (image.size.height * image.scale * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        guard let jpeg = resized.jpegData(compressionQuality: 0.88), (try? jpeg.write(to: photoURL, options: .atomic)) != nil
        else { return false }
        setWallpaper(photoID)
        return true
    }

    static func setGlass(_ value: Double) {
        UserDefaults.standard.set(value, forKey: glassKey)
        NotificationCenter.default.post(name: changed, object: nil)
    }

    /// The material of the Dock and the menus: iOS's own Liquid Glass (UIGlassEffect, iOS 26), clear at the slider's
    /// left, tinted more and more to its right; a blur before iOS 26.
    static func material() -> UIVisualEffect {
        let g = glass
        if #available(iOS 26.0, *) {
            let effect = UIGlassEffect(style: g < 0.25 ? .clear : .regular)
            let tint = max(0, g - 0.3) * 0.85
            if tint > 0 { effect.tintColor = (lightMode ? UIColor.white : UIColor(white: 0.16, alpha: 1)).withAlphaComponent(tint) }
            return effect
        }
        return UIBlurEffect(style: g < 0.5 ? .systemUltraThinMaterial : .systemThinMaterial)
    }

    /// The menus' glass: words are read on it, so never the clear one.
    static func menuMaterial() -> UIVisualEffect {
        if #available(iOS 26.0, *) {
            let effect = UIGlassEffect(style: .regular)
            effect.tintColor = (lightMode ? UIColor.white : UIColor(white: 0.13, alpha: 1)).withAlphaComponent(0.55)
            return effect
        }
        return UIBlurEffect(style: .systemThickMaterial)
    }

    // The Dock, as Settings › Desktop & Dock has it.
    static let dockSizeKey = "henge.dock.size", dockBouncesKey = "henge.dock.bounces", dockDotsKey = "henge.dock.dots"
    static let dockSizes: ClosedRange<CGFloat> = 36...88
    private static var dockSizeCache: CGFloat?
    static var dockSize: CGFloat {
        if let s = dockSizeCache { return s }
        let s = min(max(CGFloat(UserDefaults.standard.object(forKey: dockSizeKey) as? Double ?? 56), dockSizes.lowerBound), dockSizes.upperBound)
        dockSizeCache = s
        return s
    }
    static func setDockSize(_ s: CGFloat) {
        dockSizeCache = s
        UserDefaults.standard.set(Double(s), forKey: dockSizeKey)
        NotificationCenter.default.post(name: changed, object: nil)
    }
    static var dockBounces: Bool { UserDefaults.standard.object(forKey: dockBouncesKey) as? Bool ?? true }
    static var dockDots: Bool { UserDefaults.standard.object(forKey: dockDotsKey) as? Bool ?? true }

    /// Rounds a view as the glass wants it (iOS 26: its corner configuration; before: its layer).
    static func round(_ v: UIView, _ radius: CGFloat) {
        if #available(iOS 26.0, *) {
            v.cornerConfiguration = .corners(radius: .fixed(Double(radius)))
        } else {
            v.layer.cornerRadius = radius
            v.clipsToBounds = true
        }
    }

    /// Wi-Fi in use, for the menu bar.
    static let network = DeskNetwork()
}

final class DeskNetwork: @unchecked Sendable {
    private let monitor = NWPathMonitor()
    private(set) var wifi = false

    init() {
        monitor.pathUpdateHandler = { [weak self] path in self?.wifi = path.status == .satisfied && path.usesInterfaceType(.wifi) }
        monitor.start(queue: DispatchQueue(label: "henge.desk.network"))
    }
}

/// The Dock's own icons, made for Henge X (2026-12-17, Resources/icon-*.png, from the generator in the commit that added
/// them): Files, Downloads (a folder, as a Mac's Dock shows its stacks), Settings and a game's when it has none of its
/// own. In macOS 27's manner: a tile with continuous corners, a glyph with depth and a soft shadow, a glass rim.
enum DeskIcons {
    private static func named(_ name: String) -> UIImage {
        if let url = Bundle.main.url(forResource: "icon-\(name)", withExtension: "png"), let image = UIImage(contentsOfFile: url.path) {
            return image
        }
        return UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).image { _ in
            UIColor(white: 0.6, alpha: 1).setFill()
            UIBezierPath(roundedRect: CGRect(x: 2, y: 2, width: 60, height: 60), cornerRadius: 14).fill()
        }
    }

    static let files = named("files")
    static let downloads = named("downloads")
    static let settings = named("settings")
    static let game = named("game")
    static let browser = named("browser")
    static let store = named("store")

    /// The Mac's own icons, if it copied them in (Library/desk-icons, ~/Downloads/icones-mac.sh): the Finder's, Settings',
    /// the Downloads folder's, the game's and each kind of file's (type-folder, type-generic, type-app, ext-<extension>).
    /// They stay on the device: none is in this repository.
    private static var owned: [String: UIImage?] = [:]

    static func own(_ name: String) -> UIImage? {
        if let known = owned[name] { return known }
        let url = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("desk-icons/\(name).png")
        let image = UIImage(contentsOfFile: url.path)
        owned[name] = image
        return image
    }

    /// The name on the Mac's account, copied in with its picture (icones-mac.swift): never in this repository.
    static let owner: String? = {
        let url = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("desk-icons/account.txt")
        let name = (try? String(contentsOf: url, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? nil : name
    }()

    /// The Mac's icon for a file or folder: its kind's, else a document's.
    static func item(_ url: URL, folder: Bool) -> UIImage? {
        if folder { return own("type-folder") }
        let ext = url.pathExtension.lowercased()
        if ext == "app" { return own("type-app") }
        return (ext.isEmpty ? nil : own("ext-\(ext)")) ?? own("type-generic")
    }

    /// An icon with the margin a Mac's has round its tile (100 of 1024 at each side) and its soft shadow. One drawn to
    /// its edges, as the Store's was, looks a quarter larger than its neighbours in the Dock.
    static func asMacIcon(_ image: UIImage) -> UIImage {
        guard let cg = image.cgImage else { return image }
        let n = 64
        var px = [UInt8](repeating: 0, count: n * n * 4)
        guard let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
        var low = n, high = -1
        for x in 0..<n where (0..<n).contains(where: { px[($0 * n + x) * 4 + 3] > 128 }) { low = min(low, x); high = max(high, x) }
        let wide = CGFloat(high - low + 1) / CGFloat(n)
        guard high >= low, wide > 0.88 else { return image }
        let side: CGFloat = 512, w = side * 824 / 1024 / wide
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { r in
            r.cgContext.interpolationQuality = .high
            r.cgContext.setShadow(offset: CGSize(width: 0, height: 5), blur: 10, color: UIColor(white: 0, alpha: 0.3).cgColor)
            image.draw(in: CGRect(x: (side - w) / 2, y: (side - w) / 2, width: w, height: w))
        }
    }

    /// An icon drawn once at the pixels it is shown at, halved step by step so that every pixel of it counts.
    static func fit(_ image: UIImage, pixels: CGFloat, scale: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        var from = image, side = max(image.size.width, image.size.height) * image.scale
        func drawn(_ d: CGFloat) -> UIImage {
            let k = d / max(from.size.width, from.size.height, 1), w = from.size.width * k, h = from.size.height * k
            return UIGraphicsImageRenderer(size: CGSize(width: d, height: d), format: format).image { r in
                r.cgContext.interpolationQuality = .high
                from.draw(in: CGRect(x: (d - w) / 2, y: (d - h) / 2, width: w, height: h))
            }
        }
        while side / 2 > pixels * 1.2 {
            side = (side / 2).rounded()
            from = drawn(side)
        }
        let last = drawn(pixels)
        return last.cgImage.map { UIImage(cgImage: $0, scale: scale, orientation: .up) } ?? last
    }

    /// A folder or a document when the Mac copied no icons in.
    static func fallbackItem(folder: Bool) -> UIImage {
        let config = UIImage.SymbolConfiguration(pointSize: 96, weight: .regular)
        let color = folder ? UIColor(red: 0.353, green: 0.663, blue: 0.965, alpha: 1) : UIColor(white: 0.93, alpha: 1)
        return UIImage(systemName: folder ? "folder.fill" : "doc.fill", withConfiguration: config)?
            .withTintColor(color, renderingMode: .alwaysOriginal) ?? UIImage()
    }

    /// The menu bar's mark, where a Mac's has its maker's: the system font's own glyph for it (U+F8FF, drawn by
    /// iOS's font on the device), in `color`.
    static func mark(_ color: UIColor, size: CGFloat) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).image { _ in
            let glyph = "\u{F8FF}" as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: size * 0.92, weight: .regular),
                                                        .foregroundColor: color]
            let g = glyph.size(withAttributes: attrs)
            glyph.draw(at: CGPoint(x: (size - g.width) / 2, y: (size - g.height) / 2 - size * 0.04), withAttributes: attrs)
        }
    }
}

/// The colours of the windows the desk draws (Files, Settings, title bars), light or dark with the appearance, as
/// macOS's windows.
enum DeskPalette {
    static var dark: Bool { !DeskTheme.lightMode }
    private static func pick(_ light: UIColor, _ dark: UIColor) -> UIColor { Self.dark ? dark : light }
    private static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> UIColor { UIColor(red: r, green: g, blue: b, alpha: 1) }

    /// Files' content.
    static var window: UIColor { pick(.white, UIColor(white: 0.133, alpha: 1)) }
    /// Settings' content, under its groups.
    static var page: UIColor { pick(rgb(0.980, 0.980, 0.985), UIColor(white: 0.133, alpha: 1)) }
    static var sidebar: UIColor { pick(rgb(0.937, 0.937, 0.941), UIColor(white: 0.153, alpha: 1)) }
    /// The toolbar over the content.
    static var toolbar: UIColor { pick(.white, UIColor(white: 0.165, alpha: 1)) }
    /// The system's blue.
    static var accent: UIColor { pick(rgb(0, 0.478, 1), rgb(0.188, 0.463, 0.949)) }
    static var sidebarEdge: UIColor { pick(rgb(0.851, 0.855, 0.863), UIColor(white: 0.255, alpha: 1)) }
    static var group: UIColor { pick(rgb(0.945, 0.945, 0.952), UIColor(white: 0.205, alpha: 1)) }
    static var line: UIColor { pick(rgb(0.890, 0.890, 0.898), UIColor(white: 0.205, alpha: 1)) }
    static var hairline: UIColor { pick(rgb(0.910, 0.910, 0.918), UIColor(white: 0.190, alpha: 1)) }
    static var well: UIColor { pick(rgb(0.949, 0.949, 0.961), UIColor(white: 0.255, alpha: 1)) }
    /// A button's face, the view switcher's chosen half.
    static var control: UIColor { pick(.white, UIColor(white: 0.36, alpha: 1)) }
    static var stripe: UIColor { pick(rgb(0.965, 0.965, 0.973), UIColor(white: 0.19, alpha: 1)) }
    static var ink: UIColor { pick(UIColor(white: 0.11, alpha: 1), UIColor(white: 0.93, alpha: 1)) }
    static var grey: UIColor { pick(UIColor(white: 0.45, alpha: 1), UIColor(white: 0.62, alpha: 1)) }
    static var chosen: UIColor { pick(UIColor(white: 0, alpha: 0.08), UIColor(white: 1, alpha: 0.13)) }
    static var titleBar: UIColor { pick(.white, UIColor(white: 0.165, alpha: 1)) }
    static var titleLine: UIColor { pick(rgb(0.898, 0.898, 0.906), UIColor(white: 0.19, alpha: 1)) }
    static func title(active: Bool) -> UIColor {
        active ? pick(UIColor(white: 0.2, alpha: 1), UIColor(white: 0.88, alpha: 1))
               : pick(UIColor(white: 0.43, alpha: 1), UIColor(white: 0.52, alpha: 1))
    }
    /// A toolbar's capsule: its glass and its rim.
    static var capsule: UIColor { pick(.white, UIColor(white: 0.180, alpha: 1)) }
    static var capsuleRim: UIColor { pick(UIColor(white: 0, alpha: 0.08), UIColor(white: 1, alpha: 0.12)) }
    static var border: UIColor { pick(UIColor(white: 0, alpha: 0.22), UIColor(white: 1, alpha: 0.16)) }
    /// Settings, as System Settings: a white pane with light grey groups, a warm grey sidebar.
    static var settingsPage: UIColor { window }
    static var settingsGroup: UIColor { pick(rgb(0.961, 0.961, 0.961), UIColor(white: 0.157, alpha: 1)) }
    static var settingsSidebar: UIColor { pick(rgb(0.937, 0.933, 0.929), rgb(0.157, 0.153, 0.145)) }
    static var searchField: UIColor { pick(UIColor(white: 0, alpha: 0.055), UIColor(white: 1, alpha: 0.12)) }
}
