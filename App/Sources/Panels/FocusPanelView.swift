import AppKit
import IslandCore

/// Odak zamanlayıcısı (4 Aralık 2026 yeniden tasarım, iPhone Saat uygulamasındaki zamanlayıcı gibi): dururken solda
/// dakika çarkı, sağda "Başlat"; çalışırken solda büyük geri sayım ve bitiş saati, sağda "İptal" ile "Duraklat" (düğmenin
/// çevresindeki halka geçen süreyi gösterir, Core Animation ile akar). Kısa/uzun mola yok.
@MainActor
final class FocusPanelView: FlippedView, IslandPanel {
    private let timer: FocusTimer
    private let history: FocusHistoryStore
    private let summary: FocusSummaryView
    private let wheel: FocusMinuteWheel
    private let unit = TextLabel("dk odak", font: NSFont.systemFont(ofSize: 13, weight: .medium), color: Palette.secondary)
    private let countdown = TextLabel("", font: NSFont.monospacedDigitSystemFont(ofSize: 36, weight: .light))
    private let detail = TextLabel("", font: Fonts.caption, color: Palette.secondary)
    private let ring = TimeProgressLayerView(style: .ring(lineWidth: 2.5))
    private let main = CircleTextButton()
    private let cancel = CircleTextButton()
    private var wasIdle: Bool?
    private lazy var ticker = SecondTicker { [weak self] in self?.updateCountdown() }
    private lazy var observer = Observer(track: { [timer, history] in
        _ = timer.runState; _ = timer.minutes; _ = history.days
    }, apply: { [weak self] in self?.update() })

    init(timer: FocusTimer, history: FocusHistoryStore, haptics: @escaping () -> Bool = { false }) {
        self.timer = timer
        self.history = history
        summary = FocusSummaryView()
        wheel = FocusMinuteWheel(value: Int(timer.minutes), range: FocusTimer.minuteRange,
                                 rowHeight: IslandLayoutEngine.Focus.wheelRowHeight)
        super.init(frame: .zero)
        wantsLayer = true
        wheel.onCommit = { [timer] in timer.setMinutes(Double($0)) }
        wheel.onTick = {
            guard haptics() else { return }
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        main.action = { [timer] in timer.toggle() }
        cancel.action = { [timer] in timer.reset() }
        cancel.configure(title: "İptal", tint: nil)
        countdown.minimumScaleFactor = 0.7
        unit.setAccessibilityElement(false)
        [wheel, unit, countdown, detail, ring, cancel, main, summary].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    func didShow() { observer.start() }
    func didHide() { observer.stop(); ticker.stop() }

    private func update() {
        let idle = timer.runState == .idle
        if let wasIdle, wasIdle != idle, window != nil {
            // Çark ile geri sayım arasında kısa bir geçiş (tek seferlik katman geçişi).
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.2
            layer?.add(fade, forKey: "focusState")
        }
        wasIdle = idle
        wheel.set(value: Int(timer.minutes))
        for view in [wheel, unit, summary] as [NSView] { view.isHidden = !idle }
        if idle { summary.update(today: history.today(), week: history.week(), todayIndex: history.weekdayIndex()) }
        for view in [countdown, detail, ring, cancel] as [NSView] { view.isHidden = idle }
        switch timer.runState {
        case .idle: main.configure(title: "Başlat", tint: .systemGreen)
        case .running(let end):
            main.configure(title: "Duraklat", tint: .systemOrange)
            detail.set("Bitiş \(Self.clock.string(from: end))")
        case .paused: main.configure(title: "Sürdür", tint: .systemGreen); detail.set("Duraklatıldı")
        }
        ring.configure(timing: timer.progressTiming, tint: NSColor(FocusTimer.tint), track: .white.withAlphaComponent(0.14))
        let anchor: Date = if case .running(let end) = timer.runState { end } else { .now }
        ticker.set(running: timer.isRunning, anchor: anchor)
        updateCountdown()
        needsLayout = true
    }

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "tr_TR")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private func updateCountdown() {
        let remaining = timer.remaining(at: .now).rounded(.up)
        let text = remaining.clockString
        if text.count != countdown.stringValue.count { needsLayout = true }
        countdown.set(text)
        countdown.setAccessibilityLabel("\(FocusTimer.title), kalan \(text)")
    }

    override func layout() {
        super.layout()
        let f = IslandLayoutEngine.Focus.self
        let h = bounds.height
        let idle = timer.runState == .idle
        // Sol grup (çark ya da geri sayım) ile düğmeler panelde ortalanır; ada başlık yüzünden içerikten geniş açılabilir.
        // Dururken en sağda günün ve haftanın toplamı durur; üç sütun birlikte ortalanır.
        let gap: CGFloat = idle ? 20 : 36
        let summaryGap: CGFloat = 26
        let summaryWidth = idle ? FocusSummaryView.width + summaryGap : 0
        let buttons = idle ? f.ringSize : 2 * f.ringSize + f.buttonSpacing
        let maxText = max(bounds.width - buttons - gap, 0)
        let leftWidth: CGFloat
        if idle {
            leftWidth = f.wheelWidth + Spacing.s + unit.naturalWidth
        } else {
            let natural = max(countdown.naturalWidth, detail.naturalWidth)
            leftWidth = min(natural, maxText)
        }
        let x0 = max((bounds.width - leftWidth - gap - buttons - summaryWidth) / 2, 0)
        summary.frame = pixelRect(CGRect(x: x0 + leftWidth + gap + buttons + summaryGap, y: (h - FocusSummaryView.height) / 2,
                                         width: FocusSummaryView.width, height: FocusSummaryView.height))
        let ringFrame = CGRect(x: x0 + leftWidth + gap + buttons - f.ringSize, y: (h - f.ringSize) / 2,
                               width: f.ringSize, height: f.ringSize)
        let inset = (f.ringSize - f.buttonSize) / 2
        ring.frame = pixelRect(ringFrame)
        main.frame = pixelRect(ringFrame.insetBy(dx: inset, dy: inset))
        let cancelSlot = ringFrame.offsetBy(dx: -(f.ringSize + f.buttonSpacing), dy: 0)
        cancel.frame = pixelRect(cancelSlot.insetBy(dx: inset, dy: inset))
        wheel.frame = pixelRect(CGRect(x: x0, y: 0, width: f.wheelWidth, height: h))
        unit.frame = CGRect(x: x0 + f.wheelWidth + Spacing.s, y: (h - unit.lineHeight) / 2,
                            width: unit.naturalWidth, height: unit.lineHeight)
        let ch = countdown.fittedLineHeight(forWidth: leftWidth), dh = detail.lineHeight
        let top = (h - ch - dh) / 2
        countdown.frame = CGRect(x: x0, y: top, width: leftWidth, height: ch)
        detail.frame = CGRect(x: x0, y: top + ch, width: leftWidth, height: dh)
    }
}

/// Bugünün ve haftanın odak toplamı ile haftanın yedi günü. Yalnız kayıt değişince ya da panel açılınca güncellenir.
@MainActor
private final class FocusSummaryView: FlippedView {
    static let width: CGFloat = 112
    static let height: CGFloat = 80
    private let todayTitle = TextLabel("Bugün", font: Fonts.caption2, color: Palette.secondary)
    private let todayValue = TextLabel("", font: Fonts.numeric, alignment: .right)
    private let weekTitle = TextLabel("Bu hafta", font: Fonts.caption2, color: Palette.secondary)
    private let weekValue = TextLabel("", font: Fonts.numeric, alignment: .right)
    private let bars = (0..<7).map { _ in RoundedView(radius: 2, fill: Palette.track) }
    private var shares = [CGFloat](repeating: 0, count: 7)

    init() {
        super.init(frame: .zero)
        [todayTitle, todayValue, weekTitle, weekValue].forEach { $0.setAccessibilityElement(false); addSubview($0) }
        bars.forEach(addSubview)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(today: FocusHistoryRules.Day, week: [FocusHistoryRules.Day], todayIndex: Int) {
        let total = week.reduce(0) { $0 + $1.seconds }
        todayValue.set(FocusHistoryRules.text(today.seconds))
        weekValue.set(FocusHistoryRules.text(total))
        // Ölçek en az bir oturumdur (25 dk): birkaç saniyelik kayıt tam boy çubuk olmasın.
        let top = max(week.map(\.seconds).max() ?? 0, 25 * 60)
        for (index, bar) in bars.enumerated() {
            let seconds = week.indices.contains(index) ? week[index].seconds : 0
            shares[index] = CGFloat(seconds / top)
            bar.fill = seconds <= 0 ? Palette.track : index == todayIndex ? .systemOrange : NSColor.systemOrange.withAlphaComponent(0.55)
        }
        setAccessibilityLabel("Bugün \(todayValue.stringValue), \(today.sessions) oturum. Bu hafta \(weekValue.stringValue)")
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let line = max(todayTitle.lineHeight, todayValue.lineHeight)
        for (index, pair) in [(todayTitle, todayValue), (weekTitle, weekValue)].enumerated() {
            let y = CGFloat(index) * (line + 2)
            pair.0.frame = CGRect(x: 0, y: y + (line - pair.0.lineHeight) / 2, width: pair.0.naturalWidth, height: pair.0.lineHeight)
            let left = pair.0.naturalWidth + 4
            pair.1.frame = CGRect(x: left, y: y + (line - pair.1.lineHeight) / 2, width: bounds.width - left, height: pair.1.lineHeight)
        }
        let top = 2 * (line + 2) + 8, area = bounds.height - top
        let gap: CGFloat = 6, w = (bounds.width - 6 * gap) / 7
        for (index, bar) in bars.enumerated() {
            let h = max(area * shares[index], 3)
            bar.frame = pixelRect(CGRect(x: CGFloat(index) * (w + gap), y: bounds.height - h, width: w, height: h))
        }
    }
}

/// iPhone Saat uygulamasının yuvarlak düğmesi: renkli yarı saydam daire, aynı renkte yazı (renksiz: gri daire, beyaz yazı).
@MainActor
private final class CircleTextButton: PlainButton {
    private let circle = RoundedView(radius: 0, fill: .clear)
    private let label = TextLabel("", font: NSFont.systemFont(ofSize: 12, weight: .semibold), alignment: .center)
    private var tint: NSColor?
    private var hoverArea: NSTrackingArea?
    private var isHovering = false { didSet { if isHovering != oldValue { applyFill() } } }

    init() {
        super.init()
        label.setAccessibilityElement(false)
        addSubview(circle)
        addSubview(label)
    }

    func configure(title: String, tint: NSColor?) {
        label.set(title)
        label.textColor = tint ?? Palette.primary
        self.tint = tint
        setAccessibilityLabel(title)
        applyFill()
    }

    private func applyFill() {
        let base = tint ?? .white
        circle.fill = base.withAlphaComponent((tint == nil ? 0.16 : 0.22) + (isHovering ? 0.08 : 0))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    override func layout() {
        super.layout()
        circle.frame = bounds
        circle.layer?.cornerRadius = bounds.width / 2
        circle.layer?.cornerCurve = .circular
        label.frame = CGRect(x: 2, y: (bounds.height - label.lineHeight) / 2, width: bounds.width - 4, height: label.lineHeight)
    }
}

/// Apple Anımsatıcılar listesi (SwiftUI `RemindersList`): bugün ve gecikmiş olanlar, tek tıkla tamamla, satır içi ekle.
@MainActor
final class RemindersListView: FlippedView, NSTextFieldDelegate {
    private let reminders: RemindersService
    private let limit: Int
    private let draft = NSTextField()
    private var content: [NSView] = []
    private lazy var observer = Observer(track: { [reminders] in
        _ = reminders.items; _ = reminders.hasAccess; _ = reminders.lastError
    }, apply: { [weak self] in self?.rebuild() })

    init(reminders: RemindersService, limit: Int) {
        self.reminders = reminders
        self.limit = limit
        super.init(frame: .zero)
        draft.isBordered = false
        draft.isBezeled = false
        draft.drawsBackground = false
        draft.focusRingType = .none
        draft.font = Fonts.caption
        draft.textColor = Palette.primary
        draft.placeholderAttributedString = NSAttributedString(string: "Yeni anımsatıcı",
            attributes: [.font: Fonts.caption, .foregroundColor: Palette.tertiary])
        draft.delegate = self
        draft.target = self
        draft.action = #selector(submit)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    func didShow() { reminders.beginViewing(); observer.start() }
    func didHide() { observer.stop(); reminders.endViewing() }

    @objc private func submit() {
        let text = draft.stringValue
        reminders.add(title: text)
        draft.stringValue = ""
    }

    /// Son kurulan içeriğin girdisi: panel her gösterildiğinde aynı veriyle yeniden kurulmaz.
    private var builtState: (hasAccess: Bool, items: [ReminderItem], error: String?, day: Date)?

    private func rebuild() {
        let state = (hasAccess: reminders.hasAccess, items: Array(reminders.items.prefix(limit)), error: reminders.lastError,
                     day: Calendar.current.startOfDay(for: Date()))
        if let last = builtState, last.hasAccess == state.hasAccess, last.items == state.items, last.error == state.error,
           last.day == state.day { return }
        builtState = state
        content.forEach { $0.removeFromSuperview() }
        content.removeAll()
        if !reminders.hasAccess {
            content.append(TextLabel("Bugünkü anımsatıcılarınızı görmek için erişim verin.", font: Fonts.caption, color: Palette.secondary))
            let button = PlainButton { [reminders] in reminders.requestAccess() }
            let label = TextLabel("Erişim ver", font: Fonts.caption2)
            label.setAccessibilityElement(false)
            button.addSubview(label)
            button.setAccessibilityLabel("Erişim ver")
            content.append(button)
        } else {
            if reminders.items.isEmpty {
                let button = PlainButton { [reminders] in reminders.openApp() }
                let label = TextLabel("Bugün için anımsatıcı yok", font: Fonts.caption, color: Palette.tertiary)
                label.setAccessibilityElement(false)
                button.addSubview(label)
                button.toolTip = "Anımsatıcılar'da aç"
                button.setAccessibilityLabel(label.stringValue)
                button.setAccessibilityHelp("Anımsatıcılar'da aç")
                content.append(button)
            }
            for item in reminders.items.prefix(limit) { content.append(ReminderRowView(item: item, reminders: reminders)) }
            content.append(draft)
            if let error = reminders.lastError {
                content.append(TextLabel(error, font: Fonts.caption2, color: .systemOrange))
            }
        }
        content.forEach(addSubview)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        var y: CGFloat = 0
        for view in content {
            let h: CGFloat
            switch view {
            case let t as TextLabel: h = t.lineHeight; t.frame = CGRect(x: 0, y: y, width: min(t.naturalWidth, bounds.width), height: h)
            case let b as PlainButton:
                let label = b.subviews.first as? TextLabel
                h = label?.lineHeight ?? 14
                b.frame = CGRect(x: 0, y: y, width: min(label?.naturalWidth ?? 0, bounds.width), height: h)
                label?.frame = b.bounds
            case let r as ReminderRowView: h = r.preferredHeight; r.frame = CGRect(x: 0, y: y, width: bounds.width, height: h)
            default: h = TextMetrics.lineHeight(for: Fonts.caption); view.frame = CGRect(x: 0, y: y, width: bounds.width, height: h)
            }
            y += h + Spacing.xs
        }
    }
}

@MainActor
private final class ReminderRowView: FlippedView {
    private let complete: PlainButton
    private let circle: SymbolView
    private let open: PlainButton
    private let title: TextLabel
    private let overdue: TextLabel?

    init(item: ReminderItem, reminders: RemindersService) {
        complete = PlainButton { reminders.complete(item) }
        circle = SymbolView("circle", size: 12, color: item.listColor ?? Palette.secondary)
        open = PlainButton { reminders.open(item) }
        title = TextLabel(item.title, font: Fonts.caption)
        let differentiate = NSWorkspace.shared.accessibilityDisplayShouldDifferentiateWithoutColor
        overdue = item.isOverdue ? TextLabel(differentiate ? "Gecikti ⚠︎" : "Gecikti", font: Fonts.caption2, color: .systemOrange) : nil
        super.init(frame: .zero)
        complete.addSubview(circle)
        complete.setAccessibilityLabel("\(item.title) tamamlandı olarak işaretle")
        title.setAccessibilityElement(false)
        open.addSubview(title)
        open.toolTip = "Anımsatıcılar'da aç"
        open.setAccessibilityLabel(item.title)
        open.setAccessibilityHelp("Anımsatıcılar uygulamasında açar")
        [complete, open, overdue].compactMap { $0 }.forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    var preferredHeight: CGFloat { max(circle.layoutSize.height, title.lineHeight) }

    override func layout() {
        super.layout()
        let h = bounds.height
        let s = circle.layoutSize
        circle.place(asLabelOf: complete, layoutOrigin: CGPoint(x: 0, y: (h - s.height) / 2))
        var x = s.width + 6
        let ow = overdue?.naturalWidth ?? 0
        let tw = min(title.naturalWidth, bounds.width - x - (overdue == nil ? 0 : ow + 6))
        open.frame = CGRect(x: x, y: (h - title.lineHeight) / 2, width: max(tw, 0), height: title.lineHeight)
        title.frame = open.bounds
        x += tw + 6
        if let overdue { overdue.frame = CGRect(x: x, y: (h - overdue.lineHeight) / 2, width: ow, height: overdue.lineHeight) }
    }
}
