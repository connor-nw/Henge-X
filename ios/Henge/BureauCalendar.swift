// SPDX-License-Identifier: GPL-2.0-or-later
import EventKit
import GameController
import UIKit

/// The iPhone's calendars and reminders in a window of the desk (EventKit: every account of the iPhone, iCloud and
/// Google alike), laid out as Calendar on a Mac: the month, and at the left the chosen day's events and the reminders
/// still to do. A double click on a day or + adds an event or a reminder, its time written in its name ("Dentist
/// 14:30"); a click on an event shows it, with a button to delete it; a reminder's circle ticks it. The desk gives it
/// its clicks, scrolls and keys, in the window's points from its top left.
@MainActor
final class BureauCalendar {
    static let toolbarHeight: CGFloat = 52
    static let sidebarWidth: CGFloat = 250
    /// Under the toolbar, the month's name in large letters and Today, as on a Mac; then the days' names.
    static let headerHeight: CGFloat = 46
    static let weekdayHeight: CGFloat = 26
    static let chip: CGFloat = 17

    /// What is being added.
    struct Draft {
        var text = ""
        var reminder = false
    }

    private let store = EKEventStore()
    private(set) var started = false
    private(set) var answered = false
    private(set) var eventsOpen = false, remindersOpen = false
    /// The first day of the month shown.
    private(set) var month = Date()
    private(set) var day = Date()
    private(set) var days: [Date] = []
    private(set) var events: [Date: [EKEvent]] = [:]
    private(set) var reminders: [EKReminder] = []
    private(set) var shown: EKEvent?
    private var shownAt = CGPoint.zero
    /// Delete was pressed once for the event shown.
    private(set) var deleting = false
    private(set) var draft: Draft?
    private(set) var scroll: CGFloat = 0
    private var raisedKeyboard = false
    private var size = CGSize(width: 980, height: 600)
    var onChange: (() -> Void)?

    var calendar: Calendar {
        var c = Calendar.current
        c.locale = DeskText.locale
        return c
    }

    func start() {
        today()
        load()
        guard !started else { return }
        started = true
        Task {
            eventsOpen = (try? await store.requestFullAccessToEvents()) ?? false
            remindersOpen = (try? await store.requestFullAccessToReminders()) ?? false
            answered = true
            BureauHub.log("Calendar: events \(eventsOpen ? "open" : "closed"), reminders \(remindersOpen ? "open" : "closed")")
            NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.load() }
            }
            load()
        }
    }

    func stop() {
        endDraft()
        shown = nil
        if !eventsOpen && !remindersOpen {
            started = false
            answered = false
        }
    }

    private func today() {
        day = calendar.startOfDay(for: Date())
        month = calendar.dateInterval(of: .month, for: day)?.start ?? day
    }

    private func load() {
        let c = calendar
        let lead = (c.component(.weekday, from: month) - c.firstWeekday + 7) % 7
        let first = c.date(byAdding: .day, value: -lead, to: month) ?? month
        let length = c.range(of: .day, in: .month, for: month)?.count ?? 30
        days = (0..<((lead + length + 6) / 7 * 7)).compactMap { c.date(byAdding: .day, value: $0, to: first) }
        events = [:]
        if eventsOpen, let from = days.first, let last = days.last, let to = c.date(byAdding: .day, value: 1, to: last) {
            for e in store.events(matching: store.predicateForEvents(withStart: from, end: to, calendars: nil)) {
                guard let start = e.startDate, let end = e.endDate else { continue }
                for d in days {
                    let next = c.date(byAdding: .day, value: 1, to: d) ?? d
                    if start < next, end > d || (start == end && start >= d) { events[d, default: []].append(e) }
                }
            }
            for d in events.keys {
                events[d]?.sort { $0.isAllDay != $1.isAllDay ? $0.isAllDay : $0.startDate < $1.startDate }
            }
        }
        onChange?()
        guard remindersOpen else { return }
        store.fetchReminders(matching: store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)) { list in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let far = Date.distantFuture
                    self.reminders = (list ?? []).sorted {
                        ($0.dueDateComponents?.date ?? far, $0.creationDate ?? far) < ($1.dueDateComponents?.date ?? far, $1.creationDate ?? far)
                    }
                    self.onChange?()
                }
            }
        }
    }

    // MARK: layout, in the window's points from its top left

    var grid: CGRect {
        let top = Self.toolbarHeight + Self.headerHeight + Self.weekdayHeight
        return CGRect(x: Self.sidebarWidth, y: top, width: max(size.width - Self.sidebarWidth, 7), height: max(size.height - top, 6))
    }

    func cell(_ i: Int) -> CGRect {
        let g = grid, w = g.width / 7, h = g.height / CGFloat(max(days.count / 7, 1))
        return CGRect(x: g.minX + CGFloat(i % 7) * w, y: g.minY + CGFloat(i / 7) * h, width: w, height: h)
    }

    /// How many events a day has room for, under its number.
    var chips: Int { max(Int((cell(0).height - 24) / Self.chip), 0) }

    func chipFrame(_ n: Int, in cell: CGRect) -> CGRect {
        CGRect(x: cell.minX + 3, y: cell.minY + 23 + CGFloat(n) * Self.chip, width: cell.width - 6, height: Self.chip - 2)
    }

    static let row: CGFloat = 38
    enum Row {
        case title(String, CGRect)
        case event(EKEvent, CGRect)
        case reminder(EKReminder, CGRect)
        case note(String, CGRect)
    }

    /// The left column, before scrolling: the day's events, then the reminders.
    func rows() -> [Row] {
        var out: [Row] = [], y = Self.toolbarHeight + 12
        let x: CGFloat = 14, w = Self.sidebarWidth - 28
        func add(_ h: CGFloat) -> CGRect {
            defer { y += h }
            return CGRect(x: x, y: y, width: w, height: h)
        }
        let name = day.formatted(Date.FormatStyle(locale: DeskText.locale).weekday(.wide).day().month(.wide))
        out.append(.title(name.prefix(1).uppercased() + name.dropFirst(), add(26)))
        let list = events[day] ?? []
        if list.isEmpty { out.append(.note(DeskText.t("calendar.free"), add(26))) }
        for e in list { out.append(.event(e, add(Self.row))) }
        y += 14
        out.append(.title(DeskText.t("Reminders"), add(26)))
        if reminders.isEmpty { out.append(.note(DeskText.t("calendar.nothing"), add(26))) }
        for r in reminders.prefix(200) { out.append(.reminder(r, add(Self.row))) }
        rowsHeight = y + 12
        return out
    }
    private var rowsHeight: CGFloat = 0

    private var right: CGFloat { size.width - 12 }
    var next: CGRect { CGRect(x: right - 25, y: Self.toolbarHeight + 9, width: 25, height: 25) }
    var todayButton: CGRect { CGRect(x: next.minX - 102, y: next.minY, width: 102, height: 25) }
    var previous: CGRect { CGRect(x: todayButton.minX - 25, y: next.minY, width: 25, height: 25) }
    var plus: CGRect { CGRect(x: Self.sidebarWidth + 9, y: 8, width: 36, height: 36) }

    var sheet: CGRect { CGRect(x: ((size.width - 380) / 2).rounded(), y: Self.toolbarHeight + 14, width: 380, height: 128) }
    var draftField: CGRect { CGRect(x: sheet.minX + 16, y: sheet.minY + 50, width: sheet.width - 32, height: 30) }
    var draftKinds: [CGRect] { (0..<2).map { CGRect(x: sheet.minX + 16 + CGFloat($0) * 116, y: sheet.minY + 14, width: 112, height: 26) } }
    var addButton: CGRect { CGRect(x: sheet.maxX - 16 - 96, y: sheet.maxY - 38, width: 96, height: 26) }
    var cancelButton: CGRect { CGRect(x: addButton.minX - 104, y: addButton.minY, width: 96, height: 26) }

    /// The event shown: a card beside where it was clicked.
    var card: CGRect {
        let w: CGFloat = 270, h: CGFloat = 138
        return CGRect(x: min(max(shownAt.x + 12, 8), max(size.width - w - 8, 8)), y: min(max(shownAt.y - 30, Self.toolbarHeight + 6), max(size.height - h - 8, 0)),
                      width: w, height: h)
    }
    var deleteButton: CGRect { CGRect(x: card.maxX - 12 - 150, y: card.maxY - 36, width: 150, height: 26) }

    func resize(_ s: CGSize) { size = s }

    func isControl(at p: CGPoint) -> Bool {
        p.y >= Self.toolbarHeight + Self.headerHeight || p.x < Self.sidebarWidth && p.y >= Self.toolbarHeight || [plus, previous, todayButton, next].contains { $0.insetBy(dx: -3, dy: -3).contains(p) }
    }

    // MARK: input

    func mouse(_ type: Int32, at p: CGPoint, double: Bool) {
        guard type == 1 else { return }
        defer { onChange?() }
        if draft != nil {
            for (i, r) in draftKinds.enumerated() where r.contains(p) { draft?.reminder = i == 1 }
            if addButton.contains(p) { addDraft() } else if cancelButton.contains(p) || !sheet.contains(p) { endDraft() }
            return
        }
        if let e = shown {
            if card.contains(p) {
                if deleteButton.contains(p), e.calendar.allowsContentModifications {
                    if deleting { remove(e) } else { deleting = true }
                }
                return
            }
            shown = nil
            deleting = false
        }
        if plus.contains(p) { beginDraft(); return }
        if previous.contains(p) { move(-1); return }
        if next.contains(p) { move(1); return }
        if todayButton.contains(p) {
            today()
            load()
            return
        }
        guard p.y > Self.toolbarHeight else { return }
        if p.x < Self.sidebarWidth {
            let c = CGPoint(x: p.x, y: p.y + scroll)
            for r in rows() {
                switch r {
                case .event(let e, let f) where f.contains(c): show(e, at: p)
                case .reminder(let r, let f) where f.contains(c) && c.x < f.minX + 30: finish(r)
                default: break
                }
            }
            return
        }
        guard let i = days.indices.first(where: { cell($0).contains(p) }) else { return }
        day = days[i]
        scroll = 0
        let list = events[day] ?? [], room = chips
        for (n, e) in list.enumerated() where n < (list.count > room ? room - 1 : room) && chipFrame(n, in: cell(i)).contains(p) {
            show(e, at: p)
            return
        }
        if double { beginDraft() }
    }

    private func move(_ n: Int) {
        month = calendar.date(byAdding: .month, value: n, to: month) ?? month
        day = month
        scroll = 0
        load()
    }

    private func show(_ e: EKEvent, at p: CGPoint) {
        shown = e
        shownAt = p
        deleting = false
    }

    func scroll(at p: CGPoint, by dy: CGFloat) {
        guard p.x < Self.sidebarWidth, draft == nil else { return }
        _ = rows()
        scroll = min(max(scroll + dy, 0), max(rowsHeight - size.height, 0))
        onChange?()
    }

    func key(_ down: Bool, code: UInt16, chars: String) {
        guard down else { return }
        defer { onChange?() }
        guard var d = draft else {
            switch code {
            case 53: shown = nil
            case 123: move(-1)
            case 124: move(1)
            default: break
            }
            return
        }
        switch code {
        case 53: endDraft()
        case 36, 76: addDraft()
        case 48:
            d.reminder.toggle()
            draft = d
        case 51:
            if !d.text.isEmpty { d.text.removeLast() }
            draft = d
        default:
            d.text += String(chars.unicodeScalars.filter { $0.value >= 32 && $0.value != 127 && !(0xF700...0xF8FF).contains($0.value) })
            draft = d
        }
    }

    // MARK: adding, ticking, deleting

    private func beginDraft() {
        guard eventsOpen || remindersOpen else { return }
        draft = Draft(reminder: !eventsOpen)
        // The phone's keyboard comes up in touch mode when none is paired, as for the browser's address.
        raisedKeyboard = !UserDefaults.standard.bool(forKey: MacScreenUIView.trackpadKey) && GCKeyboard.coalesced == nil
        MacScreenHub.shared.view?.takeKeyboard(soft: raisedKeyboard)
    }

    private func endDraft() {
        guard draft != nil else { return }
        draft = nil
        if raisedKeyboard { MacScreenHub.shared.view?.takeKeyboard(soft: false) }
        raisedKeyboard = false
    }

    /// "Dentist 14:30", "Dentiste 14h30", "Dentiste 14h": the name and the time in it.
    static func parse(_ text: String) -> (title: String, hour: Int, minute: Int)? {
        guard let r = try? NSRegularExpression(pattern: "(?<![\\d:])([01]?\\d|2[0-3])(?::([0-5]\\d)|h([0-5]\\d)?)(?![\\d\\p{L}])", options: .caseInsensitive),
              let m = r.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        let s = text as NSString
        func number(_ i: Int) -> Int? { m.range(at: i).location == NSNotFound ? nil : Int(s.substring(with: m.range(at: i))) }
        let title = s.replacingCharacters(in: m.range, with: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return (title, number(1) ?? 0, number(2) ?? number(3) ?? 0)
    }

    private func addDraft() {
        guard let d = draft else { return }
        let text = d.text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        let time = Self.parse(text), title = time.map { $0.title.isEmpty ? text : $0.title } ?? text
        let start = time.flatMap { calendar.date(bySettingHour: $0.hour, minute: $0.minute, second: 0, of: day) }
        do {
            if d.reminder {
                guard remindersOpen, let list = store.defaultCalendarForNewReminders() else { return }
                let r = EKReminder(eventStore: store)
                r.title = title
                r.calendar = list
                r.dueDateComponents = calendar.dateComponents(start == nil ? [.year, .month, .day] : [.year, .month, .day, .hour, .minute], from: start ?? day)
                if let start { r.addAlarm(EKAlarm(absoluteDate: start)) }
                try store.save(r, commit: true)
            } else {
                guard eventsOpen, let list = store.defaultCalendarForNewEvents else { return }
                let e = EKEvent(eventStore: store)
                e.title = title
                e.calendar = list
                e.isAllDay = start == nil
                e.startDate = start ?? day
                e.endDate = start?.addingTimeInterval(3600) ?? day
                try store.save(e, span: .thisEvent, commit: true)
            }
            BureauHub.log("Calendar: \(d.reminder ? "a reminder" : "an event") added")
            endDraft()
            load()
        } catch {
            BureauHub.log("Calendar: couldn't add: \(error.localizedDescription)")
        }
    }

    private func finish(_ r: EKReminder) {
        r.isCompleted = true
        do {
            try store.save(r, commit: true)
            BureauHub.log("Calendar: a reminder ticked")
        } catch {
            BureauHub.log("Calendar: couldn't tick: \(error.localizedDescription)")
        }
        load()
    }

    /// Only the day clicked, for an event that repeats.
    private func remove(_ e: EKEvent) {
        do {
            try store.remove(e, span: .thisEvent, commit: true)
            BureauHub.log("Calendar: an event deleted")
        } catch {
            BureauHub.log("Calendar: couldn't delete: \(error.localizedDescription)")
        }
        shown = nil
        deleting = false
        load()
    }
}

/// Its window, drawn.
final class BureauCalendarView: UIView {
    private var model: BureauCalendar { BureauHub.shared.calendar }
    private static var blue: UIColor { DeskPalette.accent }
    private static let red = UIColor(red: 1, green: 0.27, blue: 0.23, alpha: 1)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        contentMode = .redraw
        isOpaque = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func refresh() { setNeedsDisplay() }

    /// A calendar's colour, brought towards the text's so that it is read on its own light tint.
    private static func tint(_ a: UIColor, _ b: UIColor) -> UIColor {
        var x: (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0), y = x
        a.getRed(&x.0, green: &x.1, blue: &x.2, alpha: &x.3)
        b.getRed(&y.0, green: &y.1, blue: &y.2, alpha: &y.3)
        return UIColor(red: x.0 * 0.65 + y.0 * 0.35, green: x.1 * 0.65 + y.1 * 0.35, blue: x.2 * 0.65 + y.2 * 0.35, alpha: 1)
    }

    override func draw(_ rect: CGRect) {
        let k = bounds.width / max(BureauHub.shared.entries.first { $0.kind == .calendar }?.frame.width ?? bounds.width, 1), m = model
        guard k > 0, bounds.width > 0 else { return }
        m.resize(CGSize(width: bounds.width / k, height: bounds.height / k))
        let ink = DeskPalette.ink, grey = DeskPalette.grey, line = max(1, 0.5 * k), locale = DeskText.locale, c = m.calendar
        func R(_ r: CGRect) -> CGRect { CGRect(x: r.minX * k, y: r.minY * k, width: r.width * k, height: r.height * k) }
        func text(_ s: String, _ r: CGRect, _ size: CGFloat, _ weight: UIFont.Weight = .regular, _ color: UIColor, _ align: NSTextAlignment = .left) {
            let p = NSMutableParagraphStyle()
            p.lineBreakMode = .byTruncatingTail
            p.alignment = align
            let f = UIFont.systemFont(ofSize: size * k, weight: weight), h = ceil(f.lineHeight), q = R(r)
            (s as NSString).draw(in: CGRect(x: q.minX, y: q.midY - h / 2, width: q.width, height: h + 1),
                                 withAttributes: [.font: f, .foregroundColor: color, .paragraphStyle: p])
        }
        func fill(_ r: CGRect, _ color: UIColor, _ radius: CGFloat = 0) {
            color.setFill()
            UIBezierPath(roundedRect: R(r), cornerRadius: radius * k).fill()
        }
        func time(_ d: Date) -> String { d.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale)) }
        let ctx = UIGraphicsGetCurrentContext()

        DeskPalette.window.setFill()
        UIRectFill(bounds)

        // The month.
        let symbols = c.shortStandaloneWeekdaySymbols
        for i in 0..<7 {
            let w = m.grid.width / 7
            text(symbols[(i + c.firstWeekday - 1) % 7], CGRect(x: m.grid.minX + CGFloat(i) * w, y: BureauCalendar.toolbarHeight + BureauCalendar.headerHeight, width: w - 8, height: BureauCalendar.weekdayHeight),
                 14, .regular, [1, 7].contains((i + c.firstWeekday - 1) % 7 + 1) ? grey : ink, .right)
        }
        for (i, d) in m.days.enumerated() {
            let r = m.cell(i), inside = c.isDate(d, equalTo: m.month, toGranularity: .month)
            if c.isDateInWeekend(d) { fill(r, DeskPalette.ink.withAlphaComponent(0.035)) }
            if d == m.day { fill(r, Self.blue.withAlphaComponent(0.10)) }
            DeskPalette.line.setFill()
            let q = R(r)
            UIRectFill(CGRect(x: q.minX, y: q.minY, width: q.width, height: line))
            if i % 7 > 0 { UIRectFill(CGRect(x: q.minX, y: q.minY, width: line, height: q.height)) }
            let number = CGRect(x: r.maxX - 28, y: r.minY + 3, width: 23, height: 18)
            let now = c.isDateInToday(d)
            if now { fill(CGRect(x: number.midX - 11, y: number.midY - 10.5, width: 22, height: 22), Self.red, 11) }
            text("\(c.component(.day, from: d))", number, 14, now ? .semibold : .regular, now ? .white : inside ? ink : grey.withAlphaComponent(0.6), .center)
            let list = m.events[d] ?? [], room = m.chips, count = list.count > room ? max(room - 1, 0) : list.count
            for n in 0..<count {
                let e = list[n], f = m.chipFrame(n, in: r), color = UIColor(cgColor: e.calendar.cgColor)
                if e.isAllDay {
                    fill(f, color.withAlphaComponent(inside ? 0.32 : 0.16), 7.5)
                    fill(CGRect(x: f.minX + 4, y: f.midY - 3, width: 6, height: 6), color, 3)
                    text(e.title ?? "", CGRect(x: f.minX + 14, y: f.minY, width: f.width - 18, height: f.height), 11, .regular,
                         Self.tint(color, ink).withAlphaComponent(inside ? 1 : 0.6))
                } else {
                    let room: CGFloat = f.width > 120 ? 38 : 0
                    fill(CGRect(x: f.minX, y: f.midY - 6, width: 3.5, height: 12), color, 1.75)
                    text(e.title ?? "", CGRect(x: f.minX + 8, y: f.minY, width: f.width - 8 - room, height: f.height), 11, .regular, inside ? ink : grey)
                    if room > 0 { text(time(e.startDate), CGRect(x: f.maxX - room, y: f.minY, width: room - 2, height: f.height), 10, .regular, grey, .right) }
                }
            }
            if list.count > count, room > 0 { text("+\(list.count - count)", m.chipFrame(count, in: r).insetBy(dx: 5, dy: 0), 10.5, .medium, grey) }
        }

        // The day and the reminders, scrolled.
        fill(CGRect(x: 0, y: 0, width: BureauCalendar.sidebarWidth, height: bounds.height / k), DeskPalette.sidebar)
        ctx?.saveGState()
        UIRectClip(R(CGRect(x: 0, y: BureauCalendar.toolbarHeight, width: BureauCalendar.sidebarWidth, height: bounds.height / k)))
        ctx?.translateBy(x: 0, y: -m.scroll * k)
        for row in m.rows() {
            switch row {
            case .title(let s, let f): text(s, f, 13, .bold, ink)
            case .note(let s, let f): text(s, f, 12, .regular, grey)
            case .event(let e, let f):
                fill(CGRect(x: f.minX, y: f.minY + 3, width: 3, height: f.height - 6), UIColor(cgColor: e.calendar.cgColor), 1.5)
                text(e.title ?? "", CGRect(x: f.minX + 11, y: f.minY + 2, width: f.width - 11, height: 17), 12.5, .medium, ink)
                text(e.isAllDay ? DeskText.t("All day") : time(e.startDate) + " – " + time(e.endDate),
                     CGRect(x: f.minX + 11, y: f.minY + 19, width: f.width - 11, height: 15), 11, .regular, grey)
            case .reminder(let r, let f):
                UIColor(cgColor: r.calendar.cgColor).setStroke()
                let ring = UIBezierPath(ovalIn: R(CGRect(x: f.minX + 1, y: f.minY + 5, width: 16, height: 16)))
                ring.lineWidth = 1.5 * k
                ring.stroke()
                let due = r.dueDateComponents.flatMap { c.date(from: $0) }
                text(r.title ?? "", CGRect(x: f.minX + 26, y: f.minY + (due == nil ? 5 : 2), width: f.width - 26, height: 17), 12.5, .regular, ink)
                if let due {
                    let timed = r.dueDateComponents?.hour != nil
                    let when = due.formatted(Date.FormatStyle(date: .abbreviated, time: timed ? .shortened : .omitted, locale: locale))
                    let late = timed ? due < Date() : due < c.startOfDay(for: Date())
                    text(when, CGRect(x: f.minX + 26, y: f.minY + 19, width: f.width - 26, height: 15), 11, .regular, late ? Self.red : grey)
                }
            }
        }
        ctx?.restoreGState()
        DeskPalette.line.setFill()
        UIRectFill(CGRect(x: BureauCalendar.sidebarWidth * k - line, y: 0, width: line, height: bounds.height))

        // The toolbar.
        let name = m.month.formatted(Date.FormatStyle(locale: locale).month(.wide).year())
        text(name.prefix(1).uppercased() + name.dropFirst(), CGRect(x: BureauCalendar.sidebarWidth + 15, y: BureauCalendar.toolbarHeight + 3, width: max(m.previous.minX - BureauCalendar.sidebarWidth - 26, 0), height: 38), 28, .bold, ink)
        func button(_ r: CGRect, _ s: String) {
            fill(r, DeskPalette.chosen, r.height / 2)
            text(s, r, 12.5, .medium, ink, .center)
        }
        func symbol(_ r: CGRect, _ s: String) {
            fill(r, DeskPalette.chosen, r.height / 2)
            guard let i = UIImage(systemName: s, withConfiguration: UIImage.SymbolConfiguration(pointSize: 12.5 * k, weight: .medium))?
                .withTintColor(ink, renderingMode: .alwaysOriginal) else { return }
            i.draw(at: CGPoint(x: r.midX * k - i.size.width / 2, y: r.midY * k - i.size.height / 2))
        }
        DeskDraw.capsule(R(m.plus), k: k)
        DeskDraw.symbol("plus", 16 * k, .regular, ink.withAlphaComponent(0.9), at: CGPoint(x: m.plus.midX * k, y: m.plus.midY * k))
        symbol(m.previous, "chevron.left")
        button(m.todayButton.insetBy(dx: 4, dy: 0), DeskText.t("Today"))
        symbol(m.next, "chevron.right")

        if m.answered, !m.eventsOpen {
            let g = m.grid
            text(DeskText.t("calendar.denied"), CGRect(x: g.minX + 20, y: g.midY - 12, width: g.width - 40, height: 24), 13, .medium, ink, .center)
        }

        func panel(_ r: CGRect) {
            ctx?.saveGState()
            ctx?.setShadow(offset: CGSize(width: 0, height: 6 * k), blur: 22 * k, color: UIColor(white: 0, alpha: 0.35).cgColor)
            fill(r, DeskPalette.dark ? UIColor(white: 0.22, alpha: 1) : .white, 12)
            ctx?.restoreGState()
        }
        if let e = m.shown {
            let r = m.card, w = r.width - 28
            panel(r)
            fill(CGRect(x: r.minX + 14, y: r.minY + 17, width: 9, height: 9), UIColor(cgColor: e.calendar.cgColor), 4.5)
            text(e.title ?? "", CGRect(x: r.minX + 30, y: r.minY + 11, width: w - 16, height: 20), 14, .semibold, ink)
            let date = (e.startDate ?? Date()).formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale))
            text(e.isAllDay ? date + ", " + DeskText.t("All day").lowercased() : date + ", " + time(e.startDate) + " – " + time(e.endDate),
                 CGRect(x: r.minX + 14, y: r.minY + 36, width: w, height: 18), 12, .regular, ink)
            text(e.location ?? "", CGRect(x: r.minX + 14, y: r.minY + 55, width: w, height: 18), 12, .regular, grey)
            text(e.calendar.title, CGRect(x: r.minX + 14, y: r.minY + 74, width: w, height: 18), 11, .regular, grey)
            if e.calendar.allowsContentModifications {
                fill(m.deleteButton, m.deleting ? Self.red : DeskPalette.chosen, 13)
                text(DeskText.t(m.deleting ? "Click again to delete" : "Delete"), m.deleteButton, 12, .medium, m.deleting ? .white : Self.red, .center)
            }
        }
        if let d = m.draft {
            panel(m.sheet)
            for (i, r) in m.draftKinds.enumerated() {
                let on = d.reminder == (i == 1)
                fill(r, on ? Self.blue : DeskPalette.chosen, 13)
                text(DeskText.t(i == 0 ? "Event" : "Reminder"), r, 12.5, .medium, on ? .white : ink, .center)
            }
            let when = m.day.formatted(Date.FormatStyle(locale: locale).day().month(.abbreviated))
            text(when, CGRect(x: m.sheet.maxX - 120, y: m.sheet.minY + 14, width: 104, height: 26), 12.5, .regular, grey, .right)
            fill(m.draftField, DeskPalette.searchField, 7)
            text(d.text.isEmpty ? DeskText.t("calendar.hint") : d.text + "|", m.draftField.insetBy(dx: 9, dy: 0), 13.5, .regular, d.text.isEmpty ? grey : ink)
            fill(m.cancelButton, DeskPalette.chosen, 13)
            text(DeskText.t("Cancel"), m.cancelButton, 12.5, .medium, ink, .center)
            fill(m.addButton, Self.blue, 13)
            text(DeskText.t("Add"), m.addButton, 12.5, .semibold, .white, .center)
        }
    }
}
