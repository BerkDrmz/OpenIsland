import IslandCore
import SwiftUI

/// Odak zamanlayıcısı (tek süre, mola yok). Bitiş anı `Date` olarak tutulur; uyanmada ve sistem saati
/// değiştiğinde bitiş görevi aynı tarihe yeniden hizalanır. Arka planda yalnızca bitiş anına kadar uyuyan tek bir görev vardır; halka Core
/// Animation ile akar, geri sayım metni yalnızca görünürken ve saniye sınırlarında güncellenir.
///
/// Oturum (çalışıyor/duraklatıldı) yalnızca durum değiştiğinde saklanır ve uygulama yeniden açılınca sürdürülür
/// (`FocusSessionRestore`). 4 Aralık 2026: kısa/uzun mola fazları kaldırıldı; süre dolunca zamanlayıcı başa döner.
@MainActor
@Observable
final class FocusTimer {
    static let title = "Odak"
    static let tint: Color = .orange
    static let minuteRange: ClosedRange<Int> = 1...180

    enum RunState: Equatable {
        case idle
        case running(end: Date)
        case paused(remaining: TimeInterval)
    }

    private(set) var runState: RunState = .idle
    private(set) var minutes: Double

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored var onRunningChange: ((Bool) -> Void)?
    /// Kalan süre bu çalışmada adanın kanatlarında gösterilmesin (adaya çift tıklama). Zamanlayıcı durunca sıfırlanır;
    /// sonraki başlatmada süre yine görünür.
    @ObservationIgnored var isWingHidden = false {
        didSet { if isWingHidden != oldValue { onWingHiddenChange?() } }
    }
    @ObservationIgnored var onWingHiddenChange: (() -> Void)?
    /// Süre dolduğunda adada gösterilecek başlık.
    @ObservationIgnored var onFinished: ((String) -> Void)?
    @ObservationIgnored private var completionTask: Task<Void, Never>?
    @ObservationIgnored private let history: FocusHistoryStore?
    /// Sürmekte olan çalışma parçasının başlangıcı; parça bitince geçmişe eklenir.
    @ObservationIgnored private var segmentStart: Date?
    /// Çalışan süre bir uzatma mı (bitince yeni oturum sayılmaz)?
    @ObservationIgnored private var isExtension = false

    init(defaults: UserDefaults = .standard, history: FocusHistoryStore? = nil) {
        self.defaults = defaults
        self.history = history
        if let value = defaults.object(forKey: Self.minutesKey) as? Double, value.isFinite {
            minutes = Double(Self.clamp(Int(value.rounded())))
        } else {
            minutes = 25
        }
        // Eski sürümün mola ayarları ve oturum sayacı artık kullanılmıyor.
        for key in ["focusTimer.shortBreakMinutes", "focusTimer.longBreakMinutes", SessionKey.completed] {
            defaults.removeObject(forKey: key)
        }
        restoreSession()
    }

    static func clamp(_ minutes: Int) -> Int { min(max(minutes, minuteRange.lowerBound), minuteRange.upperBound) }

    /// Çalışan oturum değişmez; duraklatılmış oturumun süresi değiştirilirse yeni süreyle sıfırlanır.
    func setMinutes(_ minutes: Double) {
        guard !isRunning, minutes.isFinite else { return }
        let value = Double(Self.clamp(Int(minutes.rounded())))
        guard self.minutes != value else { return }
        self.minutes = value
        defaults.set(value, forKey: Self.minutesKey)
        reset()
    }

    private static let minutesKey = "focusTimer.focusMinutes"

    var isRunning: Bool {
        if case .running = runState { true } else { false }
    }

    var duration: TimeInterval { minutes * 60 }

    func remaining(at date: Date) -> TimeInterval {
        switch runState {
        case .idle: duration
        case .running(let end): max(end.timeIntervalSince(date), 0)
        case .paused(let remaining): remaining
        }
    }

    /// Halka için sabit parametreler: çalışırken yalnızca durum değişiminde yeni animasyon kurulur.
    var progressTiming: TimeProgressView.Timing {
        let duration = duration
        switch runState {
        case .running(let end) where duration > 0:
            return .init(progress: 1, reference: end, rate: 1 / duration, isRunning: true)
        case .paused(let remaining) where duration > 0:
            return .init(progress: 1 - remaining / duration, reference: .distantPast, rate: 0, isRunning: false)
        default:
            return .init(progress: 0, reference: .distantPast, rate: 0, isRunning: false)
        }
    }

    func progress(at date: Date) -> Double {
        guard duration > 0 else { return 0 }
        return 1 - remaining(at: date) / duration
    }

    // MARK: - Kontroller

    func start() {
        let remaining = remaining(at: Date())
        setRunState(.running(end: Date().addingTimeInterval(remaining)))
        reconcileDeadline()
    }

    func pause() {
        guard case .running = runState else { return }
        completionTask?.cancel()
        setRunState(.paused(remaining: remaining(at: Date())))
    }

    /// Süre dolduktan sonra "5 dk daha": aynı oturumun devamı; geçmişte yeni oturum sayılmaz.
    func extend(byMinutes extra: Int) {
        guard runState == .idle else { return }
        setRunState(.running(end: Date().addingTimeInterval(TimeInterval(extra) * 60)))
        isExtension = true
        reconcileDeadline()
    }

    func toggle() { isRunning ? pause() : start() }

    func reset() {
        completionTask?.cancel()
        setRunState(.idle)
    }

    // MARK: - Private

    private func setRunState(_ state: RunState) {
        let wasRunning = isRunning
        let now = Date()
        if case .running(let end) = runState { recordSegment(until: min(now, end), completed: now >= end && !isExtension) }
        runState = state
        if case .idle = state { isExtension = false }
        segmentStart = isRunning ? now : nil
        persistSession()
        if wasRunning != isRunning {
            if !isRunning { isWingHidden = false }
            onRunningChange?(isRunning)
        }
    }

    private func recordSegment(until end: Date, completed: Bool) {
        guard let segmentStart else { return }
        // Saat elle değiştirilse de bir parça oturum süresini aşamaz.
        history?.record(from: max(segmentStart, end.addingTimeInterval(-duration)), to: end, completed: completed)
        self.segmentStart = nil
    }

    // MARK: - Oturumun saklanması

    private enum SessionKey {
        /// Eski sürümden: odak dışı bir fazda (mola) kalmış oturum sürdürülmez.
        static let phase = "focusTimer.session.phase"
        static let state = "focusTimer.session.state"
        static let end = "focusTimer.session.end"
        static let remaining = "focusTimer.session.remaining"
        static let completed = "focusTimer.session.completed"
        static let segmentStart = "focusTimer.session.segmentStart"
    }

    /// Her durum değişiminde (başlat, duraklat, sıfırla, süre doldu) çağrılır; saniye başına yazma yok.
    private func persistSession() {
        defaults.removeObject(forKey: SessionKey.phase)
        if let segmentStart { defaults.set(segmentStart.timeIntervalSince1970, forKey: SessionKey.segmentStart) }
        else { defaults.removeObject(forKey: SessionKey.segmentStart) }
        switch runState {
        case .idle:
            defaults.set("idle", forKey: SessionKey.state)
            defaults.removeObject(forKey: SessionKey.end)
            defaults.removeObject(forKey: SessionKey.remaining)
        case .running(let end):
            defaults.set("running", forKey: SessionKey.state)
            defaults.set(end.timeIntervalSince1970, forKey: SessionKey.end)
            defaults.removeObject(forKey: SessionKey.remaining)
        case .paused(let remaining):
            defaults.set("paused", forKey: SessionKey.state)
            defaults.set(remaining, forKey: SessionKey.remaining)
            defaults.removeObject(forKey: SessionKey.end)
        }
    }

    /// Açılışta bir kez. Geri çağrılar henüz bağlanmadığından durum doğrudan yazılır; koordinatör yeni adaları
    /// `isRunning` ile eşitler.
    private func restoreSession() {
        if let phase = defaults.string(forKey: SessionKey.phase), phase != "focus" {
            runState = .idle
            persistSession()
            return
        }
        let end = (defaults.object(forKey: SessionKey.end) as? Double).map(Date.init(timeIntervalSince1970:))
        segmentStart = (defaults.object(forKey: SessionKey.segmentStart) as? Double).map(Date.init(timeIntervalSince1970:))
        let restored = FocusSessionRestore.resolve(
            state: defaults.string(forKey: SessionKey.state), end: end,
            remaining: defaults.object(forKey: SessionKey.remaining) as? Double,
            phaseDuration: duration, now: Date()
        )
        switch restored {
        case .idle:
            runState = .idle
        case .running(let end):
            runState = .running(end: end)
            reconcileDeadline()
        case .paused(let remaining):
            runState = .paused(remaining: remaining)
        case .finishedWhileClosed:
            // Süre uygulama kapalıyken doldu: oturum yine de geçmişte sayılır.
            if let end { recordSegment(until: end, completed: true) }
            runState = .idle
            persistSession()
        }
    }

    /// Stops runtime work without altering the persisted deadline/session.
    func shutdown() {
        completionTask?.cancel()
        completionTask = nil
    }

    /// Olay güdümlü: uyanma/saat değişimi dışında ek bir yoklama veya periyodik timer yok.
    func reconcileDeadline(at date: Date = Date()) {
        guard case .running(let end) = runState else { return }
        completionTask?.cancel()
        let remaining = end.timeIntervalSince(date)
        guard remaining > 0 else {
            complete()
            return
        }
        completionTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(remaining))
            guard !Task.isCancelled else { return }
            // ContinuousClock ile Date farklı saatlerdir: erken uyanma/saat düzeltmesinde
            // fazı erken tamamlamak yerine hâlâ geçerli bitiş tarihini yeniden kontrol et.
            self?.reconcileDeadline()
        }
    }

    private func complete() {
        setRunState(.idle)
        NSSound(named: "Glass")?.play()
        onFinished?("Odak tamamlandı")
        Notifier.post(title: "Odak oturumu tamamlandı", body: "\(Int(minutes)) dakikalık süre doldu.")
    }
}
