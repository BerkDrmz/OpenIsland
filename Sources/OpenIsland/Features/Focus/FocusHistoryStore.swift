import Foundation
import IslandCore

/// Odak geçmişi: gün başına toplam süre ve tamamlanan oturum sayısı. Yalnız bir çalışma parçası bittiğinde yazılır;
/// saniye başına iş yoktur. Veri yalnız bu Mac'te, kullanıcıya özel dosyada durur.
@MainActor
@Observable
final class FocusHistoryStore {
    private(set) var days: [String: FocusHistoryRules.Day] = [:]
    @ObservationIgnored private let storeURL: URL
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private let writer = CoalescedWriter(label: "OpenIsland.focus.history")

    init(storeURL: URL = AppPaths.support.appendingPathComponent("focus-history.json"), calendar: Calendar = .current) {
        self.storeURL = storeURL
        self.calendar = calendar
        let loaded = SafeStorage.loadJSON([String: FocusHistoryRules.Day].self, at: storeURL)
        if loaded.isUnreadable { _ = SafeStorage.setAside(storeURL) }
        days = loaded.value ?? [:]
    }

    /// Başlatmadan duraklatma/bitişe kadarki tek çalışma parçası.
    func record(from start: Date, to end: Date, completed: Bool) {
        guard end > start else { return }
        days = FocusHistoryRules.adding(from: start, to: end, completed: completed, to: days, calendar: calendar)
        let days = days, url = storeURL
        writer.submit {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            if let data = try? encoder.encode(days) { SafeStorage.writePrivate(data, to: url) }
        }
    }

    func today(at now: Date = Date()) -> FocusHistoryRules.Day { FocusHistoryRules.today(days, now: now, calendar: calendar) }
    func week(at now: Date = Date()) -> [FocusHistoryRules.Day] { FocusHistoryRules.week(days, now: now, calendar: calendar) }
    func weekdayIndex(at now: Date = Date()) -> Int { FocusHistoryRules.weekdayIndex(of: now, calendar: calendar) }

    func flush() { writer.flush() }
}
