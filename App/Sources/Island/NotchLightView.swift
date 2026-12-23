import AppKit
import IslandCore

/// Çentik ışığı: kapalı adada süren işin ilerlemesi, çentiğin çevresini saran 2 pt'lik çizgidir; kanat açılmaz, menü çubuğu
/// örtülmez. Odak ve toplantı geri sayar (kalan parça kısalır), indirme ve şarkı dolar. Çizgi render sunucusunda akar:
/// uygulama yalnız durum değişince çalışır, saniyelik metin ve sürekli canlanan nabız yoktur.
@MainActor
final class NotchLightView: FlippedView, IslandContentView {
    private let activity: CompactActivity
    private let model: IslandViewModel
    private let environment: AppEnvironment
    private let light: TimeProgressLayerView
    private lazy var observer = Observer(track: { [environment, activity] in
        switch activity {
        case .media:
            _ = environment.media.nowPlaying; _ = environment.media.isPlaying; _ = environment.media.pulseNSColor
            _ = environment.preferences.albumColoredPulse
        case .timer: _ = environment.focusTimer.runState
        case .meeting: _ = environment.calendar.approaching
        case .transfer: _ = environment.transfers.fraction
        case .shelf: break
        }
    }, apply: { [weak self] in self?.update() })

    init(activity: CompactActivity, model: IslandViewModel, environment: AppEnvironment) {
        self.activity = activity
        self.model = model
        self.environment = environment
        let countsDown = activity == .timer || activity == .meeting
        light = TimeProgressLayerView(style: .notch(lineWidth: IslandLayoutEngine.NotchLight.lineWidth,
                                                    bottomRadius: IslandLayoutEngine.NotchLight.bottomRadius - IslandLayoutEngine.NotchLight.rim,
                                                    countsDown: countsDown))
        super.init(frame: .zero)
        light.setAccessibilityElement(false)
        addSubview(light)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        observer.start()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    func fittingFrameSize(canvas: CGSize, metrics: NotchMetrics) -> CGSize {
        IslandLayoutEngine.layout(for: .compact(activity), metrics: metrics).size
    }

    func refresh() { update() }

    private func update() {
        let track = NSColor.white.withAlphaComponent(Palette.increasedContrast ? 0.34 : 0.16)
        switch activity {
        case .media:
            let media = environment.media
            let color = environment.preferences.albumColoredPulse ? (media.pulseNSColor ?? Palette.pulse) : Palette.pulse
            if let info = media.nowPlaying, info.duration > 0 {
                let rate = (info.playbackRate > 0 ? info.playbackRate : 1) / info.duration
                light.configure(timing: .init(progress: info.elapsed / info.duration, reference: info.timestamp, rate: rate,
                                              isRunning: media.isPlaying), tint: color, track: track)
            } else {
                // Canlı yayın: süre yok, çizgi bütün hâlde durur.
                light.configure(timing: .init(progress: 1, reference: .distantPast, rate: 0, isRunning: false), tint: color, track: track)
            }
            setAccessibilityLabel(media.nowPlaying.map { "Şimdi çalıyor: \($0.title)" } ?? "Medya")
        case .timer:
            let timer = environment.focusTimer
            light.configure(timing: timer.progressTiming, tint: .systemOrange, track: track)
            setAccessibilityLabel("\(FocusTimer.title), kalan \(timer.remaining(at: .now).rounded(.up).clockString)")
        case .meeting:
            guard let event = environment.calendar.approaching else { return }
            light.configure(timing: .init(progress: 1, reference: event.start, rate: 1 / MeetingRules.approachWindow, isRunning: true),
                            tint: .systemRed, track: track)
            setAccessibilityLabel("\(event.title), saat \(event.start.formatted(date: .omitted, time: .shortened))")
        case .transfer:
            let transfers = environment.transfers
            light.configure(timing: .init(progress: transfers.fraction, reference: .distantPast, rate: 0, isRunning: false),
                            tint: .systemBlue, track: track)
            setAccessibilityLabel("\(transfers.primaryName ?? "Aktarım"), yüzde \(Int(transfers.fraction * 100))")
        case .shelf: break
        }
    }

    override func layout() {
        super.layout()
        let constants = IslandLayoutEngine.NotchLight.self
        // Çizgi donanım çentiğinin dışındaki siyah payda; üst ucu ekranın kenarına kadar uzar.
        let inset = constants.topRadius + constants.rim
        light.frame = CGRect(x: inset, y: -constants.lineWidth, width: bounds.width - 2 * inset,
                             height: bounds.height - constants.rim + constants.lineWidth)
    }

    isolated deinit { observer.stop(); light.stopAnimation() }
}
