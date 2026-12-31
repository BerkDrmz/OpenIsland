import AppKit
import IslandCore
import notify

/// Uygulamanın "sinir sistemi": ekranlara göre pencere denetleyicilerini oluşturur, servis
/// olaylarını tüm adaların durum makinelerine yayınlar ve ayarları uygular.
///
/// İmleç dururken hiçbir zamanlayıcı veya fare yoklaması çalışmaz. Dock önizlemeleri yalnızca
/// gelen fare olaylarında ekran kenarını kontrol eder. Diğer
/// tetikleyiciler olaydır: ekran bildirimi, dağıtık bildirim, NSTrackingArea, drag destination,
/// Core Audio geri çağrısı, CGEventTap, IOKit güç bildirimi, NSProgress yayını, Carbon kısayolu.
@MainActor
final class IslandCoordinator {
    private let environment: AppEnvironment
    private var controllers: [CGDirectDisplayID: NotchWindowController] = [:]
    private let gestures = TrackpadGestureRouter()
    private var scrollMonitor: Any?
    private var clickMonitor: Any?
    private var accessibilityObserver: NSObjectProtocol?
    private var accessibilityCheck: Task<Void, Never>?
    private var isAccessibilityTrusted = AXIsProcessTrusted()
    /// Genişletilmiş görünümlerin içerik miktarı (yeni ekranlardaki adalara da uygulanır).
    private var contentHints = ExpandedContent()
    private var unlockCooldown = UnlockFeedback.Cooldown()
    private var unlockGate: UnlockVisibilityGate?
    private var startupUnlockPending = false
    private var isStarted = false

    init(environment: AppEnvironment) {
        self.environment = environment
    }

    func stop() {
        isStarted = false
        cancelUnlockVisibilityWait()
        startupUnlockPending = false
        unlockCooldown = .init()
        environment.lifecycle.stop()
        accessibilityCheck?.cancel()
        accessibilityCheck = nil
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        scrollMonitor = nil
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
        if let accessibilityObserver {
            DistributedNotificationCenter.default().removeObserver(accessibilityObserver)
        }
        accessibilityObserver = nil
        controllers.values.forEach { $0.close() }
        controllers.removeAll()
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true
        let env = environment
        // İzin durumları yalnızca Ayarlar > Sistem Erişimi açıldığında okunur (açılışta iş yok).

        env.screens.onChange = { [weak self] _ in
            env.system.recover()
            self?.reconcileScreens()
        }
        env.screens.onExternalChange = { [weak self] name, kind in
            guard let self, self.environment.preferences.displayNotices else { return }
            self.broadcast(.noticeRequested(.displayChanged(name: name, kind: kind)))
        }
        env.preferences.onChange = { [weak self] in self?.applyPreferences() }
        reconcileScreens()
        wireServices()
        Notifier.requestAuthorization()
        startInputHandling()
        observeAccessibilityTrust()

        env.shelf.restore()
        env.media.start()
        env.calendar.start()
        // Ses aygıtı izleyicisi her zaman açık: HUD ses kontrolü aygıt değişimine bağlı.
        // Bildirim ayarı yalnızca bildirimin gösterilip gösterilmeyeceğini belirler.
        env.audioOutput.start()
        if env.preferences.audioDeviceNotices { env.bluetooth.start() }
        env.lifecycle.start()
        env.updates.checkIfDue(enabled: env.preferences.checksForUpdates)
        env.preferences.enableLaunchAtLoginOnFirstRun()
        env.energy.onChange = { [weak self] in self?.applyPreferences() }
        env.energy.start()
        applyPreferences()
        IslandDiagnostics.shared?.log("controls: accessibility=\(AXIsProcessTrusted()) quit-enabled=\(env.preferences.quitOnLastWindowClose) quit-monitor=\(env.quitOnClose.isMonitoring)")
        observeContentHints()

        if let value = ProcessInfo.processInfo.environment["OPENISLAND_MIXER_SCRIPT"], let pid = pid_t(value) {
            IslandDiagnostics.shared?.runMixerScript(environment: env, pid: pid)
        } else if ProcessInfo.processInfo.environment["OPENISLAND_PERFORMANCE_SCRIPT"] == "1",
           let controller = controllers.values.first {
            IslandDiagnostics.shared?.runPerformanceScript(on: controller, environment: environment)
        } else if ProcessInfo.processInfo.environment["OPENISLAND_DIAGNOSTICS_SCRIPT"] == "1",
           let controller = controllers.values.first {
            IslandDiagnostics.shared?.runScript(on: controller, environment: env)
        }
        // Yalnız tanı koşusu: gerçek fareyle sekme bazlı aç/kapa ölçümü için açılış sekmesi (OPENISLAND_START_TAB=media…).
        if ProcessInfo.processInfo.environment["OPENISLAND_DIAGNOSTICS"] != nil,
           let tab = ProcessInfo.processInfo.environment["OPENISLAND_START_TAB"].flatMap(ExpandedTab.init(rawValue:)) {
            controllers.values.forEach { $0.model.send(.selectTab(tab)) }
        }

        startupUnlockPending = env.preferences.unlockNotices
        presentStartupUnlockIfReady()
    }

    private func presentStartupUnlockIfReady() {
        guard startupUnlockPending, primaryController != nil else { return }
        startupUnlockPending = false
        triggerUnlockNotice(earlyLogin: CommandLine.arguments.contains("--openisland-early-login"))
    }

    // MARK: - Ekranlar

    /// Tek ekranlık sunumlar (ilk kurulum karşılaması): donanım çentikli ekranın adası, yoksa ilk ada.
    var primaryController: NotchWindowController? {
        controllers.values.first { $0.screen.hasNotch } ?? controllers.values.first
    }

    private func reconcileScreens(updatePresentation: Bool = true) {
        let targets = environment.screens.targets(for: environment.preferences.displayTarget)
        let targetIDs = Set(targets.map(\.id))

        if let window = unlockGate?.window,
           controllers.values.contains(where: { $0.panel === window && !targetIDs.contains($0.screen.id) }) {
            cancelUnlockVisibilityWait()
        }
        for (id, controller) in controllers where !targetIDs.contains(id) {
            controller.close()
            controllers[id] = nil
        }
        for screen in targets {
            if let controller = controllers[screen.id] {
                if updatePresentation || controller.screen != screen {
                    controller.update(screen: screen)
                } else {
                    controller.applyPreferences()
                }
            } else {
                let controller = NotchWindowController(screen: screen, environment: environment)
                controller.onExpanded = { [weak self] in self?.environment.clipboard.refresh() }
                controller.setContent(contentHints)
                controllers[screen.id] = controller
                applyMotion(to: controller.model)
                syncContext(into: controller.model)
                controller.setFullscreen(environment.fullscreen.state[screen.id] ?? false,
                                         behavior: environment.preferences.effectiveFullscreenBehavior)
            }
        }
        presentStartupUnlockIfReady()
    }

    /// Yeni oluşturulan adayı mevcut servis durumlarıyla eşitler.
    private func syncContext(into model: IslandViewModel) {
        model.send(.mediaPlaybackChanged(isPlaying: environment.media.isPlaying))
        model.send(.timerRunningChanged(isRunning: showsTimerActivity))
        model.send(.shelfCountChanged(environment.shelf.items.count))
        model.send(.transferActiveChanged(isActive: environment.transfers.isActive))
        model.send(.meetingSoonChanged(isActive: showsMeetingLight))
        model.send(.holdChanged(isHeld: environment.hold.isHeld))
        model.send(.demoModeChanged(isOn: environment.preferences.demoMode))
    }

    /// Kanatlardaki zamanlayıcı etkinliği: zamanlayıcı çalışıyor ve ayar açık.
    private var showsTimerActivity: Bool {
        environment.focusTimer.isRunning && environment.preferences.timerActivity && !environment.focusTimer.isWingHidden
    }

    private var showsMeetingLight: Bool { environment.calendar.approaching != nil && environment.preferences.meetingReminders }

    private func broadcast(_ event: IslandEvent) {
        controllers.values.forEach { $0.model.send(event) }
    }

    /// One visible island and one shared debounce for launch, wake and unlock.
    private func triggerUnlockNotice(earlyLogin: Bool = false) {
        guard isStarted, environment.preferences.unlockNotices, unlockGate == nil,
              unlockCooldown.allows(at: .now), let controller = primaryController else { return }
        let gate = UnlockVisibilityGate(window: controller.panel, earlyLogin: earlyLogin, canPresent: { [weak self] in
            guard let self, !self.environment.lifecycle.sessionInactive,
                  let session = CGSessionCopyCurrentDictionary() as? [String: Any],
                  session[kCGSessionOnConsoleKey as String] as? Bool == true else { return false }
            // 31 Aralık 2026: erken oturumda `kCGSessionLoginDoneKey` beklenmez. Bayrak yalnız açılış öğeleri
            // aşamasında (şifreden ~20 sn sonra) gelir; masaüstü ve ada çok önce görünür. Görünürlük (aşağıdaki
            // örtülme denetimi) ve konsol oturumu yeterlidir.
            // The wake event can arrive while the login window still owns the screen.
            return session["CGSSessionScreenIsLocked"] as? Bool != true
        }) { [weak self, weak controller] visible in
            guard let self else { return }
            self.unlockGate = nil
            guard visible, self.isStarted, self.environment.preferences.unlockNotices, let controller,
                  self.controllers[controller.screen.id] === controller,
                  self.unlockCooldown.consume(at: .now) else { return }
            controller.model.send(.noticeRequested(.unlocked))
            LifecycleLog.note(earlyLogin ? "early-login: görünür adada kilit animasyonu istendi" : "unlock: geri bildirim istendi")
        }
        unlockGate = gate
        gate.start()
    }

    private func cancelUnlockVisibilityWait() {
        unlockGate?.cancel()
        unlockGate = nil
    }

    /// Ekran kilitlendi: yarım kalan kilit açılma geri bildirimi iptal edilir, açık ada kapanır.
    private func handleLock() {
        cancelUnlockVisibilityWait()
        broadcast(.systemLocked)
    }

    // MARK: - Servis → durum makinesi

    private func wireServices() {
        let env = environment
        env.media.onSessionEnd = { [weak self] in self?.broadcast(.mediaSessionEnded) }
        env.media.onPlaybackChange = { [weak self] isPlaying in
            self?.broadcast(.mediaPlaybackChanged(isPlaying: isPlaying))
        }
        env.focusTimer.onWingHiddenChange = { [weak self] in
            guard let self else { return }
            self.broadcast(.timerRunningChanged(isRunning: self.showsTimerActivity))
        }
        env.focusTimer.onRunningChange = { [weak self] _ in
            guard let self else { return }
            self.broadcast(.timerRunningChanged(isRunning: self.showsTimerActivity))
        }
        env.shelf.onCountChange = { [weak self] count in
            self?.broadcast(.shelfCountChanged(count))
        }
        env.hud.onHUD = { [weak self] payload in
            self?.broadcast(.hudRequested(payload))
        }
        env.hold.onChange = { [weak self] isHeld in
            self?.broadcast(.holdChanged(isHeld: isHeld))
            // Modal menus/previews can suspend hover delivery. Reconcile once when the hold ends.
            if !isHeld { self?.controllers.values.forEach { $0.reconcilePointerExit() } }
        }
        QuickLookController.shared.onVisibilityChange = { isVisible in
            isVisible ? env.hold.begin() : env.hold.end()
        }
        env.transfers.onActiveChange = { [weak self] isActive in
            self?.broadcast(.transferActiveChanged(isActive: isActive))
        }
        env.transfers.onFinished = { [weak self] name, url in
            self?.broadcast(.noticeRequested(.transferFinished(name: name, url: url)))
        }
        env.transfers.onEnded = { [weak self] name, outcome in
            self?.broadcast(.noticeRequested(.transferEnded(name: name, outcome: outcome)))
        }
        env.network.onChange = { [weak self] available in
            self?.broadcast(.noticeRequested(.networkChanged(isAvailable: available)))
        }
        env.power.onEvent = { [weak self] event in
            guard env.preferences.batteryNotices else { return }
            self?.broadcast(.noticeRequested(.power(event)))
        }
        env.audioOutput.onNotice = { [weak self] device, connected in
            guard let self, self.environment.preferences.audioDeviceNotices else { return }
            // IOBluetooth owns classic device connections. CoreAudio remains the fallback
            // and continues to handle HDMI/AirPlay routing and volume-device recovery.
            guard !device.isBluetooth || device.isBluetoothLE || !self.environment.bluetooth.isMonitoring else { return }
            self.broadcast(.noticeRequested(.audioOutput(name: device.name, kind: device.kind, connected: connected)))
        }
        env.bluetooth.onConnected = { [weak self] name, kind in
            guard let self, self.environment.preferences.audioDeviceNotices else { return }
            self.broadcast(.noticeRequested(.audioOutput(name: name, kind: kind, connected: true)))
        }
        env.bluetooth.onDisconnected = { [weak self] name, kind in
            guard let self, self.environment.preferences.audioDeviceNotices else { return }
            self.broadcast(.noticeRequested(.audioOutput(name: name, kind: kind, connected: false)))
        }
        env.audioOutput.onDefaultOutputChange = {
            env.hud.recover()
        }
        env.lifecycle.onWake = { [weak self] in
            env.screens.refresh()
            env.hud.recover()
            env.media.recover()
            env.system.recover()
            env.focusTimer.reconcileDeadline()
            env.updates.checkIfDue(enabled: env.preferences.checksForUpdates)
            self?.reconcileScreens()
            self?.triggerUnlockNotice()
        }
        env.lifecycle.onClockChange = { env.focusTimer.reconcileDeadline() }
        env.lifecycle.onUnlock = { [weak self] in
            // A wake may already be waiting for this same screen to become available.
            if let gate = self?.unlockGate { gate.checkVisibility() }
            else { self?.triggerUnlockNotice() }
        }
        env.lifecycle.onLock = { [weak self] in
            self?.handleLock()
        }
        env.media.onTrackChange = { [weak self] info in
            guard env.preferences.trackChangeNotices else { return }
            self?.broadcast(.noticeRequested(.nowPlaying(title: info.title, artist: info.artist)))
        }
        env.calendar.onApproachingChange = { [weak self] _ in
            guard let self else { return }
            self.broadcast(.meetingSoonChanged(isActive: self.showsMeetingLight))
        }
        env.onNoticeHandled = { [weak self] in self?.broadcast(.noticeHandled) }
        env.calendar.onMeetingSoon = { [weak self] event, title, minutes in
            guard env.preferences.meetingReminders else { return }
            self?.broadcast(.noticeRequested(.meeting(title: title, minutes: minutes, url: event.meetingURL)))
        }
        env.focusTimer.onFinished = { [weak self] title in
            self?.broadcast(.noticeRequested(.timerFinished(title: title)))
        }
        env.colorPicker.onPicked = { [weak self] hex in
            self?.broadcast(.noticeRequested(.colorPicked(hex: hex)))
        }
        env.shelf.onAirDropSent = { [weak self] count in
            self?.broadcast(.noticeRequested(.airDropSent(count: count)))
        }
        env.hotKey.onPressed = { [weak self] action in self?.handleShortcut(action) }
        env.fullscreen.onChange = { [weak self] _ in self?.applyFullscreenState() }
        gestures.onNextTrack = { env.media.nextTrack() }
        gestures.onPreviousTrack = { env.media.previousTrack() }
        gestures.onVolumeStep = { env.hud.adjustVolume(by: $0) }
    }

    // MARK: - Girdi

    /// Hover ve sürükle-bırak her pencerenin kendi tracking area / drag destination'ıyla gelir.
    /// Burada yalnızca yerel scroll izleyicisi var: yalnızca imleç kendi panelimizin üzerindeyken çağrılır.
    private func startInputHandling() {
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            let consumed = MainActor.assumeIsolated { self?.routeScroll(event) ?? false }
            return consumed ? nil : event
        }
        // Yalnız tıklamada çalışır; olay tüketilmez, ada her zamanki gibi tepki verir.
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            MainActor.assumeIsolated { self?.handleDoubleClick(event) }
            return event
        }
    }

    /// Adanın boş bir yerine çift tıklama, kanattaki Pomodoro süresini bu çalışma için gizler; tekrar çift tıklama geri
    /// getirir. Düğme, alan gibi tıklamayı kendisi işleyen bir öğeye yapılan çift tıklama sayılmaz (iki kez basılmış olur).
    private func handleDoubleClick(_ event: NSEvent) {
        let timer = environment.focusTimer
        guard event.clickCount == 2, timer.isRunning, environment.preferences.timerActivity,
              let window = event.window,
              controllers.values.contains(where: { $0.panel === window || $0.sensor === window }),
              let content = window.contentView, let hit = content.hitTest(event.locationInWindow),
              !Self.handlesClicks(hit, within: content)
        else { return }
        timer.isWingHidden.toggle()
        if environment.preferences.hapticsEnabled {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
    }

    /// Görünüm ya da adanın içindeki üstlerinden biri tıklamayı kendisi işliyor mu (kontrol, metin ya da kendi
    /// `mouseDown`ı olan görünüm)? Tarama içerik görünümünde durur: pencerenin çerçeve görünümü (`NSNextStepFrame`)
    /// kendi `mouseDown`ını taşır ve her tıklamayı "işlenmiş" gösterir. Kapalı adanın görünmez sensörü sayılmaz: onun
    /// tıklaması adayı açmaktan ibarettir.
    static func handlesClicks(_ view: NSView, within content: NSView) -> Bool {
        let base = class_getMethodImplementation(NSView.self, #selector(NSView.mouseDown(with:)))
        var node: NSView? = view
        while let current = node {
            if current is SensorView { return false }
            if current is NSControl || current is NSText { return true }
            if class_getMethodImplementation(type(of: current), #selector(NSView.mouseDown(with:))) != base { return true }
            if current === content { return false }
            node = current.superview
        }
        return false
    }

    /// Dinlenmede jestler görünmez sensöre, açıkken görsel panele gelir.
    private func routeScroll(_ event: NSEvent) -> Bool {
        guard environment.preferences.gesturesEnabled,
              let controller = controllers.values.first(where: { $0.panel === event.window || $0.sensor === event.window })
        else { return false }
        return gestures.handle(event, phase: controller.model.machine.phase)
    }

    private func applyFullscreenState() {
        let behavior = environment.preferences.effectiveFullscreenBehavior
        for (id, controller) in controllers {
            controller.setFullscreen(environment.fullscreen.state[id] ?? false, behavior: behavior)
        }
    }

    /// Kısayol: imlecin bulunduğu ekrandaki ada (yoksa ilki).
    private func handleShortcut(_ action: ShortcutAction) {
        let mouse = NSEvent.mouseLocation
        let controller = controllers.values.first { $0.screen.frame.containsInclusive(mouse) } ?? controllers.values.first
        switch action {
        case .toggle: controller?.toggleFromKeyboard()
        case .tab(let tab):
            guard environment.preferences.visibleTabs.contains(tab) else { return }
            controller?.toggleFromKeyboard(tab: tab)
        }
    }

    // MARK: - Erişilebilirlik izni (yoklamasız)

    /// TCC Erişilebilirlik listesi değiştiğinde sistem `com.apple.accessibility.api` dağıtık
    /// bildirimini yayınlar. Bildirim, güven durumu güncellenmeden hemen önce gelebildiğinden
    /// iki kısa, tek seferlik kontrol yapılır. Önceki sürümdeki 2 sn'lik sonsuz yoklamanın yerini alır.
    private func observeAccessibilityTrust() {
        accessibilityObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.accessibility.api"), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleAccessibilityCheck() }
        }
    }

    private func scheduleAccessibilityCheck() {
        accessibilityCheck?.cancel()
        accessibilityCheck = Task { [weak self] in
            for delay in [0.3, 1.2] {
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                self?.accessibilityTrustMayHaveChanged()
            }
        }
    }

    private func accessibilityTrustMayHaveChanged() {
        let trusted = AXIsProcessTrusted()
        guard trusted != isAccessibilityTrusted else { return }
        isAccessibilityTrusted = trusted
        environment.permissions.refresh()
        environment.clipboard.setShortcutMonitoring(trusted)
        environment.quitOnClose.configure(enabled: environment.preferences.quitOnLastWindowClose)
        environment.dockPreviews.configure(enabled: environment.preferences.dockWindowPreviews)
    }

    // MARK: - İçerik miktarı

    /// Genişletilmiş gövdenin boyutunu belirleyen sayıları izler. Yoklama yok: Observation yalnızca bu
    /// sayılardan biri değiştiğinde tek bir geri çağrı verir; değer uygulanıp yeniden abone olunur.
    private func observeContentHints() {
        let env = environment
        let hints = withObservationTracking {
            ExpandedContent(clipboardItems: env.clipboard.items.count, shelfItems: env.shelf.items.count,
                            upcomingEvents: env.calendar.events.count, reminders: env.reminders.items.count,
                            launcherItems: env.launcher.items.count)
        } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { if self?.isStarted == true { self?.observeContentHints() } } }
        }
        contentHints = hints
        for controller in controllers.values { controller.setContent(hints) }
    }

    // MARK: - Ayarlar

    private func applyPreferences() {
        let prefs = environment.preferences
        if !prefs.unlockNotices { cancelUnlockVisibilityWait() }
        environment.audioMixer.setSystemAudioCaptureEnabled(prefs.systemAudioCaptureEnabled)
        environment.permissions.dockPreviewsEnabled = prefs.dockWindowPreviews
        environment.quitOnClose.configure(enabled: prefs.quitOnLastWindowClose)
        environment.dockPreviews.configure(enabled: prefs.dockWindowPreviews)
        environment.system.privateEnabled = prefs.systemPrivateSensors
        environment.system.slowPolling = EnergyRules.savesEnergy(isEnabled: prefs.energySaving,
            lowPowerMode: environment.energy.isLowPowerMode, thermal: environment.energy.thermal)
        if prefs.audioDeviceNotices { environment.bluetooth.start() } else { environment.bluetooth.stop() }
        let visibleTabs = prefs.visibleTabs
        for controller in controllers.values {
            controller.model.configure(prefs.islandConfiguration)
            controller.model.hapticsEnabled = prefs.hapticsEnabled
            applyMotion(to: controller.model)
            controller.model.send(.demoModeChanged(isOn: prefs.demoMode))
            // Kapatılan modülün sekmesi açıksa (veya son sekmeyse) Nook'a dönülür.
            if !visibleTabs.contains(controller.model.machine.context.lastTab) {
                controller.model.send(.selectTab(.nook))
            }
        }
        reconcileScreens(updatePresentation: false)
        // Ses tuşları ve sistem ses değişimleri adada HUD açmaz; jestler doğrudan yayınlar.
        environment.hud.setObservesVolume(false)
        environment.clipboard.excludedBundleIDs = Set(prefs.clipboardExcludedApps)
        environment.clipboard.retention = prefs.clipboardRetention
        environment.calendar.hiddenCalendarIDs = Set(prefs.hiddenCalendars)
        environment.calendar.reminderLeadTime = TimeInterval(prefs.meetingLeadMinutes) * 60
        broadcast(.meetingSoonChanged(isActive: showsMeetingLight))
        if prefs.clipboardHistoryEnabled { environment.clipboard.start() } else { environment.clipboard.stop() }
        environment.hotKey.apply(prefs.globalHotKey ? prefs.shortcuts : [:])
        gestures.reversesTrackDirection = prefs.reversesMediaSwipe

        // Yalnızca açık olan olay kaynakları dinlenir; kapalıysa hiçbir geri çağrı kurulmaz.
        if prefs.networkNotices { environment.network.start() } else { environment.network.stop() }
        if prefs.batteryNotices { environment.power.start() } else { environment.power.stop() }
        if prefs.transferActivity { environment.transfers.start() } else { environment.transfers.stop() }
        broadcast(.timerRunningChanged(isRunning: showsTimerActivity))
        if prefs.effectiveFullscreenBehavior == .alwaysShow { environment.fullscreen.stop() } else { environment.fullscreen.start() }
        applyFullscreenState()
    }

    /// Pil tasarrufunda (Düşük Güç Modu / ısınma) hareket kısalır ve müzik nabzı sabitlenir; kayıtlı Hareket ayarı
    /// değişmez, tasarruf bitince seçili stile dönülür.
    private func applyMotion(to model: IslandViewModel) {
        let prefs = environment.preferences
        let saving = EnergyRules.savesEnergy(isEnabled: prefs.energySaving, lowPowerMode: environment.energy.isLowPowerMode,
                                             thermal: environment.energy.thermal)
        let style: MotionStyle = saving ? .reduced : prefs.motionStyle
        if model.motionStyle != style { model.motionStyle = style }
        if model.energySaving != saving { model.energySaving = saving }
    }
}

/// Wait for the window to become visible, not for a guessed login-animation delay.
@MainActor
final class UnlockVisibilityGate {
    private(set) weak var window: NSWindow?
    private let canPresent: () -> Bool
    private var action: ((Bool) -> Void)?
    private var observer: NSObjectProtocol?
    private let earlyLogin: Bool
    private var sessionTokens: [Int32] = []
    private var timeout: Task<Void, Never>?

    init(window: NSWindow, earlyLogin: Bool = false, canPresent: @escaping () -> Bool, action: @escaping (Bool) -> Void) {
        self.window = window
        self.earlyLogin = earlyLogin
        self.canPresent = canPresent
        self.action = action
    }

    func start() {
        guard let window, action != nil, observer == nil else { return }
        checkVisibility()
        guard action != nil else { return }
        observer = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification,
                                                          object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkVisibility() }
        }
        // Erken oturumda panel masaüstünden önce hazır olabilir. İlk görünürlüğü
        // kaçırma; sadece bu bekleyiş boyunca ilgili sistem olaylarını dinle.
        if earlyLogin {
            for event in [kCGNotifyGUISessionUserChanged, kCGNotifyGUIConsoleSessionChanged] {
                var token: Int32 = 0
                let status = notify_register_dispatch(event, &token, .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.checkVisibility() }
                }
                if status == NOTIFY_STATUS_OK { sessionTokens.append(token) }
            }
            // İlk okuma ile kayıt arasındaki durum değişikliğini kaçırma.
            checkVisibility()
            guard action != nil else { return }
        }
        let deadline: Duration = earlyLogin ? .seconds(20) : .seconds(1)
        // No periodic wakeups. If the window never appears, abandon the request;
        // a later unlock can still trigger it because no cooldown was consumed.
        timeout = Task { @MainActor [weak self] in
            try? await Task.sleep(for: deadline)
            guard !Task.isCancelled, let self else { return }
            if !self.earlyLogin { self.checkVisibility() }
            self.finish(visible: false)
        }
    }

    func checkVisibility() {
        guard action != nil, let window, window.isVisible, window.occlusionState.contains(.visible),
              canPresent() else { return }
        finish(visible: true)
    }

    private func finish(visible: Bool) {
        guard let action else { return }
        cancel()
        action(visible)
    }

    func cancel() {
        action = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        for token in sessionTokens { notify_cancel(token) }
        sessionTokens.removeAll()
        timeout?.cancel()
        timeout = nil
    }
}
