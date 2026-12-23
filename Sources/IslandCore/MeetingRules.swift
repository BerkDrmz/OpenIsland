import Foundation

/// Toplantı hatırlatmalarının saf zaman kuralları (EventKit'ten bağımsız, sınanabilir).
///
/// Tekrarlanan etkinliklerin her tekrarı aynı `eventIdentifier`'ı taşır; anahtar bu yüzden başlangıcı da içerir.
/// Yoklama yoktur: `nextWake` bir sonraki tek uyanma anını verir.
public enum MeetingRules {
    public struct Meeting: Equatable, Sendable {
        public let key: String
        public let start: Date
        public init(key: String, start: Date) { self.key = key; self.start = start }
    }

    /// Çentik ışığı bu süre içinde başlayacak toplantıyı gösterir.
    public static let approachWindow: TimeInterval = 10 * 60
    public static let leadMinutes = [1, 2, 5, 10, 15]
    /// "Sonra": başlangıçtan bu kadar önce bir kez daha hatırlatılır.
    public static let snoozeLead: TimeInterval = 60

    public static func key(identifier: String, start: Date) -> String {
        "\(identifier)|\(Int(start.timeIntervalSince1970))"
    }

    /// Şimdi hatırlatılması gerekenler: başlamamış, hatırlatma anı gelmiş ve henüz hatırlatılmamış.
    public static func due(_ meetings: [Meeting], now: Date, lead: TimeInterval, reminded: Set<String>,
                           snoozed: [String: Date]) -> [Meeting] {
        meetings.filter { meeting in
            guard meeting.start > now else { return false }
            if let date = snoozed[meeting.key] { return date <= now }
            return !reminded.contains(meeting.key) && meeting.start.addingTimeInterval(-lead) <= now
        }.sorted { $0.start < $1.start }
    }

    /// Işıkta gösterilecek toplantı: son 10 dakikaya giren en yakını.
    public static func approaching(_ meetings: [Meeting], now: Date) -> Meeting? {
        meetings.filter { $0.start > now && $0.start.addingTimeInterval(-approachWindow) <= now }.min { $0.start < $1.start }
    }

    /// Bir sonraki hatırlatma, ışığın açılması ya da toplantının başlaması; hiçbiri yoksa `nil`.
    public static func nextWake(_ meetings: [Meeting], now: Date, lead: TimeInterval, reminded: Set<String>,
                                snoozed: [String: Date]) -> Date? {
        meetings.flatMap { meeting -> [Date] in
            var dates = [meeting.start, meeting.start.addingTimeInterval(-approachWindow)]
            if let date = snoozed[meeting.key] { dates.append(date) }
            else if !reminded.contains(meeting.key) { dates.append(meeting.start.addingTimeInterval(-lead)) }
            return dates
        }.filter { $0 > now }.min()
    }

    /// Ertelenen hatırlatmanın zamanı; başlangıca bir dakikadan az kaldıysa yeniden hatırlatılmaz.
    public static func snoozeDate(start: Date, now: Date) -> Date? {
        let date = start.addingTimeInterval(-snoozeLead)
        return date > now ? date : nil
    }

    private static let meetingHosts = ["zoom.us", "zoomgov.com", "meet.google.com", "teams.microsoft.com", "teams.live.com",
                                       "webex.com", "facetime.apple.com"]

    /// "Katıl" yalnız bilinen toplantı sitelerinin kendi adresinde çıkar. Davet başkasından gelir: ad, sonuna kadar
    /// eşleşir (`zoom.us.ornek.com` geçmez) ve bağlantı https olmalıdır.
    public static func isMeetingLink(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        return meetingHosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// Bildirimdeki dakika (en az 1).
    public static func minutes(until start: Date, now: Date) -> Int {
        max(Int((start.timeIntervalSince(now) / 60).rounded()), 1)
    }
}
