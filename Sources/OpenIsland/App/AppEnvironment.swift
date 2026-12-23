import AppKit

/// Kompozisyon kökü: tüm servislerin tek örneği burada yaşar ve görünümlere enjekte edilir.
@MainActor
final class AppEnvironment {
    let preferences = Preferences()
    let system = SystemMonitor()
    let audioMixer = AudioMixerController()
    let quitOnClose = QuitOnCloseService()
    let dockPreviews = DockPreviewController()
    let maintenance = MaintenanceController()
    let permissions = PermissionsCenter()
    let screens = ScreenManager()
    let media: MediaController
    let shelf = ShelfStore()
    let hud = HUDController()
    let mirror: CameraMirror
    let clipboard = ClipboardHistory()
    let colorPicker = ColorPickerService()
    /// İsteğe bağlı bağlantıdan indirme; yalnız kullanıcı basınca çalışır.
    let linkDownloader = LinkDownloader()
    let focusHistory: FocusHistoryStore
    let focusTimer: FocusTimer
    let eventStore = EventStoreProvider()
    let calendar: CalendarService
    let reminders: RemindersService
    let notes = NotesStore()
    let launcher = LauncherStore()
    let power = PowerMonitor()
    let audioOutput = AudioOutputMonitor()
    let bluetooth = BluetoothConnectionMonitor()
    let transfers = TransferMonitor()
    let network = NetworkMonitor()
    let hotKey = HotKeyService()
    let fullscreen = FullscreenMonitor()
    let lifecycle = SystemLifecycleMonitor()
    let updates = UpdateChecker()
    /// Düşük Güç Modu ve ısı durumu (pil tasarrufu).
    let energy = EnergyStateMonitor()
    /// Sistem arayüzleri (Quick Look, AirDrop, dosya seçici) açıkken adayı açık tutar.
    let hold = IslandHold()
    /// SwiftUI'nin Ayarlar sahnesini açan eylem; adanın kök görünümü göründüğünde SwiftUI ortamından alınır
    /// (AppKit'ten açmanın desteklenen yolu `openSettings` eylemidir).
    var settingsAction: (() -> Void)?
    /// Bildirim düğmesi işini yaptı: bildirim bütün ekranlarda kapanır (koordinatör bağlar).
    var onNoticeHandled: (() -> Void)?

    init(mirror: CameraMirror? = nil, media: MediaController = MediaController()) {
        self.media = media
        focusHistory = FocusHistoryStore()
        focusTimer = FocusTimer(history: focusHistory)
        self.mirror = mirror ?? CameraMirror()
        calendar = CalendarService(provider: eventStore)
        reminders = RemindersService(provider: eventStore)
        shelf.hold = hold
        linkDownloader.hold = hold
        linkDownloader.shelf = shelf
        launcher.hold = hold
        dockPreviews.onRequestScreenAccess = { [weak self] in
            guard let self else { return }
            self.permissions.resolve(.screenCapture, reminders: self.reminders, calendar: self.calendar)
        }
        permissions.onStateChange = { [weak clipboard, weak media = self.media, weak quitOnClose, weak dockPreviews, weak preferences] kind, state in
            if kind == .accessibility {
                clipboard?.setShortcutMonitoring(state == .granted)
                quitOnClose?.configure(enabled: preferences?.quitOnLastWindowClose == true)
            }
            if kind == .clipboard { clipboard?.accessChanged() }
            if kind == .accessibility || kind == .screenCapture {
                dockPreviews?.configure(enabled: preferences?.dockWindowPreviews == true)
            }
            if state == .granted, let bundleID = PermissionsCenter.automationTargets[kind] {
                media?.recoverAutomation(for: bundleID)
            }
        }
    }

    /// Ada menüsünden Ayarlar: uygulama önce etkinleştirilir (erişilebilirlik tek pencerede, Dock simgesi yok).
    func openSettings() {
        NSApp.activate()
        settingsAction?()
    }

    func shutdown() {
        maintenance.shutdown()
        system.stop()
        audioMixer.shutdown()
        quitOnClose.stop()
        dockPreviews.stop()
        permissions.stop()
        launcher.shutdown()
        notes.flush()
        shelf.flush()
        clipboard.flush()
        focusTimer.shutdown()
        focusHistory.flush()
        SpacePresentationController.shared.tearDown()
        updates.stop()
        media.stop()
        mirror.stop()
        hud.setObservesVolume(false)
        clipboard.stop()
        linkDownloader.shutdown()
        power.stop()
        audioOutput.stop()
        bluetooth.stop()
        transfers.stop()
        network.stop()
        calendar.stop()
        reminders.shutdown()
        hotKey.stop()
        fullscreen.stop()
        screens.stop()
        lifecycle.stop()
        energy.stop()
    }
}
