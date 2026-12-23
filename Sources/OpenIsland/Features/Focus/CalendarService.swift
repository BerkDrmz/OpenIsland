import AppKit
import EventKit
import IslandCore

struct UpcomingEvent: Identifiable, Equatable, Sendable {
    /// Etkinlik kimliği + başlangıç: tekrarlanan etkinliğin her tekrarı ayrıdır.
    let id: String
    /// Calendar uygulamasının etkinlik bağlantısı (`ical://ekevent/…`) bu kimliği kullanır.
    let calendarItemID: String
    let title: String
    let start: Date
    let end: Date
    let calendarColor: NSColor?
    /// Etkinlik URL'si veya notlarındaki Zoom/Meet/Teams bağlantısı.
    let meetingURL: URL?
    let isAllDay: Bool

    var isOngoing: Bool { start <= Date() && end > Date() }
}

/// Ayarlardaki takvim seçimi için.
struct CalendarInfo: Identifiable, Hashable {
    let id: String
    let title: String
    let color: NSColor?
}

/// EventKit ile önümüzdeki 24 saatin etkinlikleri. macOS 14+ "tam erişim" API'si kullanılır.
@MainActor
@Observable
final class CalendarService {
    /// Önümüzdeki 24 saat (hatırlatmalar ve Odak sekmesi için).
    private(set) var events: [UpcomingEvent] = []
    /// Nook takvim widget'ında seçili gün (0 = bugün); ‹ › ile değişir.
    private(set) var dayOffset = 0
    private(set) var dayEvents: [UpcomingEvent] = []
    private(set) var calendars: [CalendarInfo] = []
    /// Son 10 dakikaya giren toplantı (çentik ışığı).
    private(set) var approaching: UpcomingEvent?
    /// Ayarlar'da kapatılan takvimler; yeni eklenen takvim kendiliğinden görünür.
    @ObservationIgnored var hiddenCalendarIDs: Set<String> = [] { didSet { if hiddenCalendarIDs != oldValue { reload() } } }
    @ObservationIgnored var includesAllDayEvents = false { didSet { if includesAllDayEvents != oldValue { reload() } } }
    private(set) var authorization: EKAuthorizationStatus
    private(set) var today: Date

    @ObservationIgnored private let provider: EventStoreProvider
    /// Store yalnızca izin verildikten sonra ilk kullanımda oluşturulur.
    private var store: EKEventStore { provider.store }
    @ObservationIgnored private let readAuthorization: () -> EKAuthorizationStatus
    @ObservationIgnored private let currentDate: () -> Date
    @ObservationIgnored private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    @ObservationIgnored private var isStarted = false
    @ObservationIgnored private var generation: UInt64 = 0
    /// Toplantı yaklaşınca (`reminderLeadTime` önce) adada kısa bildirim.
    @ObservationIgnored var onMeetingSoon: ((_ event: UpcomingEvent, _ title: String, _ minutes: Int) -> Void)?
    /// Çentik ışığı: son 10 dakikaya girildi / toplantı başladı ya da iptal edildi.
    @ObservationIgnored var onApproachingChange: ((_ isActive: Bool) -> Void)?
    @ObservationIgnored var reminderLeadTime: TimeInterval = 5 * 60 { didSet { if reminderLeadTime != oldValue { reconcileMeetings() } } }
    @ObservationIgnored private var reminderTask: Task<Void, Never>?
    /// Önümüzdeki 24 saatin zamanlı etkinliklerinin tümü (`events` yalnız ilk beşi gösterir).
    @ObservationIgnored private var agenda: [UpcomingEvent] = []
    /// Son hatırlatılan toplantı (bildirim düğmeleri bunun üzerinde çalışır).
    @ObservationIgnored private(set) var lastReminded: UpcomingEvent?
    @ObservationIgnored private var remindedEventIDs: Set<String> = []
    @ObservationIgnored private var snoozedEvents: [String: Date] = [:]

    init(provider: EventStoreProvider,
         readAuthorization: @escaping () -> EKAuthorizationStatus = { EKEventStore.authorizationStatus(for: .event) },
         currentDate: @escaping () -> Date = Date.init) {
        self.provider = provider
        self.readAuthorization = readAuthorization
        self.currentDate = currentDate
        authorization = readAuthorization()
        today = Calendar.current.startOfDay(for: currentDate())
    }

    var hasAccess: Bool { authorization == .fullAccess }

    func stop() {
        isStarted = false
        generation &+= 1
        observers.forEach { center, token in center.removeObserver(token) }
        observers.removeAll()
        reminderTask?.cancel()
        reminderTask = nil
        if approaching != nil {
            approaching = nil
            onApproachingChange?(false)
        }
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true
        generation &+= 1
        authorization = readAuthorization()
        let center = NotificationCenter.default
        for name in [Notification.Name.EKEventStoreChanged, .NSCalendarDayChanged,
                     .NSSystemTimeZoneDidChange, .NSSystemClockDidChange] {
            observe(center, name: name) { service in
                service.authorization = service.readAuthorization()
                service.reload()
            }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, name: NSWorkspace.didWakeNotification) { service in
            service.authorization = service.readAuthorization()
            service.reload()
        }
        observe(workspace, name: NSWorkspace.didActivateApplicationNotification) { service in
            let status = service.readAuthorization()
            guard status != service.authorization else { return }
            service.authorization = status
            service.reload()
        }
        reload()
    }

    private func observe(_ center: NotificationCenter, name: Notification.Name,
                         handler: @escaping @MainActor (CalendarService) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isStarted else { return }
                handler(self)
            }
        }
        observers.append((center, token))
    }

    /// Karar verilmemişse sistem izin sorusunu gösterir. Reddedilmiş/kısıtlıysa soru bir daha çıkmaz; bu durumda
    /// Sistem Ayarları › Takvimler açılır (düğme sessizce hiçbir şey yapmasın diye).
    func requestAccess() {
        authorization = readAuthorization()
        guard authorization == .notDetermined else {
            AppHandoff.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars"))
            return
        }
        let requestGeneration = generation
        store.requestFullAccessToEvents { [weak self] _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.isStarted, self.generation == requestGeneration else { return }
                    self.authorization = self.readAuthorization()
                    self.reload()
                }
            }
        }
    }

    func reload() {
        guard isStarted else { return }
        today = Calendar.current.startOfDay(for: currentDate())
        guard hasAccess else {
            agenda = []
            reconcileMeetings()
            events = []
            dayEvents = []
            calendars = []
            return
        }
        calendars = store.calendars(for: .event).map { CalendarInfo(id: $0.calendarIdentifier, title: $0.title, color: $0.color) }
        let now = currentDate()
        agenda = fetch(from: now.addingTimeInterval(-3600), to: now.addingTimeInterval(24 * 3600))
            .filter { !$0.isAllDay && $0.end > now }
        events = Array(agenda.prefix(5))
        let ids = Set(agenda.map(\.id))
        remindedEventIDs.formIntersection(ids)
        snoozedEvents = snoozedEvents.filter { ids.contains($0.key) }
        reloadDay()
        reconcileMeetings()
    }

    func showDay(offset: Int) {
        dayOffset = min(max(offset, -7), 30)
        reloadDay()
    }

    func openInCalendarApp() {
        AppHandoff.openApplication(bundleID: AppHandoff.calendarBundleID)
    }

    /// Etkinliği Calendar'da gösterir. Biçim Calendar'ın kendi ikili dosyasında geçen
    /// `ical://ekevent/%@?method=show&options=more` ile aynıdır (belgelenmemiş; MeetingBar da kullanır).
    /// Bağlantı kurulamazsa en azından Calendar açılır. Toplantı bağlantısı "Katıl" düğmesinde kalır.
    func open(_ event: UpcomingEvent) {
        let identifier = event.calendarItemID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ""
        let url = identifier.isEmpty ? nil : URL(string: "ical://ekevent/\(identifier)?method=show&options=more")
        AppHandoff.open(url, fallbackBundleID: AppHandoff.calendarBundleID)
    }

    private func reloadDay() {
        guard isStarted, hasAccess else { dayEvents = []; return }
        let calendar = Calendar.current
        guard let start = calendar.date(byAdding: .day, value: dayOffset, to: today),
              let end = calendar.date(byAdding: .day, value: 1, to: start) else { return }
        let now = currentDate()
        dayEvents = fetch(from: start, to: end)
            .filter { dayOffset != 0 || $0.end > now || $0.isAllDay }
            .filter { includesAllDayEvents || !$0.isAllDay }
    }

    private func fetch(from start: Date, to end: Date) -> [UpcomingEvent] {
        let selected: [EKCalendar]? = hiddenCalendarIDs.isEmpty ? nil
            : store.calendars(for: .event).filter { !hiddenCalendarIDs.contains($0.calendarIdentifier) }
        if let selected, selected.isEmpty { return [] }
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: selected)
        return store.events(matching: predicate)
            .sorted { $0.startDate < $1.startDate }
            .map { event in
                UpcomingEvent(
                    id: MeetingRules.key(identifier: event.eventIdentifier ?? event.calendarItemIdentifier, start: event.startDate),
                    calendarItemID: event.calendarItemIdentifier,
                    title: event.title ?? "Adsız etkinlik",
                    start: event.startDate,
                    end: event.endDate,
                    calendarColor: event.calendar?.color,
                    meetingURL: Self.meetingURL(in: event),
                    isAllDay: event.isAllDay
                )
            }
    }

    /// Bildirimdeki "Sonra": başlangıçtan bir dakika önce yeniden hatırlatılır.
    func snooze(_ event: UpcomingEvent) {
        guard let date = MeetingRules.snoozeDate(start: event.start, now: currentDate()) else { return }
        snoozedEvents[event.id] = date
        reconcileMeetings()
    }

    /// Yoklama yok: zamanı gelenler bildirilir, sonra yalnızca **bir sonraki** ana kadar uyuyan tek görev kurulur.
    /// Takvim değiştiğinde (`EKEventStoreChanged`) yeniden kurulur.
    private func reconcileMeetings() {
        reminderTask?.cancel()
        reminderTask = nil
        guard isStarted else { return }
        let now = currentDate()
        let meetings = agenda.map { MeetingRules.Meeting(key: $0.id, start: $0.start) }
        let due = MeetingRules.due(meetings, now: now, lead: reminderLeadTime, reminded: remindedEventIDs, snoozed: snoozedEvents)
        if !due.isEmpty {
            for meeting in due {
                remindedEventIDs.insert(meeting.key)
                snoozedEvents[meeting.key] = nil
            }
            // Aynı anda birden çok toplantı: bağlantısı olan öne çıkar, ötekiler sayıyla belirtilir.
            let events = due.compactMap { meeting in agenda.first { $0.id == meeting.key } }
            if let event = events.first(where: { $0.meetingURL != nil }) ?? events.first {
                let title = events.count > 1 ? "\(event.title) ve \(events.count - 1) toplantı daha" : event.title
                lastReminded = event
                onMeetingSoon?(event, title, MeetingRules.minutes(until: event.start, now: now))
            }
        }
        let near = MeetingRules.approaching(meetings, now: now).flatMap { meeting in agenda.first { $0.id == meeting.key } }
        if near != approaching {
            let changed = (near != nil) != (approaching != nil)
            approaching = near
            if changed { onApproachingChange?(near != nil) }
        }
        guard let wake = MeetingRules.nextWake(meetings, now: now, lead: reminderLeadTime, reminded: remindedEventIDs,
                                               snoozed: snoozedEvents) else { return }
        reminderTask = Task { [weak self] in
            // Uyanma, tarihe yuvarlanır: görev birkaç ms erken dönerse aynı an için yeniden uyunur.
            try? await Task.sleep(for: .seconds(max(wake.timeIntervalSinceNow, 0) + 0.05))
            guard !Task.isCancelled else { return }
            self?.reconcileMeetings()
        }
    }

    private static func meetingURL(in event: EKEvent) -> URL? {
        if let url = event.url, MeetingRules.isMeetingLink(url) { return url }
        let text = [event.location, event.notes].compactMap { $0 }.joined(separator: " ")
        guard !text.isEmpty, let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        return detector.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap(\.url)
            .first(where: MeetingRules.isMeetingLink)
    }
}
