import AppKit
import IslandCore

/// NotchNook'un ana görünümü (SwiftUI `NookPanel`): medya parçacığı solda sabit; takvim, anımsatıcılar ve kısayollar
/// sağda cam karolardadır, sığmazsa yatay kayar. Alt görünüm sırası SwiftUI ağaç sırasıdır (AX sırası buradan gelir).
@MainActor
final class NookPanelView: FlippedView, IslandPanel {
    private let environment: AppEnvironment
    private let model: IslandViewModel
    private let media: NookMediaWidgetView
    private let scroll = NSScrollView()
    private let document = FlippedView()
    private let calendar: NookCalendarView
    private let reminders: NookRemindersView
    private let shortcuts: NookShortcutsView
    private var isViewing = false
    private lazy var observer = Observer(track: { [environment] in
        _ = environment.preferences.nookLayout
    }, apply: { [weak self] in self?.needsLayout = true })

    init(environment: AppEnvironment, model: IslandViewModel) {
        self.environment = environment
        self.model = model
        media = NookMediaWidgetView(media: environment.media, model: model)
        calendar = NookCalendarView(calendar: environment.calendar)
        reminders = NookRemindersView(reminders: environment.reminders)
        shortcuts = NookShortcutsView(launcher: environment.launcher, openTools: { environment.maintenance.open() })
        super.init(frame: .zero)
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = false
        scroll.verticalScrollElasticity = .none
        scroll.documentView = document
        [calendar, reminders, shortcuts].forEach(document.addSubview)
        [media, scroll].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    func didShow() {
        guard !isViewing else { return }
        isViewing = true
        func timed(_ name: String, _ body: () -> Void) {
            let t0 = CACurrentMediaTime(); body()
            if FrameDriver.isLogging { FrameDriver.note(String(format: "nook.didShow %@ %.2f ms", name, (CACurrentMediaTime() - t0) * 1000)) }
        }
        timed("observer") { observer.start() }
        timed("media") { media.didShow() }
        timed("calendar") { calendar.didShow() }
        timed("shortcuts") { shortcuts.didShow() }
        if environment.preferences.nookLayout.showsReminders { timed("reminders") { reminders.didShow() } }
    }

    func didHide() {
        guard isViewing else { return }
        isViewing = false
        observer.stop()
        media.didHide(); calendar.didHide(); reminders.didHide(); shortcuts.didHide()
    }

    /// Müzik bileşeni de boşta hazırlanır: ilk Nook açılışında hazırlığı ana iş parçacığında ~39 ms sürüp açılışın sonunda
    /// kare atlatıyordu (18 Kasım, gerçek kullanım kare günlüğü; ikinci açılışta 0,4 ms).
    func prewarm() { media.prewarm(); calendar.prewarm(); shortcuts.prewarm() }

    override func layout() {
        super.layout()
        let layout = environment.preferences.nookLayout
        let mediaWidth = media.preferredWidth
        media.frame = CGRect(x: 0, y: 0, width: mediaWidth, height: bounds.height)
        let gap: CGFloat = 7, sx = mediaWidth + gap
        scroll.frame = CGRect(x: sx, y: 0, width: max(bounds.width - sx, 0), height: bounds.height)
        // Anımsatıcı ve kısayol karoları sabit genişliktedir; kalan yer takvimindir.
        let remindersWidth: CGFloat = 156, shortcutsWidth: CGFloat = 160
        var fixed: CGFloat = 0
        if layout.showsReminders { fixed += gap + remindersWidth }
        if layout.showsShortcuts { fixed += gap + shortcutsWidth }
        let calendarWidth = max(scroll.frame.width - fixed, IslandLayoutEngine.nookWidgetWidths[0])
        calendar.frame = CGRect(x: 0, y: 0, width: calendarWidth, height: bounds.height)
        var x = calendarWidth
        reminders.isHidden = !layout.showsReminders
        if layout.showsReminders {
            reminders.frame = CGRect(x: x + gap, y: 0, width: remindersWidth, height: bounds.height)
            x += gap + remindersWidth
            // Cached/dormant panels remain attached to the window. A layout pass
            // is not a visibility event and must not restart hidden observers.
            if isViewing, window != nil, !reminders.isViewing { reminders.didShow() }
        } else if reminders.isViewing {
            reminders.didHide()
        }
        shortcuts.isHidden = !layout.showsShortcuts
        if layout.showsShortcuts {
            shortcuts.frame = CGRect(x: x + gap, y: 0, width: shortcutsWidth, height: bounds.height)
            x += gap + shortcutsWidth
        }
        document.frame = CGRect(x: 0, y: 0, width: max(x, scroll.contentSize.width), height: bounds.height)
    }
}

// MARK: - Medya

@MainActor
private final class NookMediaWidgetView: FlippedView {
    private let media: MediaController
    private let model: IslandViewModel
    private let placeholder = RoundedView(radius: 12, fill: Palette.fill)
    private let placeholderIcon = SymbolView("music.note", size: 13, color: Palette.tertiary)
    private let artworkButton = PlainButton()
    private let textButton = PlainButton()
    private let title = TextLabel("", font: Fonts.bodyEmphasized)
    private let artist = TextLabel("", font: Fonts.caption, color: Palette.secondary)
    private let previous: IconButtonView
    private let playPause: IconButtonView
    private let next: IconButtonView
    private lazy var observer = Observer(track: { [media] in
        _ = media.nowPlaying; _ = media.isPlaying; _ = media.sourceApplication
    }, apply: { [weak self] in self?.update() })

    init(media: MediaController, model: IslandViewModel) {
        self.media = media
        self.model = model
        previous = IconButtonView(symbol: "backward.fill", label: "Önceki parça", size: 11) { media.previousTrack() }
        playPause = IconButtonView(symbol: "play.fill", label: "Oynat", size: 14, isProminent: true) { media.togglePlayPause() }
        next = IconButtonView(symbol: "forward.fill", label: "Sonraki parça", size: 11) { media.nextTrack() }
        super.init(frame: .zero)
        placeholderIcon.exposeAsImage(frameOf: placeholder) // SwiftUI: kaplama görseli kutunun çerçevesini bildirir
        placeholder.addSubview(placeholderIcon)
        artworkButton.action = { media.revealSourceApplication() }
        textButton.action = { media.revealSourceApplication() }
        textButton.addSubview(title)
        textButton.addSubview(artist)
        [title, artist].forEach { $0.setAccessibilityElement(false) }
        [placeholder, artworkButton, textButton, previous, playPause, next].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    func didShow() { observer.start() }
    func didHide() { observer.stop() }
    func prewarm() { update() }

    private var artworkSize: CGSize {
        IslandLayoutEngine.artworkSlot(for: .expanded(.nook), metrics: model.metrics)?.rect.size ?? .zero
    }

    var preferredWidth: CGFloat { artworkSize.width + Spacing.m + IslandLayoutEngine.nookMediaTextWidth }

    private func update() {
        let info = media.nowPlaying
        placeholder.isHidden = info != nil
        artworkButton.isHidden = info == nil
        title.set(info?.title ?? "Çalan yok")
        artist.set(info?.artist ?? "")
        textButton.setAccessibilityLabel(title.stringValue)
        let app = media.sourceApplication
        for button in [artworkButton, textButton] {
            button.isEnabled = app != nil
            button.toolTip = app?.localizedName.map { "\($0) uygulamasında aç" }
            button.setAccessibilityHelp(app?.localizedName.map { "\($0) uygulamasını öne getirir" })
        }
        playPause.setSymbol(media.isPlaying ? "pause.fill" : "play.fill", label: media.isPlaying ? "Duraklat" : "Oynat")
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let size = artworkSize
        placeholder.frame = CGRect(origin: .zero, size: size)
        placeholderIcon.frame = placeholderIcon.drawingFrame(centeredIn: CGRect(origin: .zero, size: size))
        artworkButton.frame = CGRect(origin: .zero, size: size)
        let x = size.width + Spacing.m
        let w = IslandLayoutEngine.nookMediaTextWidth
        let blockH = title.lineHeight + Spacing.xxs + artist.lineHeight
        // Metin düğmesi SwiftUI'deki gibi içeriği kadar geniştir (tıklama alanı ve AX çerçevesi aynı).
        let textW = min(w, pixelCeil(max(title.exactWidth, artist.exactWidth)))
        textButton.frame = CGRect(x: x, y: 0, width: textW, height: blockH)
        title.frame = CGRect(x: 0, y: 0, width: textW, height: title.lineHeight)
        artist.frame = CGRect(x: 0, y: title.lineHeight + Spacing.xxs, width: textW, height: artist.lineHeight)
        let big = IconButtonView.diameter(for: 14), small = IconButtonView.diameter(for: 11)
        let y = size.height - big
        var cx = x
        previous.setLayoutFrame(CGRect(x: cx, y: y + (big - small) / 2, width: small, height: small))
        cx += small + Spacing.m
        playPause.setLayoutFrame(CGRect(x: cx, y: y, width: big, height: big))
        cx += big + Spacing.m
        next.setLayoutFrame(CGRect(x: cx, y: y + (big - small) / 2, width: small, height: small))
    }
}

// MARK: - Takvim

@MainActor
private final class NookCalendarView: GlassTile {
    private let calendar: CalendarService
    private let monthButton: PlainButton
    private let month = TextLabel("", font: NSFont.systemFont(ofSize: 17, weight: .bold))
    private var days: [DayCellView] = []
    private let events = FlippedView()
    private lazy var observer = Observer(track: { [calendar] in
        _ = calendar.today; _ = calendar.dayOffset; _ = calendar.dayEvents; _ = calendar.hasAccess
    }, apply: { [weak self] in self?.update() })

    init(calendar: CalendarService) {
        self.calendar = calendar
        monthButton = PlainButton { calendar.openInCalendarApp() }
        super.init()
        month.minimumScaleFactor = 0.7
        month.setAccessibilityElement(false)
        monthButton.addSubview(month)
        monthButton.toolTip = "Takvim'de aç"
        monthButton.setAccessibilityHelp("Takvim'de aç")
        addSubview(monthButton)
        for offset in -2...2 {
            let cell = DayCellView(offset: offset) { calendar.showDay(offset: offset) }
            days.append(cell)
            addSubview(cell)
        }
        addSubview(events)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    func didShow() { observer.start() }
    func prewarm() { update() }
    func didHide() { observer.stop() }

    private func update() {
        let today = calendar.today
        let selected = Calendar.current.date(byAdding: .day, value: calendar.dayOffset, to: today) ?? today
        month.set(selected.formatted(.dateTime.month(.wide)))
        monthButton.setAccessibilityLabel(month.stringValue)
        for cell in days { cell.update(today: today, selectedOffset: calendar.dayOffset) }
        rebuildEvents()
        needsLayout = true
    }

    /// Son kurulan etkinlik satırlarının girdisi: panel her gösterildiğinde aynı veriyle yeniden kurulmaz (yeni
    /// görünümler ve sembol rasterleştirme her sekme geçişinde tekrar ediyordu).
    private var eventsState: (hasAccess: Bool, events: [UpcomingEvent], times: [String])?

    private func rebuildEvents() {
        let shown = Array(calendar.dayEvents.prefix(2))
        let state = (hasAccess: calendar.hasAccess, events: calendar.dayEvents,
                     times: shown.map { $0.isAllDay ? "" : $0.start.formatted(date: .omitted, time: .shortened) })
        if let last = eventsState, last.hasAccess == state.hasAccess, last.events == state.events, last.times == state.times { return }
        eventsState = state
        events.subviews.forEach { $0.removeFromSuperview() }
        if !calendar.hasAccess {
            events.addSubview(EventRowView(title: "Takvimini bağla", symbol: "calendar.badge.plus") { [calendar] in calendar.requestAccess() })
        } else if calendar.dayEvents.isEmpty {
            let row = EventRowView(title: "Etkinlik yok") { [calendar] in calendar.openInCalendarApp() }
            row.setHelp("Takvim'de aç")
            events.addSubview(row)
        } else {
            for (index, event) in shown.enumerated() {
                let rest = calendar.dayEvents.count - shown.count
                let row = EventRowView(event: event, time: event.isAllDay ? "Tüm gün" : state.times[index],
                                       remaining: index == shown.count - 1 ? rest : 0,
                                       open: { [calendar] in calendar.open(event) },
                                       openCalendar: { [calendar] in calendar.openInCalendarApp() })
                row.setHelp("Takvim'de aç")
                events.addSubview(row)
            }
        }
    }

    override func layout() {
        super.layout()
        // Üst satır: ay (sol) + 5 günlük şerit (sağ), dikeyde ortalı; altında en çok iki etkinlik kapsülü.
        let side: CGFloat = 10, width = max(bounds.width - 2 * side, 0)
        let cellSize = days.first?.preferredSize ?? CGSize(width: 23, height: 31)
        let top: CGFloat = 6, rowH = cellSize.height
        let stripWidth = CGFloat(days.count) * cellSize.width
        let monthWidth = min(month.naturalWidth, max(width - stripWidth - 4, 0))
        monthButton.frame = CGRect(x: side, y: top + (rowH - month.lineHeight) / 2, width: monthWidth, height: month.lineHeight)
        month.frame = monthButton.bounds
        // Son günün dairesi karo içeriğinin sağ kenarına oturur.
        var x = bounds.width - side + 1.5 - stripWidth
        for cell in days {
            cell.frame = CGRect(x: x, y: top, width: cellSize.width, height: cellSize.height)
            x += cellSize.width
        }
        let ey = top + rowH + 4
        events.frame = CGRect(x: side - 2, y: ey, width: width + 4, height: max(bounds.height - ey, 0))
        for (index, row) in events.subviews.enumerated() {
            row.frame = CGRect(x: 0, y: CGFloat(index) * (EventRowView.height + 3), width: events.bounds.width, height: EventRowView.height)
        }
    }
}

/// Etkinlik kapsülü: takvimin kendi renginde soluk zemin, aynı renkte saat; sağda "Katıl" ya da kalan etkinlik sayısı.
@MainActor
private final class EventRowView: FlippedView {
    static let height: CGFloat = 19
    private let background: RoundedView
    private let open: PlainButton
    private let icon: SymbolView?
    private let time: TextLabel?
    private let title: TextLabel
    private var join: JoinPillView?
    private var more: PlainButton?
    private var moreLabel: TextLabel?

    init(title text: String, symbol: String? = nil, action: @escaping () -> Void) {
        background = RoundedView(radius: 7, fill: Palette.fill)
        open = PlainButton(action: action)
        icon = symbol.map { SymbolView($0, size: 11, color: Palette.secondary) }
        time = nil
        title = TextLabel(text, font: Fonts.caption, color: Palette.secondary)
        super.init(frame: .zero)
        open.setAccessibilityLabel(text)
        build()
    }

    init(event: UpcomingEvent, time timeText: String, remaining: Int, open action: @escaping () -> Void, openCalendar: @escaping () -> Void) {
        let color = event.calendarColor ?? .systemBlue
        background = RoundedView(radius: 7, fill: color.withAlphaComponent(0.26))
        open = PlainButton(action: action)
        icon = nil
        time = TextLabel(timeText, font: Fonts.rounded(11, .semibold), color: Glass.readable(color))
        title = TextLabel(event.title, font: NSFont.systemFont(ofSize: 11, weight: .medium))
        super.init(frame: .zero)
        open.setAccessibilityLabel("\(timeText) \(event.title)")
        build()
        if let url = event.meetingURL {
            let pill = JoinPillView(event: event.title) { AppHandoff.open(url) }
            join = pill
            addSubview(pill)
        }
        if remaining > 0 {
            let label = TextLabel("+\(remaining) etkinlik", font: Fonts.caption2, color: Palette.secondary)
            let button = PlainButton(action: openCalendar)
            label.setAccessibilityElement(false)
            button.addSubview(label)
            button.setAccessibilityLabel(label.stringValue)
            more = button
            moreLabel = label
            addSubview(button)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    private func build() {
        for view in [background, open] as [NSView] { addSubview(view) }
        [time, title].compactMap { $0 }.forEach { $0.setAccessibilityElement(false) }
        [icon, time, title].compactMap { $0 }.forEach(open.addSubview)
    }

    func setHelp(_ text: String) { open.toolTip = text; open.setAccessibilityHelp(text) }

    override func layout() {
        super.layout()
        let h = bounds.height
        background.frame = bounds
        var right = bounds.width - 3
        if let join {
            join.frame = pixelRect(CGRect(x: right - join.preferredWidth, y: (h - JoinPillView.height) / 2, width: join.preferredWidth, height: JoinPillView.height))
            right = join.frame.minX - 5
        }
        if let more, let moreLabel {
            let w = moreLabel.naturalWidth
            right -= join == nil ? 5 : 0
            more.frame = CGRect(x: right - w, y: 0, width: w, height: h)
            moreLabel.frame = CGRect(x: 0, y: (h - moreLabel.lineHeight) / 2, width: w, height: moreLabel.lineHeight)
            right = more.frame.minX - 6
        }
        open.frame = CGRect(x: 0, y: 0, width: max(right, 0), height: h)
        var x: CGFloat = 8
        if let icon {
            icon.frame = icon.drawingFrame(layoutOrigin: CGPoint(x: x, y: (h - icon.layoutSize.height) / 2))
            x += icon.layoutSize.width + 5
        }
        if let time {
            let w = pixelCeil(time.exactWidth)
            time.frame = CGRect(x: x, y: (h - time.lineHeight) / 2, width: w, height: time.lineHeight)
            x += w + 6
        }
        title.frame = CGRect(x: x, y: (h - title.lineHeight) / 2, width: max(min(title.naturalWidth, right - x), 0), height: title.lineHeight)
    }
}

/// Etkinlik satırındaki "Katıl" düğmesi: toplantı bağlantısını açar.
@MainActor
private final class JoinPillView: PlainButton {
    static let height: CGFloat = 15
    private let background = RoundedView(radius: JoinPillView.height / 2, fill: Glass.actionBlue)
    private let label = TextLabel("Katıl", font: Fonts.sectionLabel, alignment: .center)

    init(event: String, action: @escaping () -> Void) {
        super.init(action: action)
        background.isCapsule = true
        label.setAccessibilityElement(false)
        addSubview(background)
        addSubview(label)
        toolTip = "Toplantıya katıl"
        setAccessibilityLabel("Katıl: \(event)")
        setAccessibilityHelp("Toplantı bağlantısını açar")
    }

    var preferredWidth: CGFloat { pixelCeil(label.exactWidth) + 16 }

    override func layout() {
        super.layout()
        background.frame = bounds
        label.frame = CGRect(x: 0, y: (bounds.height - label.lineHeight) / 2, width: bounds.width, height: label.lineHeight)
    }
}

/// Takvim şeridindeki gün hücresi: haftanın günü + gün numarası (bugün kırmızı dairede, seçili/hover dairesi).
@MainActor
private final class DayCellView: PlainButton, TransientStateResettable {
    func resetTransientState() {
        guard isHovering else { return }
        isHovering = false
        updateCircle(animated: false)
    }

    let offset: Int
    private let weekday = TextLabel("", font: NSFont.systemFont(ofSize: 9, weight: .semibold), color: Palette.tertiary, alignment: .center)
    private let number = TextLabel("", font: Fonts.rounded(12, .semibold), alignment: .center)
    private static let circleSize: CGFloat = 20
    private let circle = RoundedView(radius: DayCellView.circleSize / 2, fill: .clear)
    private var isSelected = false
    private var isHovering = false { didSet { if isHovering != oldValue { updateCircle(animated: true) } } }
    private var hoverArea: NSTrackingArea?

    init(offset: Int, select: @escaping () -> Void) {
        self.offset = offset
        super.init(action: select)
        [weekday, number].forEach { $0.setAccessibilityElement(false) }
        circle.isCapsule = true
        addSubview(weekday)
        addSubview(circle)
        addSubview(number)
    }

    var preferredSize: CGSize { CGSize(width: 23, height: weekday.lineHeight + Self.circleSize) }

    func update(today: Date, selectedOffset: Int) {
        let date = Calendar.current.date(byAdding: .day, value: offset, to: today) ?? today
        let symbols = Calendar.current.veryShortWeekdaySymbols
        let wd = Calendar.current.component(.weekday, from: date)
        weekday.set(symbols[(wd - 1) % symbols.count])
        number.set("\(Calendar.current.component(.day, from: date))")
        let isToday = offset == 0
        let wasSelected = isSelected
        isSelected = offset == selectedOffset
        number.textColor = isToday && !isSelected ? Glass.softRed : Palette.primary
        setAccessibilityLabel(Self.completeDate(date) + (isToday ? ", bugün" : ""))
        setAccessibilitySelected(isSelected)
        updateCircle(animated: window != nil && wasSelected != isSelected) // gün seçimi `IslandMotion.control` içinde
    }

    /// `date.formatted(date: .complete, time: .omitted)` gün başına bir kez (her açılışta beş tarih biçimlendirilmez).
    private static var dateCache: [Date: String] = [:]
    private static func completeDate(_ date: Date) -> String {
        let day = Calendar.current.startOfDay(for: date)
        if let cached = dateCache[day] { return cached }
        if dateCache.count > 64 { dateCache.removeAll() }
        let text = date.formatted(date: .complete, time: .omitted)
        dateCache[day] = text
        return text
    }

    /// SwiftUI: daire `if seçili || hover` ile eklenir/kalkar (varsayılan opaklık geçişi); hover ve gün seçimi
    /// `IslandMotion.control` ile canlanır.
    private lazy var visibility = LayerSpring(0) { [weak self] v in
        guard let layer = self?.circle.layer else { return [] }
        return [(layer, "opacity", Float(v))]
    }

    private func updateCircle(animated: Bool = false) {
        circle.fill = isSelected ? (offset == 0 ? Glass.red : Palette.track) : Palette.fillHover
        visibility.animate(to: isSelected || isHovering ? 1 : 0, spec: animated ? AppMotion.control : nil)
    }

    override func layout() {
        super.layout()
        weekday.frame = CGRect(x: 0, y: 0, width: bounds.width, height: weekday.lineHeight)
        let y = weekday.lineHeight, size = Self.circleSize
        circle.frame = CGRect(x: (bounds.width - size) / 2, y: y, width: size, height: size)
        number.frame = CGRect(x: (bounds.width - size) / 2, y: y + (size - number.lineHeight) / 2, width: size, height: number.lineHeight)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }
}

// MARK: - Anımsatıcılar

@MainActor
private final class NookRemindersView: GlassTile {
    private let reminders: RemindersService
    private let header: PlainButton
    private let headerLabel = TextLabel("Anımsatıcılar", font: NSFont.systemFont(ofSize: 12, weight: .semibold), color: Glass.orange)
    private let count = TextLabel("", font: Fonts.rounded(13, .bold), alignment: .right)
    private let list: RemindersListView
    private(set) var isViewing = false
    private lazy var observer = Observer(track: { [reminders] in _ = reminders.items; _ = reminders.hasAccess }, apply: { [weak self] in
        guard let self else { return }
        self.count.set(self.reminders.hasAccess && !self.reminders.items.isEmpty ? "\(self.reminders.items.count)" : "")
        self.count.setAccessibilityLabel("Bugünkü anımsatıcı sayısı")
    })

    init(reminders: RemindersService) {
        self.reminders = reminders
        header = PlainButton { reminders.openApp() }
        list = RemindersListView(reminders: reminders, limit: 2)
        super.init()
        headerLabel.setAccessibilityElement(false)
        header.addSubview(headerLabel)
        header.toolTip = "Anımsatıcılar'da aç"
        header.setAccessibilityLabel("Anımsatıcılar")
        header.setAccessibilityHelp("Anımsatıcılar'da aç")
        [header, count, list].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    func didShow() { guard !isViewing else { return }; isViewing = true; observer.start(); list.didShow() }
    func didHide() { guard isViewing else { return }; isViewing = false; observer.stop(); list.didHide() }

    override func layout() {
        super.layout()
        let side: CGFloat = 11, top: CGFloat = 8
        header.frame = CGRect(x: side, y: top, width: headerLabel.naturalWidth, height: headerLabel.lineHeight)
        headerLabel.frame = header.bounds
        count.frame = CGRect(x: bounds.width - side - 30, y: top + (headerLabel.lineHeight - count.lineHeight) / 2, width: 30, height: count.lineHeight)
        let y = top + headerLabel.lineHeight + 4
        list.frame = CGRect(x: side, y: y, width: max(bounds.width - 2 * side, 0), height: max(bounds.height - y - 5, 0))
    }
}

// MARK: - Kısayollar

@MainActor
private final class NookShortcutsView: GlassTile {
    private let launcher: LauncherStore
    private let header = TextLabel("Kısayollar", font: NSFont.systemFont(ofSize: 12, weight: .semibold))
    private let tools: PlainButton
    private let empty = TextLabel("Notlar sekmesinden öğe ekleyin", font: Fonts.caption2, color: Palette.tertiary)
    private let grid = FlippedView()
    private lazy var observer = Observer(track: { [launcher] in _ = launcher.items }, apply: { [weak self] in self?.update() })

    init(launcher: LauncherStore, openTools: @escaping () -> Void) {
        self.launcher = launcher
        tools = PlainButton(action: openTools)
        super.init()
        let icon = SymbolView("wrench.and.screwdriver", size: 11, color: Palette.secondary)
        tools.addSubview(icon)
        tools.toolTip = "Araçlar: kaldırıcı, önbellek temizleyici ve uygulama güncelleyici"
        tools.setAccessibilityLabel("Araçlar")
        tools.setAccessibilityHelp("Araçlar: kaldırıcı, önbellek temizleyici ve uygulama güncelleyici")
        [header, tools, empty, grid].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    func didShow() { observer.start() }
    func prewarm() { update() }
    func didHide() { observer.stop() }

    private var shownItems: [LauncherItem.ID] = []

    /// Öğeler değişmedikçe düğmeler yeniden kurulmaz (açılışta ilk güncelleme bedava); simgeler hazır küçük görsel.
    private func update() {
        empty.isHidden = !launcher.items.isEmpty
        let items = Array(launcher.items.prefix(8))
        guard items.map(\.id) != shownItems else { return }
        shownItems = items.map(\.id)
        grid.subviews.forEach { $0.removeFromSuperview() }
        for item in items {
            let button = PlainButton { [launcher] in launcher.launch(item) }
            let image = DecorativeImageView()
            image.image = LauncherIconThumbnails.thumbnail(for: item, launcher: launcher)
            image.imageScaling = .scaleProportionallyUpOrDown
            image.setAccessibilityElement(false)
            button.addSubview(image)
            let title = launcher.title(for: item)
            button.toolTip = title
            button.setAccessibilityLabel(title)
            button.setAccessibilityHelp(title)
            grid.addSubview(button)
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let side: CGFloat = 11, top: CGFloat = 8, width = max(bounds.width - 2 * side, 0)
        header.frame = CGRect(x: side, y: top, width: header.naturalWidth, height: header.lineHeight)
        if let icon = tools.subviews.first as? SymbolView {
            let s = icon.layoutSize
            icon.place(asLabelOf: tools, layoutOrigin: CGPoint(x: bounds.width - side - s.width, y: top + (header.lineHeight - s.height) / 2))
        }
        let y = top + header.lineHeight + 4
        empty.frame = CGRect(x: side, y: y, width: width, height: empty.lineHeight)
        grid.frame = CGRect(x: side, y: y, width: width, height: max(bounds.height - y, 0))
        // 4 sütun × 2 satır, 25 pt simge; sütunlar karo içeriğinin genişliğine yayılır.
        let icon: CGFloat = 25, pitch = (width - icon) / 3
        for (index, button) in grid.subviews.enumerated() {
            button.frame = pixelRect(CGRect(x: CGFloat(index % 4) * pitch, y: CGFloat(index / 4) * (icon + 3), width: icon, height: icon))
            button.subviews.first?.frame = button.bounds
        }
    }
}

/// Başlatıcı simgeleri için 28 pt'lik hazır küçük görseller (2×, bir kez). Uygulama simgeleri çok çözünürlüklüdür;
/// her açılışta büyük temsilden küçültmek ilk karenin çiziminde zaman alıyordu. Görünüm aynı (aynı en iyi temsilden
/// yüksek kaliteli küçültme).
@MainActor
enum LauncherIconThumbnails {
    private static var cache: [LauncherItem.ID: NSImage] = [:]

    static func thumbnail(for item: LauncherItem, launcher: LauncherStore) -> NSImage {
        if let cached = cache[item.id] { return cached }
        let source = launcher.icon(for: item)
        let side = 28 * 2
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return source }
        rep.size = NSSize(width: 28, height: 28)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        source.draw(in: NSRect(x: 0, y: 0, width: 28, height: 28), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        image.isTemplate = source.isTemplate
        cache[item.id] = image
        return image
    }
}
