// SPDX-License-Identifier: GPL-2.0-or-later
import AVFoundation
import Photos
import UIKit

/// The iPhone's photo library in a window of the desk, laid out as Photos on a Mac: a sidebar with the Library and the
/// albums, the pictures in a grid with the newest at the bottom, and a picture alone on a double click (the arrows go
/// from one to the next, Escape comes back). Read only, but for copying a picture to the desk's Downloads, where any
/// site or app of the desk finds it. Pictures kept in iCloud are fetched as they are asked for. The desk gives it its
/// clicks, scrolls and keys, in the window's points from its top left.
@MainActor
final class BureauPhotos: NSObject {
    static let toolbarHeight: CGFloat = 52
    static let sidebarWidth: CGFloat = 214
    static let row: CGFloat = 32
    static let gap: CGFloat = 3

    struct Album {
        let title: String
        let symbol: String
        /// Nil for the whole library.
        let collection: PHAssetCollection?
    }

    private(set) var allowed = false
    private(set) var asked = false
    /// iOS has said whether the library may be read.
    private(set) var answered = false
    private(set) var albums: [Album] = []
    private(set) var album = 0
    private(set) var assets: PHFetchResult<PHAsset>?
    private(set) var selected: Int?
    /// The picture shown alone.
    private(set) var open: Int?
    private(set) var scroll: CGFloat = 0
    /// A copy under way, then done, for the button.
    private(set) var copying = false
    private var size = CGSize(width: 960, height: 620)
    private var atEnd = true
    var onChange: (() -> Void)?

    var count: Int { assets?.count ?? 0 }
    var current: Int? { open ?? selected }

    func start() {
        guard !asked else { return }
        asked = true
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.answered = true
                    self.allowed = status == .authorized || status == .limited
                    BureauHub.log("Photos: the library is \(status == .authorized ? "open" : status == .limited ? "open in part" : "closed")")
                    if self.allowed {
                        PHPhotoLibrary.shared().register(self)
                        self.load()
                    }
                    self.onChange?()
                }
            }
        }
    }

    /// The window closed: asked again at the next, should it have been refused.
    func stop() {
        open = nil
        if !allowed {
            asked = false
            answered = false
        }
    }

    private func load() {
        var list = [Album(title: DeskText.t("Library"), symbol: "photo.on.rectangle", collection: nil)]
        // iOS names its own albums in the app's language, not the desk's.
        let kinds: [(PHAssetCollectionSubtype, String, String)] = [(.smartAlbumFavorites, "heart", "Favorites"), (.smartAlbumVideos, "video", "Videos"),
                                                                   (.smartAlbumScreenshots, "camera.viewfinder", "Screenshots")]
        for (kind, symbol, name) in kinds {
            if let c = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: kind, options: nil).firstObject {
                list.append(Album(title: DeskText.t(name), symbol: symbol, collection: c))
            }
        }
        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil).enumerateObjects { c, _, _ in
            list.append(Album(title: c.localizedTitle ?? "", symbol: "rectangle.stack", collection: c))
        }
        albums = list
        album = min(album, list.count - 1)
        fetch()
    }

    private func fetch() {
        let o = PHFetchOptions()
        o.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        if let c = albums[album].collection { assets = PHAsset.fetchAssets(in: c, options: o) } else { assets = PHAsset.fetchAssets(with: o) }
        if let s = selected, s >= count { selected = nil }
        if let p = open, p >= count { open = nil }
        layoutScroll()
    }

    // MARK: layout, in the window's points from its top left

    var grid: CGRect { CGRect(x: Self.sidebarWidth, y: Self.toolbarHeight, width: max(size.width - Self.sidebarWidth, 1), height: max(size.height - Self.toolbarHeight, 1)) }
    var columns: Int { max(3, Int((grid.width / 128).rounded())) }
    var cell: CGFloat { (grid.width - CGFloat(columns + 1) * Self.gap) / CGFloat(columns) }
    private var contentHeight: CGFloat { CGFloat((count + columns - 1) / columns) * (cell + Self.gap) + Self.gap }
    private var lastScroll: CGFloat { max(contentHeight - grid.height, 0) }

    func resize(_ s: CGSize) {
        guard s != size else { return }
        size = s
        layoutScroll()
    }

    private func layoutScroll() { scroll = atEnd ? lastScroll : min(scroll, lastScroll) }

    func frame(_ i: Int) -> CGRect {
        CGRect(x: grid.minX + Self.gap + CGFloat(i % columns) * (cell + Self.gap),
               y: grid.minY + Self.gap + CGFloat(i / columns) * (cell + Self.gap) - scroll, width: cell, height: cell)
    }

    /// The pictures in view.
    var visible: Range<Int> {
        guard count > 0 else { return 0..<0 }
        let step = cell + Self.gap
        let first = max(Int(scroll / step), 0) * columns
        let last = min((Int((scroll + grid.height) / step) + 1) * columns, count)
        return min(first, last)..<last
    }

    func albumRow(_ i: Int) -> CGRect { CGRect(x: 10, y: Self.toolbarHeight + 4 + CGFloat(i) * Self.row + (i > 0 ? 28 : 0), width: Self.sidebarWidth - 20, height: Self.row) }
    var back: CGRect { CGRect(x: Self.sidebarWidth + 9, y: 8, width: 36, height: 36) }
    var copyButton: CGRect { CGRect(x: size.width - 8 - 180, y: 8, width: 180, height: 36) }

    /// The toolbar's own buttons: not where the window is moved from.
    func isControl(at p: CGPoint) -> Bool {
        p.y >= Self.toolbarHeight || (open != nil && back.contains(p)) || (current != nil && copyButton.contains(p))
    }

    // MARK: input

    func mouse(_ type: Int32, at p: CGPoint, double: Bool) {
        guard type == 1 else { return }
        if current != nil, copyButton.contains(p) { copyToDownloads(); return }
        if open != nil, back.contains(p) { close(); return }
        if p.x < Self.sidebarWidth {
            if let i = albums.indices.first(where: { albumRow($0).contains(p) }) {
                album = i
                selected = nil
                open = nil
                atEnd = true
                fetch()
                onChange?()
            }
            return
        }
        guard p.y > Self.toolbarHeight else { return }
        if open != nil {
            onPlay?()
            return
        }
        selected = visible.first { frame($0).contains(p) }
        if double { open = selected }
        onChange?()
    }

    /// A click on the picture alone: a video plays or pauses.
    var onPlay: (() -> Void)?

    private func close() {
        selected = open
        open = nil
        reveal()
        onChange?()
    }

    func scroll(by dy: CGFloat) {
        guard open == nil else { return }
        scroll = min(max(scroll + dy, 0), lastScroll)
        atEnd = scroll >= lastScroll - 1
        onChange?()
    }

    func key(_ down: Bool, code: UInt16) {
        guard down, count > 0 else { return }
        let step = [123: -1, 124: 1, 126: -columns, 125: columns][Int(code)]
        if let at = open {
            if let step, abs(step) == 1 { open = min(max(at + step, 0), count - 1) }
            if code == 53 { close(); return }
            if code == 49 { onPlay?(); return }
        } else if let step {
            let to = (selected ?? count - 1) + (selected == nil ? 0 : step)
            if (0..<count).contains(to) { selected = to }
            reveal()
        } else if code == 49 || code == 36 || code == 76 {
            open = selected
        }
        onChange?()
    }

    private func reveal() {
        guard let s = selected else { return }
        let f = frame(s)
        if f.minY < grid.minY { scroll -= grid.minY - f.minY + Self.gap }
        if f.maxY > grid.maxY { scroll += f.maxY - grid.maxY + Self.gap }
        scroll = min(max(scroll, 0), lastScroll)
        atEnd = scroll >= lastScroll - 1
    }

    // MARK: a copy in Downloads

    private func copyToDownloads() {
        guard !copying, let i = current, let asset = assets?.object(at: i), let folder = BureauHub.shared.downloads else { return }
        let all = PHAssetResource.assetResources(for: asset)
        // The picture as last edited, else as taken.
        let wanted: [PHAssetResourceType] = asset.mediaType == .video ? [.fullSizeVideo, .video] : [.fullSizePhoto, .photo]
        guard let r = wanted.lazy.compactMap({ t in all.first { $0.type == t } }).first else { return }
        let original = all.first { $0.type == (asset.mediaType == .video ? .video : .photo) } ?? r
        let base = (original.originalFilename as NSString).deletingPathExtension
        let ext = (r.originalFilename as NSString).pathExtension
        var url = folder.appendingPathComponent("\(base).\(ext)"), n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(base) \(n).\(ext)")
            n += 1
        }
        copying = true
        onChange?()
        let o = PHAssetResourceRequestOptions()
        o.isNetworkAccessAllowed = true
        PHAssetResourceManager.default().writeData(for: r, toFile: url, options: o) { error in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.copying = false
                    BureauHub.log("Photos: a copy in Downloads \(error == nil ? "made" : "failed: \(error!.localizedDescription)")")
                    if error == nil { BureauHub.shared.downloadFinished() } else { try? FileManager.default.removeItem(at: url) }
                    self.onChange?()
                }
            }
        }
    }
}

extension BureauPhotos: PHPhotoLibraryChangeObserver {
    nonisolated func photoLibraryDidChange(_ change: PHChange) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard let now = self.assets, change.changeDetails(for: now) != nil else { return }
                self.fetch()
                self.onChange?()
            }
        }
    }
}

/// Its window, drawn: the sidebar and the toolbar by hand as Settings', each picture in a view of its own.
final class BureauPhotosView: UIView {
    private var photos: BureauPhotos { BureauHub.shared.photos }
    private let grid = UIView(), alone = UIView(), picture = UIImageView()
    private var cells: [Int: Cell] = [:]
    private var spare: [Cell] = []
    private let images = PHCachingImageManager()
    private var shown: String?
    private var player: AVPlayer?
    private var playerLayer: AVPlayerLayer?
    private var waiting: PHImageRequestID?

    private final class Cell: UIView {
        let image = UIImageView(), length = UILabel()
        var id = ""
        var request: PHImageRequestID?
        override init(frame: CGRect) {
            super.init(frame: frame)
            image.contentMode = .scaleAspectFill
            image.clipsToBounds = true
            length.textColor = .white
            length.textAlignment = .right
            length.shadowColor = UIColor(white: 0, alpha: 0.6)
            length.shadowOffset = CGSize(width: 0, height: 1)
            addSubview(image)
            addSubview(length)
        }
        required init?(coder: NSCoder) { fatalError() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        contentMode = .redraw
        isOpaque = true
        grid.clipsToBounds = true
        addSubview(grid)
        alone.isHidden = true
        alone.clipsToBounds = true
        addSubview(alone)
        picture.contentMode = .scaleAspectFit
        alone.addSubview(picture)
        photos.onPlay = { [weak self] in self?.playOrPause() }
    }

    required init?(coder: NSCoder) { fatalError() }

    private var k: CGFloat { bounds.width / max(BureauHub.shared.entries.first { $0.kind == .photos }?.frame.width ?? bounds.width, 1) }

    func refresh() {
        setNeedsDisplay()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let k = self.k, p = photos
        guard bounds.width > 0, k > 0 else { return }
        p.resize(CGSize(width: bounds.width / k, height: bounds.height / k))
        func R(_ r: CGRect) -> CGRect { CGRect(x: r.minX * k, y: r.minY * k, width: r.width * k, height: r.height * k) }
        grid.frame = R(p.grid)
        grid.backgroundColor = DeskPalette.window
        alone.frame = grid.frame
        alone.backgroundColor = DeskPalette.dark ? .black : DeskPalette.window
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        layoutGrid(k)
        layoutAlone()
    }

    private func layoutGrid(_ k: CGFloat) {
        let p = photos
        grid.isHidden = p.open != nil || !p.allowed
        guard let assets = p.assets, !grid.isHidden else { return }
        let range = p.visible
        for i in cells.keys where !range.contains(i) {
            guard let c = cells.removeValue(forKey: i) else { continue }
            if let r = c.request { images.cancelImageRequest(r) }
            c.request = nil
            c.removeFromSuperview()
            if spare.count < 60 { spare.append(c) }
        }
        let scale = max(traitCollection.displayScale, 1)
        for i in range {
            let asset = assets.object(at: i)
            let c = cells[i] ?? spare.popLast() ?? Cell()
            if cells[i] == nil {
                cells[i] = c
                grid.addSubview(c)
            }
            let f = p.frame(i).offsetBy(dx: -p.grid.minX, dy: -p.grid.minY)
            c.frame = CGRect(x: f.minX * k, y: f.minY * k, width: f.width * k, height: f.height * k)
            c.image.frame = c.bounds
            let chosen = p.selected == i
            c.layer.borderWidth = chosen ? 3 * k : 0
            c.layer.borderColor = UIColor(red: 0.039, green: 0.518, blue: 1, alpha: 1).cgColor
            c.layer.zPosition = 0
            c.image.layer.zPosition = -1
            if c.id != asset.localIdentifier {
                if let r = c.request { images.cancelImageRequest(r) }
                c.id = asset.localIdentifier
                c.image.image = nil
                c.image.backgroundColor = DeskPalette.chosen
                c.length.text = asset.mediaType == .video ? Self.time(asset.duration) : nil
                let o = PHImageRequestOptions()
                o.deliveryMode = .opportunistic
                o.resizeMode = .fast
                o.isNetworkAccessAllowed = true
                let side = max(c.bounds.width * scale, 120), id = c.id
                c.request = images.requestImage(for: asset, targetSize: CGSize(width: side, height: side), contentMode: .aspectFill, options: o) { [weak c] image, _ in
                    if let c, c.id == id, let image { c.image.image = image }
                }
            }
            c.length.font = .systemFont(ofSize: 11 * k, weight: .semibold)
            c.length.frame = CGRect(x: 4 * k, y: c.bounds.height - 18 * k, width: c.bounds.width - 9 * k, height: 14 * k)
        }
    }

    private static func time(_ s: TimeInterval) -> String {
        let t = Int(s.rounded())
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }

    private func layoutAlone() {
        let p = photos
        guard let i = p.open, let assets = p.assets, i < assets.count else {
            alone.isHidden = true
            clear()
            return
        }
        alone.isHidden = false
        picture.frame = alone.bounds
        playerLayer?.frame = alone.bounds
        let asset = assets.object(at: i)
        guard shown != asset.localIdentifier else { return }
        clear()
        let id = asset.localIdentifier
        shown = id
        let o = PHImageRequestOptions()
        o.deliveryMode = .opportunistic
        o.isNetworkAccessAllowed = true
        let scale = max(traitCollection.displayScale, 1)
        waiting = images.requestImage(for: asset, targetSize: CGSize(width: alone.bounds.width * scale, height: alone.bounds.height * scale),
                                      contentMode: .aspectFit, options: o) { [weak self] image, _ in
            MainActor.assumeIsolated { if let self, self.shown == id, let image { self.picture.image = image } }
        }
        guard asset.mediaType == .video else { return }
        let v = PHVideoRequestOptions()
        v.isNetworkAccessAllowed = true
        images.requestPlayerItem(forVideo: asset, options: v) { [weak self] item, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.shown == id, let item else { return }
                    let player = AVPlayer(playerItem: item), layer = AVPlayerLayer(player: player)
                    layer.frame = self.alone.bounds
                    layer.videoGravity = .resizeAspect
                    self.alone.layer.addSublayer(layer)
                    self.player = player
                    self.playerLayer = layer
                    player.play()
                }
            }
        }
    }

    private func clear() {
        if let waiting { images.cancelImageRequest(waiting) }
        waiting = nil
        shown = nil
        picture.image = nil
        player?.pause()
        player = nil
        playerLayer?.removeFromSuperlayer()
        playerLayer = nil
    }

    private func playOrPause() {
        guard let player else { return }
        if player.timeControlStatus == .paused {
            if let item = player.currentItem, item.currentTime() >= item.duration { player.seek(to: .zero) }
            player.play()
        } else {
            player.pause()
        }
    }

    override func willMove(toWindow w: UIWindow?) {
        super.willMove(toWindow: w)
        if w == nil { clear() }
    }

    override func draw(_ rect: CGRect) {
        let k = self.k, p = photos
        func R(_ r: CGRect) -> CGRect { CGRect(x: r.minX * k, y: r.minY * k, width: r.width * k, height: r.height * k) }
        func font(_ size: CGFloat, _ weight: UIFont.Weight) -> UIFont { .systemFont(ofSize: size * k, weight: weight) }
        func symbol(_ name: String, _ size: CGFloat, _ color: UIColor, at c: CGPoint) {
            guard let s = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size * k, weight: .medium))?
                .withTintColor(color, renderingMode: .alwaysOriginal) else { return }
            s.draw(at: CGPoint(x: c.x - s.size.width / 2, y: c.y - s.size.height / 2))
        }
        let ink = DeskPalette.ink, grey = DeskPalette.grey, blue = UIColor(red: 0.039, green: 0.518, blue: 1, alpha: 1)
        let line = max(1, 0.5 * k)
        DeskPalette.window.setFill()
        UIRectFill(bounds)
        DeskPalette.sidebar.setFill()
        UIRectFill(CGRect(x: 0, y: 0, width: BureauPhotos.sidebarWidth * k, height: bounds.height))
        DeskDraw.toolbar(CGRect(x: BureauPhotos.sidebarWidth * k, y: 0, width: bounds.width, height: BureauPhotos.toolbarHeight * k),
                         front: BureauHub.shared.focused?.kind == .photos, scrolled: p.scroll > 0, k: k)
        DeskPalette.hairline.setFill()
        UIRectFill(CGRect(x: BureauPhotos.sidebarWidth * k - line, y: 0, width: line, height: bounds.height))

        let cut = NSMutableParagraphStyle()
        cut.lineBreakMode = .byTruncatingTail
        for (i, a) in p.albums.enumerated() {
            let r = R(p.albumRow(i))
            if i == 1 {
                (DeskText.t("Albums") as NSString).draw(at: CGPoint(x: r.minX + 8 * k, y: r.minY - 22 * k),
                                                        withAttributes: [.font: font(11, .semibold), .foregroundColor: grey])
            }
            if i == p.album {
                DeskPalette.chosen.setFill()
                UIBezierPath(roundedRect: r, cornerRadius: 8 * k).fill()
            }
            symbol(a.symbol, 12.5, blue, at: CGPoint(x: r.minX + 19 * k, y: r.midY))
            (a.title as NSString).draw(in: CGRect(x: r.minX + 36 * k, y: r.midY - 8.5 * k, width: r.width - 42 * k, height: 18 * k),
                                       withAttributes: [.font: font(13, .regular), .foregroundColor: ink, .paragraphStyle: cut])
        }

        // The toolbar: back when a picture is alone, what is shown, and the copy's button.
        var x = (BureauPhotos.sidebarWidth + 18) * k
        if p.open != nil {
            let b = R(p.back)
            DeskDraw.capsule(b, k: k)
            symbol("chevron.left", 16, ink, at: CGPoint(x: b.midX, y: b.midY))
            x = b.maxX + 12 * k
        }
        var title = p.albums.indices.contains(p.album) ? p.albums[p.album].title : DeskText.t("Photos")
        if let i = p.open, let date = p.assets?.object(at: i).creationDate {
            title = date.formatted(Date.FormatStyle(date: .long, time: .shortened, locale: DeskText.locale))
        } else if p.count > 0 {
            title += "  ·  " + p.count.formatted(.number.locale(DeskText.locale))
        }
        (title as NSString).draw(at: CGPoint(x: x, y: BureauPhotos.toolbarHeight * k / 2 - 9.5 * k), withAttributes: [.font: font(15, .semibold), .foregroundColor: ink])
        if p.current != nil {
            let b = R(p.copyButton)
            DeskDraw.capsule(b, k: k)
            let a: [NSAttributedString.Key: Any] = [.font: font(12.5, .medium), .foregroundColor: p.copying ? grey : ink]
            let words = (p.copying ? "…" : DeskText.t("Copy to Downloads")) as NSString, sz = words.size(withAttributes: a)
            words.draw(at: CGPoint(x: b.midX - sz.width / 2, y: b.midY - sz.height / 2), withAttributes: a)
        }
        guard p.answered, !p.allowed || p.count == 0 else { return }
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        let g = R(p.grid), words = DeskText.t(p.allowed ? "photos.empty" : "photos.denied") as NSString
        words.draw(with: CGRect(x: g.minX + 40 * k, y: g.midY - 30 * k, width: g.width - 80 * k, height: 80 * k), options: [.usesLineFragmentOrigin],
                   attributes: [.font: font(14, .regular), .foregroundColor: grey, .paragraphStyle: para], context: nil)
    }
}
