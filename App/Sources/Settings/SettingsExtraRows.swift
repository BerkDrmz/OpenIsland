import AppKit
import IslandCore

/// Sağda özetini gösteren, tıklanınca çoklu seçim menüsü açan satır (takvimler, kaydedilmeyen uygulamalar).
@MainActor
final class SettingsMenuRow: SettingsRow {
    private let title: TextLabel
    private let button = MaintenanceButton(title: "", symbol: nil)
    private let summary: () -> String?
    private let unavailable: String
    private let menuSource: () -> NSMenu

    /// `summary` nil dönerse satır pasiftir ve `unavailable` açıklaması görünür.
    init(_ title: String, symbol: String? = nil, tint: NSColor = .systemGray, summary: @escaping () -> String?,
         unavailable: String = "", menu: @escaping () -> NSMenu) {
        self.title = TextLabel(title, font: .systemFont(ofSize: 13), color: .labelColor)
        self.summary = summary
        self.unavailable = unavailable
        menuSource = menu
        super.init(frame: .zero)
        button.target = self
        button.action = #selector(open)
        addSubview(self.title)
        addSubview(button)
        setIcon(symbol, tint: tint)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    @objc private func open() {
        menuSource().popUp(positioning: nil, at: CGPoint(x: 0, y: button.bounds.maxY + 4), in: button)
    }

    override func refresh() {
        let text = summary()
        button.isEnabled = text != nil
        button.setTitle(text ?? "Seç")
        button.setAccessibilityLabel(title.stringValue + ": " + (text ?? unavailable))
        title.textColor = text == nil ? .disabledControlTextColor : .labelColor
        updateDetail(text == nil && !unavailable.isEmpty ? unavailable : nil)
        needsLayout = true
    }

    override func preferredHeight(width: CGFloat) -> CGFloat { heightFor(controlWidth: button.alignmentSize.width, width: width) }

    override func layout() {
        super.layout()
        let s = button.alignmentSize, right = bounds.width - Self.padding
        placeText(title, textWidth: max(right - s.width - 12 - leading, 40))
        button.setAlignmentFrame(CGRect(x: right - s.width, y: pixelRound((bounds.height - s.height) / 2), width: s.width, height: s.height))
    }
}

/// Klavye kısayolu satırı: kutuya tıklayınca dinler, basılan bileşimi kaydeder. Tuş izleyicisi yalnız dinlerken kuruludur.
@MainActor
final class SettingsShortcutRow: SettingsRow {
    private let title: TextLabel
    private let button = MaintenanceButton(title: "", symbol: nil)
    private let get: () -> KeyShortcut?
    private let set: (KeyShortcut?) -> Void
    private let problem: () -> String?
    private let enabled: () -> Bool
    private let recording: (Bool) -> Void
    private var monitor: Any?
    private var focusObserver: NSObjectProtocol?
    private static let width: CGFloat = 132

    init(_ title: String, symbol: String?, tint: NSColor, get: @escaping () -> KeyShortcut?, set: @escaping (KeyShortcut?) -> Void,
         problem: @escaping () -> String?, enabled: @escaping () -> Bool, recording: @escaping (Bool) -> Void) {
        self.title = TextLabel(title, font: .systemFont(ofSize: 13), color: .labelColor)
        self.get = get
        self.set = set
        self.problem = problem
        self.enabled = enabled
        self.recording = recording
        super.init(frame: .zero)
        button.target = self
        button.action = #selector(toggleRecording)
        addSubview(self.title)
        addSubview(button)
        setIcon(symbol, tint: tint)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    @objc private func toggleRecording() { monitor == nil ? start() : stop() }

    private func start() {
        recording(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) == true } ? nil : event
        }
        focusObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
        refresh()
    }

    private func stop() {
        guard let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
        focusObserver.map(NotificationCenter.default.removeObserver)
        focusObserver = nil
        recording(false)
        refresh()
    }

    /// `true`: olay tüketildi.
    private func handle(_ event: NSEvent) -> Bool {
        if event.type == .leftMouseDown {
            // Kutunun kendisine tıklama düğmenin eylemiyle kapanır; başka yere tıklama vazgeçer.
            if event.window !== window || !button.bounds.contains(button.convert(event.locationInWindow, from: nil)) { stop() }
            return false
        }
        let bare = event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift])
        switch event.keyCode {
        case 53 where bare: break
        case 51 where bare: set(nil)
        default:
            guard let shortcut = KeyShortcut(event: event) else { NSSound.beep(); return true }
            set(shortcut)
        }
        stop()
        return true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stop() }
    }

    override func viewDidHide() {
        super.viewDidHide()
        stop()
    }

    override func refresh() {
        let isEnabled = enabled(), shortcut = get()?.displayText
        if !isEnabled, monitor != nil { stop(); return }
        button.isEnabled = isEnabled
        title.textColor = isEnabled ? .labelColor : .disabledControlTextColor
        button.setTitle(monitor != nil ? "Tuşlara bas…" : shortcut ?? "Kısayol ata")
        button.setAccessibilityLabel(title.stringValue + ": " + (monitor != nil ? "tuşlara bas" : shortcut ?? "kısayol yok"))
        updateDetail(monitor == nil ? problem() : nil, color: .systemOrange)
        needsLayout = true
    }

    override func preferredHeight(width: CGFloat) -> CGFloat { heightFor(controlWidth: Self.width, width: width) }

    override func layout() {
        super.layout()
        let right = bounds.width - Self.padding
        placeText(title, textWidth: max(right - Self.width - 12 - leading, 40))
        let height = button.alignmentSize.height
        button.setAlignmentFrame(CGRect(x: right - Self.width, y: pixelRound((bounds.height - height) / 2), width: Self.width, height: height))
    }

    isolated deinit { stop() }
}
