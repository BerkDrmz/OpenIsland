import Foundation

/// Odak geçmişinin saf kuralları: çalışılan süre günlere bölünür; gün ve hafta (pazartesi başlar) toplamları çıkarılır.
public enum FocusHistoryRules {
    public struct Day: Codable, Equatable, Sendable {
        public var seconds: TimeInterval
        /// Süresi sonuna kadar dolan oturumlar.
        public var sessions: Int

        public init(seconds: TimeInterval = 0, sessions: Int = 0) {
            self.seconds = seconds
            self.sessions = sessions
        }
    }

    /// Saklanan gün sayısı (iki yıl); eskisi yeni kayıt eklenirken silinir.
    public static let keptDays = 731

    /// Yerel takvimdeki gün: "2026-12-24".
    public static func key(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// Bir çalışma parçasını (başlat → duraklat/bitir) ekler; gece yarısını geçen parça iki güne bölünür.
    public static func adding(from start: Date, to end: Date, completed: Bool, to days: [String: Day], calendar: Calendar) -> [String: Day] {
        var days = days
        var cursor = start
        while cursor < end {
            guard let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: cursor)), midnight > cursor else { break }
            let stop = min(midnight, end)
            days[key(cursor, calendar: calendar), default: Day()].seconds += stop.timeIntervalSince(cursor)
            cursor = stop
        }
        if completed { days[key(end, calendar: calendar), default: Day()].sessions += 1 }
        if let oldest = calendar.date(byAdding: .day, value: -keptDays, to: end) {
            let limit = key(oldest, calendar: calendar)
            days = days.filter { $0.key >= limit }
        }
        return days
    }

    public static func today(_ days: [String: Day], now: Date, calendar: Calendar) -> Day {
        days[key(now, calendar: calendar)] ?? Day()
    }

    /// `now`ın haftası, pazartesiden pazara yedi gün.
    public static func week(_ days: [String: Day], now: Date, calendar: Calendar) -> [Day] {
        let start = calendar.startOfDay(for: now)
        let offset = weekdayIndex(of: now, calendar: calendar)
        return (0..<7).map { index in
            calendar.date(byAdding: .day, value: index - offset, to: start).flatMap { days[key($0, calendar: calendar)] } ?? Day()
        }
    }

    /// Pazartesi 0 … pazar 6.
    public static func weekdayIndex(of date: Date, calendar: Calendar) -> Int {
        (calendar.component(.weekday, from: date) + 5) % 7
    }

    /// "0 dk", "45 dk", "2 sa", "1 sa 20 dk".
    public static func text(_ seconds: TimeInterval) -> String {
        let minutes = Int((max(seconds, 0) / 60).rounded(.down))
        let hours = minutes / 60, rest = minutes % 60
        if hours == 0 { return "\(rest) dk" }
        return rest == 0 ? "\(hours) sa" : "\(hours) sa \(rest) dk"
    }
}
