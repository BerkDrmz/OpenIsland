import AppKit
import IslandCore

/// Odak zamanlayıcısı. Sol karoda halka: dururken içinde dakika çarkı, çalışırken kalan süre vardır (halka kalan süreyi
/// gösterir ve Core Animation ile kısalır); sağında durum ve düğmeler. Sağ karoda günün ve haftanın toplamı hep görünür.
/// Kısa/uzun mola yok.
@MainActor
final class FocusPanelView: FlippedView, IslandPanel {
    private let timer: FocusTimer
    private let history: FocusHistoryStore
    private let tile = GlassTile()
    private let summary = FocusSummaryView()
    private let wheel: FocusMinuteWheel
    private let title = TextLabel("", font: Fonts.title)
    private let countdown = TextLabel("", font: Fonts.rounded(18, .bold), alignment: .center)
    private let detail = TextLabel("", font: Fonts.caption, color: Palette.secondary)
    private static let ringWidth: CGFloat = 6
    private let ring = TimeProgressLayerView(style: .ring(lineWidth: FocusPanelView.ringWidth, countsDown: true))
    private let main = FocusActionButton()
    private let cancel: PillButton
    private var wasIdle: Bool?
    private lazy var ticker = SecondTicker { [weak self] in self?.updateCountdown() }
    private lazy var observer = Observer(track: { [timer, history] in
        _ = timer.runState; _ = timer.minutes; _ = history.days
    }, apply: { [weak self] in self?.update() })

    init(timer: FocusTimer, history: FocusHistoryStore, haptics: @escaping () -> Bool = { false }) {
        self.timer = timer
        self.history = history
        wheel = FocusMinuteWheel(value: Int(timer.minutes), range: FocusTimer.minuteRange, rowHeight: 21, showsHighlight: false)
        cancel = PillButton("İptal") { [timer] in timer.reset() }
        super.init(frame: .zero)
        wantsLayer = true
        wheel.onCommit = { [timer] in timer.setMinutes(Double($0)) }
        wheel.onTick = {
            guard haptics() else { return }
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        wheel.toolTip = "Dakikayı seçmek için kaydırın"
        main.action = { [timer] in timer.toggle() }
        cancel.applyGlass(height: FocusActionButton.size)
        countdown.minimumScaleFactor = 0.7
        title.setAccessibilityElement(false)
        [ring, wheel, countdown, title, detail, main, cancel].forEach(tile.addSubview)
        [tile, summary].forEach(addSubview)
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
        wheel.isHidden = !idle
        countdown.isHidden = idle
        cancel.isHidden = idle
        summary.update(today: history.today(), week: history.week(), todayIndex: history.weekdayIndex())
        switch timer.runState {
        case .idle:
            title.set("Odaklan")
            detail.set("\(Int(timer.minutes)) dakika")
            main.configure(symbol: "play.fill", label: "Başlat", showsLabel: true)
        case .running(let end):
            title.set("Odaktasın")
            detail.set("Bitiş \(Self.clock.string(from: end))")
            main.configure(symbol: "pause.fill", label: "Duraklat", showsLabel: false)
        case .paused:
            title.set("Duraklatıldı")
            detail.set("Süre bekliyor")
            main.configure(symbol: "play.fill", label: "Sürdür", showsLabel: false)
        }
        ring.configure(timing: timer.progressTiming, tint: Glass.orange, track: Glass.track)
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
        let text = timer.remaining(at: .now).rounded(.up).clockString
        countdown.set(text)
        countdown.setAccessibilityLabel("\(FocusTimer.title), kalan \(text)")
    }

    override func layout() {
        super.layout()
        // Karolar panelin yüksekliğini doldurur; test ya da geniş başlık yüzünden büyüyen alanda ortalanır.
        let h = min(bounds.height, IslandLayoutEngine.Focus.height), y0 = (bounds.height - h) / 2
        let summaryWidth = FocusSummaryView.width
        let width = min(bounds.width, 440), x0 = (bounds.width - width) / 2
        tile.frame = pixelRect(CGRect(x: x0, y: y0, width: max(width - summaryWidth - Glass.gap, 0), height: h))
        summary.frame = pixelRect(CGRect(x: tile.frame.maxX + Glass.gap, y: y0, width: summaryWidth, height: h))

        let inset: CGFloat = 6, ringSize = h - 2 * inset
        ring.frame = pixelRect(CGRect(x: inset + 1, y: inset, width: ringSize, height: ringSize))
        let inner = ring.frame.insetBy(dx: Self.ringWidth + 5, dy: Self.ringWidth + 2)
        wheel.frame = pixelRect(inner)
        let ch = countdown.lineHeight
        countdown.frame = CGRect(x: inner.minX, y: ring.frame.midY - ch / 2, width: inner.width, height: ch)
        let x = ring.frame.maxX + 12, room = max(tile.bounds.width - x - 8, 0), size = FocusActionButton.size
        let blockH = title.lineHeight + 1 + detail.lineHeight + 8 + size
        var y = (h - blockH) / 2
        title.frame = CGRect(x: x, y: y, width: room, height: title.lineHeight)
        y += title.lineHeight + 1
        detail.frame = CGRect(x: x, y: y, width: room, height: detail.lineHeight)
        y += detail.lineHeight + 8
        let mw = min(main.preferredWidth, room)
        main.frame = pixelRect(CGRect(x: x, y: y, width: mw, height: size))
        cancel.frame = pixelRect(CGRect(x: x + mw + 6, y: y, width: min(cancel.preferredWidth + 8, max(room - mw - 6, 0)), height: size))
    }
}

/// Bugünün ve haftanın odak toplamı ile haftanın yedi günü. Yalnız kayıt değişince ya da panel açılınca güncellenir.
@MainActor
private final class FocusSummaryView: GlassTile {
    static let width: CGFloat = 138
    private let todayTitle = TextLabel("Bugün", font: Fonts.caption2, color: Palette.secondary)
    private let todayValue = TextLabel("", font: Fonts.rounded(12, .bold), alignment: .right)
    private let weekTitle = TextLabel("Bu hafta", font: Fonts.caption2, color: Palette.secondary)
    private let weekValue = TextLabel("", font: Fonts.rounded(11, .semibold), alignment: .right)
    private let bars = (0..<7).map { _ in RoundedView(radius: 2.5, fill: Palette.track) }
    private let letters = ["P", "S", "Ç", "P", "C", "C", "P"].map {
        TextLabel($0, font: NSFont.systemFont(ofSize: 8, weight: .semibold), color: Palette.secondary, alignment: .center)
    }
    private var shares = [CGFloat](repeating: 0, count: 7)

    init() {
        super.init()
        [todayTitle, todayValue, weekTitle, weekValue].forEach { $0.setAccessibilityElement(false); addSubview($0) }
        bars.forEach(addSubview)
        letters.forEach { $0.setAccessibilityElement(false); addSubview($0) }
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
            bar.fill = seconds <= 0 ? Palette.track : index == todayIndex ? Glass.orange : Glass.orange.withAlphaComponent(0.5)
            letters[index].textColor = index == todayIndex ? Glass.orange : Palette.secondary
        }
        setAccessibilityLabel("Bugün \(todayValue.stringValue), \(today.sessions) oturum. Bu hafta \(weekValue.stringValue)")
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let side: CGFloat = 11, width = max(bounds.width - 2 * side, 0)
        var y: CGFloat = 7
        for (name, value) in [(todayTitle, todayValue), (weekTitle, weekValue)] {
            let line = value.lineHeight
            name.frame = CGRect(x: side, y: y + (line - name.lineHeight) / 2, width: name.naturalWidth, height: name.lineHeight)
            let left = name.frame.maxX + 4
            value.frame = CGRect(x: left, y: y, width: max(side + width - left, 0), height: line)
            y += line
        }
        let letterH = letters[0].lineHeight, bottom = bounds.height - 6 - letterH - 2
        let area = max(bottom - y - 5, 0), pitch = width / 7, barWidth = min(pitch - 5, 13)
        for index in bars.indices {
            let x = side + (CGFloat(index) + 0.5) * pitch, h = max(area * shares[index], 3)
            bars[index].frame = pixelRect(CGRect(x: x - barWidth / 2, y: bottom - h, width: barWidth, height: h))
            letters[index].frame = CGRect(x: x - pitch / 2, y: bottom + 2, width: pitch, height: letterH)
        }
    }
}

/// Odak düğmesi: turuncu yuvarlak (duraklat / sürdür); dururken "Başlat" yazılı kapsül.
@MainActor
private final class FocusActionButton: PlainButton {
    static let size: CGFloat = 28
    private let background = RoundedView(radius: FocusActionButton.size / 2, fill: Glass.orange)
    private let icon = SymbolView("play.fill", size: 12, weight: .bold, color: Glass.ink)
    private let label = TextLabel("", font: NSFont.systemFont(ofSize: 12, weight: .semibold), color: Glass.ink)

    init() {
        super.init()
        bounces = true
        background.isCapsule = true
        label.setAccessibilityElement(false)
        [background, icon, label].forEach(addSubview)
    }

    func configure(symbol: String, label text: String, showsLabel: Bool) {
        icon.set(symbol, animated: false)
        label.set(text)
        label.isHidden = !showsLabel
        toolTip = showsLabel ? nil : text
        setAccessibilityLabel(text)
        needsLayout = true
    }

    var preferredWidth: CGFloat { label.isHidden ? Self.size : 11 + icon.layoutSize.width + 6 + label.naturalWidth + 14 }

    override func layout() {
        super.layout()
        background.frame = bounds
        let s = icon.layoutSize
        guard !label.isHidden else { icon.frame = icon.drawingFrame(centeredIn: bounds); return }
        icon.frame = icon.drawingFrame(layoutOrigin: CGPoint(x: 11, y: (bounds.height - s.height) / 2))
        let x = 11 + s.width + 6
        label.frame = CGRect(x: x, y: (bounds.height - label.lineHeight) / 2, width: max(bounds.width - x, 0), height: label.lineHeight)
    }
}

/// Apple Anımsatıcılar listesi (SwiftUI `RemindersList`): bugün ve gecikmiş olanlar, tek tıkla tamamla, satır içi ekle.
@MainActor
final class RemindersListView: FlippedView, NSTextFieldDelegate {
    private let reminders: RemindersService
    private let limit: Int
    private let draft = NSTextField()
    private let draftIcon = SymbolView("plus", size: 10, weight: .medium, color: Palette.secondary)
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
            attributes: [.font: Fonts.caption, .foregroundColor: Palette.secondary])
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
            // Hata satırı karoda yer bulsun diye bir anımsatıcı eksik gösterilir.
            for item in reminders.items.prefix(reminders.lastError == nil ? limit : limit - 1) { content.append(ReminderRowView(item: item, reminders: reminders)) }
            content.append(draft)
            if let error = reminders.lastError {
                content.append(TextLabel(error, font: Fonts.caption2, color: .systemOrange))
            }
        }
        content.forEach(addSubview)
        draftIcon.removeFromSuperview()
        if draft.superview === self { addSubview(draftIcon) }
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
            default:
                h = TextMetrics.lineHeight(for: Fonts.caption)
                let icon = draftIcon.layoutSize
                draftIcon.frame = draftIcon.drawingFrame(layoutOrigin: CGPoint(x: (ReminderRowView.circleWidth - icon.width) / 2, y: y + (h - icon.height) / 2))
                // Metin alanının kendi 2 pt iç boşluğu düşülür: yazı üstteki adlarla aynı hizada başlar.
                let x = ReminderRowView.circleWidth + 6 - 2
                view.frame = CGRect(x: x, y: y, width: max(bounds.width - x, 0), height: h)
            }
            y += h + Spacing.xs
        }
    }
}

@MainActor
private final class ReminderRowView: FlippedView {
    static let circleWidth: CGFloat = 15
    private let complete: PlainButton
    private let circle: SymbolView
    private let open: PlainButton
    private let title: TextLabel
    private let overdue: TextLabel?

    init(item: ReminderItem, reminders: RemindersService) {
        complete = PlainButton { reminders.complete(item) }
        circle = SymbolView("circle", size: 13, weight: .medium, color: item.listColor ?? Palette.secondary)
        open = PlainButton { reminders.open(item) }
        title = TextLabel(item.title, font: Fonts.caption)
        let differentiate = NSWorkspace.shared.accessibilityDisplayShouldDifferentiateWithoutColor
        overdue = item.isOverdue ? TextLabel(differentiate ? "Gecikti ⚠︎" : "Gecikti", font: Fonts.caption2, color: Glass.softRed) : nil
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

    var preferredHeight: CGFloat { 15 }

    override func layout() {
        super.layout()
        let h = bounds.height
        let s = circle.layoutSize
        circle.place(asLabelOf: complete, layoutOrigin: CGPoint(x: (Self.circleWidth - s.width) / 2, y: (h - s.height) / 2))
        let x = Self.circleWidth + 6
        let ow = overdue?.naturalWidth ?? 0
        let tw = min(title.naturalWidth, bounds.width - x - (overdue == nil ? 0 : ow + 6))
        open.frame = CGRect(x: x, y: (h - title.lineHeight) / 2, width: max(tw, 0), height: title.lineHeight)
        title.frame = open.bounds
        if let overdue { overdue.frame = CGRect(x: bounds.width - ow, y: (h - overdue.lineHeight) / 2, width: ow, height: overdue.lineHeight) }
    }
}
