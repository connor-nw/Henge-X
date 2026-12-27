// SPDX-License-Identifier: GPL-2.0-or-later
import UIKit

/// What the desk's windows share, drawn as macOS 27 has it (measured on a Mac, 2026-12-27): a toolbar's capsules, back
/// and forward, a search field, a switch, a menu's button. In the window's own points, `k` of them per desk point.
@MainActor
enum DeskDraw {
    /// A toolbar over the content: one with it in the window in front, a shade apart with a line under it in the others
    /// or once the content goes under it.
    static func toolbar(_ r: CGRect, front: Bool, scrolled: Bool, k: CGFloat) {
        guard !front || scrolled else {
            DeskPalette.window.setFill()
            UIRectFill(r)
            return
        }
        let thin = max(0.5, 0.5 * k)
        DeskPalette.toolbar.setFill()
        UIRectFill(r)
        DeskPalette.hairline.setFill()
        UIRectFill(CGRect(x: r.minX, y: r.maxY - thin, width: r.width, height: thin))
    }

    static func capsule(_ r: CGRect, k: CGFloat) {
        let path = UIBezierPath(roundedRect: r, cornerRadius: r.height / 2), ctx = UIGraphicsGetCurrentContext()
        ctx?.saveGState()
        ctx?.setShadow(offset: CGSize(width: 0, height: 1 * k), blur: 5 * k, color: UIColor(white: 0, alpha: DeskPalette.dark ? 0.22 : 0.10).cgColor)
        DeskPalette.capsule.setFill()
        path.fill()
        ctx?.restoreGState()
        let w = max(0.5, 0.5 * k), rim = UIBezierPath(roundedRect: r.insetBy(dx: w / 2, dy: w / 2), cornerRadius: r.height / 2)
        DeskPalette.capsuleRim.setStroke()
        rim.lineWidth = w
        rim.stroke()
    }

    /// The two arrows and the line between them, in their capsule.
    static func navigation(_ b: CGRect, _ f: CGRect, back: Bool, forward: Bool, k: CGFloat) {
        let ink = DeskPalette.ink
        symbol("chevron.left", 16 * k, .medium, ink.withAlphaComponent(back ? 0.9 : 0.3), at: CGPoint(x: b.midX - 0.5 * k, y: b.midY))
        symbol("chevron.right", 16 * k, .medium, ink.withAlphaComponent(forward ? 0.9 : 0.3), at: CGPoint(x: f.midX + 0.5 * k, y: f.midY))
        ink.withAlphaComponent(0.18).setFill()
        UIBezierPath(rect: CGRect(x: b.maxX - 0.5 * k, y: b.midY - 10 * k, width: max(0.75, 0.75 * k), height: 20 * k)).fill()
    }

    static func search(_ r: CGRect, text: String, editing: Bool, k: CGFloat, toolbar: Bool = false) {
        if toolbar { capsule(r, k: k) } else {
            DeskPalette.searchField.setFill()
            UIBezierPath(roundedRect: r, cornerRadius: r.height / 2).fill()
        }
        if editing {
            DeskPalette.accent.withAlphaComponent(0.7).setStroke()
            let ring = UIBezierPath(roundedRect: r.insetBy(dx: -1 * k, dy: -1 * k), cornerRadius: r.height / 2 + k)
            ring.lineWidth = 2.5 * k
            ring.stroke()
        }
        let ink = DeskPalette.ink, faint = ink.withAlphaComponent(0.6)
        symbol("magnifyingglass", 13 * k, .medium, ink.withAlphaComponent(0.8), at: CGPoint(x: r.minX + (toolbar ? 18 : 15) * k, y: r.midY))
        let font = UIFont.systemFont(ofSize: 13 * k), x = r.minX + (toolbar ? 33 : 28) * k
        let words = text.isEmpty ? (editing ? "" : DeskText.t("Search")) : text
        let a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: text.isEmpty ? faint : ink]
        (words as NSString).draw(with: CGRect(x: x, y: r.midY - font.lineHeight / 2, width: max(r.maxX - x - 12 * k, 0), height: font.lineHeight),
                                 options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: a, context: nil)
        if editing {
            let w = min((words as NSString).size(withAttributes: a).width, r.maxX - x - 12 * k)
            DeskPalette.accent.setFill()
            UIBezierPath(rect: CGRect(x: x + w + 1 * k, y: r.midY - 8 * k, width: 1.5 * k, height: 16 * k)).fill()
        }
    }

    /// A switch, 36 by 16.
    static func toggle(_ r: CGRect, on: Bool, k: CGFloat) {
        (on ? DeskPalette.accent : DeskPalette.ink.withAlphaComponent(0.16)).setFill()
        UIBezierPath(roundedRect: r, cornerRadius: r.height / 2).fill()
        let w = 21 * k, knob = CGRect(x: on ? r.maxX - w - 1 * k : r.minX + 1 * k, y: r.minY + 1 * k, width: w, height: r.height - 2 * k)
        let ctx = UIGraphicsGetCurrentContext()
        ctx?.saveGState()
        ctx?.setShadow(offset: CGSize(width: 0, height: 0.5 * k), blur: 2 * k, color: UIColor(white: 0, alpha: 0.25).cgColor)
        UIColor.white.setFill()
        UIBezierPath(roundedRect: knob, cornerRadius: knob.height / 2).fill()
        ctx?.restoreGState()
    }

    static func symbol(_ name: String, _ size: CGFloat, _ weight: UIImage.SymbolWeight, _ color: UIColor, at c: CGPoint) {
        guard let s = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: weight))?
            .withTintColor(color, renderingMode: .alwaysOriginal) else { return }
        s.draw(at: CGPoint(x: c.x - s.size.width / 2, y: c.y - s.size.height / 2))
    }
}
