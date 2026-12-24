import AppKit
import IslandCore

/// Sistem sekmesi: işlemci, ekran kartı ve bellek halkaları, dikey ekran ve klavye ışığı kaydırıcıları, altta depolama.
/// Sekme görünürken ölçer (`panelDidAppear`), gizlenince durur. Halka değişimi Core Animation yayıdır; değerler yalnız
/// değişen etiketi yeniden çizer.
@MainActor
final class SystemPanelView: FlippedView, IslandPanel {
    /// VoiceOver sırası: göstergeler, kaydırıcılar, depolama.
    func axNavigationRank(of view: NSView) -> Int? {
        if [cpu, gpu, memory].contains(where: { view.isDescendant(of: $0) }) { return 2 }
        return view.isDescendant(of: storage) ? 0 : 1
    }
    private let system: SystemMonitor
    private let cpu = GaugeTile(title: "CPU", tint: Glass.blue)
    private let gpu = GaugeTile(title: "GPU", tint: Glass.green)
    private let memory = GaugeTile(title: "Bellek", tint: NSColor(srgbRed: 1, green: 0.7, blue: 0.25, alpha: 1))
    private let brightness: LightSliderView
    private let keyboard: LightSliderView
    private let storage: StorageTile
    private lazy var observer = Observer(track: { [system] in
        _ = system.temperatures; _ = system.uptime; _ = system.cpu; _ = system.gpu; _ = system.memory
        _ = system.pressure; _ = system.brightness; _ = system.keyboardBacklight; _ = system.storage
    }, apply: { [weak self] in self?.update() })

    init(system: SystemMonitor) {
        self.system = system
        brightness = LightSliderView(title: "Parlaklık", symbol: "sun.max.fill", system: system) { system.setBrightness($0) }
        keyboard = LightSliderView(title: "Klavye ışığı", symbol: "light.max", system: system) { system.setKeyboardBacklight($0) }
        storage = StorageTile(system: system)
        super.init(frame: .zero)
        for (tile, name) in [(cpu, "CPU"), (gpu, "GPU")] {
            let help = "Kullanım ve \(name) için eşleşen sensörlerin son okumadaki en yüksek sıcaklığı. Ortalama değildir. Yaklaşık 2 saniyede yenilenir; güç tasarrufunda 4 saniye. Sensör gruplaması macOS tarafından belgelenmemiştir."
            tile.toolTip = help
            tile.setAccessibilityHelp(help)
        }
        [cpu, gpu, memory, brightness, keyboard, storage].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    /// Uyku hâlindeki ön kurulum: son ölçülen değerlerle etiketler doldurulur (örnekleme başlamaz).
    func prewarm() { update() }

    func didShow() {
        system.panelDidAppear()
        observer.start()
    }

    func didHide() {
        observer.stop()
        system.panelDidDisappear()
    }

    private func update() {
        cpu.set(fraction: system.cpu, detail: Self.temperature(system.temperatures?.cpu))
        gpu.set(fraction: system.gpu, detail: Self.temperature(system.temperatures?.gpu))
        if let m = system.memory {
            // Basınç yalnız renkle değil, yazıyla da bildirilir.
            let warning: (tint: NSColor, text: String)? = switch system.pressure {
            case .normal: nil
            case .warning: (NSColor(srgbRed: 1, green: 0.45, blue: 0.2, alpha: 1), "Bellek basıncı yüksek")
            case .critical: (Glass.red, "Bellek basıncı kritik")
            }
            let used = "\(Self.gigabytes.string(fromByteCount: Int64(m.usedBytes))) / \(Self.bytes(m.totalBytes))"
            // ByteCountFormatter sıfırı "Sıfır KB" yazıyor.
            let swap = m.swapUsedBytes == 0 ? "Takas yok" : "Takas \(Self.short(m.swapUsedBytes))"
            memory.set(fraction: m.usedFraction, detail: used, second: warning?.text ?? "Sıkıştırılmış \(Self.short(m.compressedBytes)) · \(swap)", tint: warning?.tint)
            let help = "Mac'in toplam RAM kullanımıdır; OpenIsland'in kendi kullanımı değildir. Bellek basıncı: \(warning == nil ? "Normal" : system.pressure == .critical ? "Kritik" : "Yüksek"). Sıkıştırılmış \(Self.bytes(m.compressedBytes)), \(m.swapUsedBytes == 0 ? "takas yok" : "takas \(Self.bytes(m.swapUsedBytes))")."
            if memory.toolTip != help { memory.toolTip = help; memory.setAccessibilityHelp(help) }
        } else {
            memory.set(fraction: nil, detail: "")
            memory.toolTip = nil
            memory.setAccessibilityHelp(nil)
        }
        brightness.set(value: system.brightness, enabled: system.canAdjustBrightness)
        keyboard.set(value: system.keyboardBacklight, enabled: system.canAdjustKeyboard)
        storage.update(system)
    }

    override func layout() {
        super.layout()
        let gap = Glass.gap, storageHeight: CGFloat = 54, h = max(bounds.height - gap - storageHeight, 0)
        let sliderWidth: CGFloat = 46
        let gaugeWidth = max((bounds.width - 2 * sliderWidth - 4 * gap) / 3, 0)
        var x: CGFloat = 0
        for tile in [cpu, gpu, memory] {
            tile.frame = pixelRect(CGRect(x: x, y: 0, width: gaugeWidth, height: h))
            x += gaugeWidth + gap
        }
        for slider in [brightness, keyboard] {
            slider.frame = pixelRect(CGRect(x: x, y: 0, width: sliderWidth, height: h))
            x += sliderWidth + gap
        }
        storage.frame = CGRect(x: 0, y: h + gap, width: bounds.width, height: storageHeight)
    }

    private static func temperature(_ celsius: Double?) -> String { celsius.map { "\(Int($0.rounded()))° sıcaklık" } ?? "sıcaklık okunamıyor" }

    /// Aynı biçimlendirici yeniden kullanılır (SwiftUI sürümü her değerde yenisini kuruyordu; çıktı aynı).
    private static let formatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .memory
        f.allowedUnits = [.useGB, .useMB]
        f.includesUnit = true
        return f
    }()
    /// Birim bir kez yazılır ("12.38 / 16 GB"): iki birim karoya sığmaz.
    private static let gigabytes: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .memory
        f.allowedUnits = [.useGB]
        f.includesUnit = false
        return f
    }()

    private static func bytes(_ value: UInt64) -> String { formatter.string(fromByteCount: Int64(value)) }
    private static let decimal: NumberFormatter = {
        let f = NumberFormatter()
        f.maximumFractionDigits = 1
        return f
    }()
    /// GB cinsinden tek ondalık, birimsiz.
    private static func short(_ value: UInt64) -> String { decimal.string(from: NSNumber(value: Double(value) / 1_073_741_824)) ?? "" }
}

// MARK: - Göstergeler

/// Halkalı gösterge karosu: halkanın içinde yüzde, altında ad ve en çok iki ayrıntı satırı.
private final class GaugeTile: GlassTile {
    private let ring = TimeProgressLayerView(style: .ring(lineWidth: 5))
    private let value = TextLabel("—", font: Fonts.rounded(13, .bold), alignment: .center)
    private let title: TextLabel
    private let detail = TextLabel("", font: Fonts.caption2, color: Palette.secondary, alignment: .center)
    private let second = TextLabel("", font: Fonts.caption2, color: Palette.secondary, alignment: .center)
    private let tint: NSColor

    init(title text: String, tint: NSColor) {
        self.tint = tint
        title = TextLabel(text, font: NSFont.systemFont(ofSize: 12, weight: .semibold), alignment: .center)
        super.init()
        for label in [detail, second] { label.minimumScaleFactor = 0.85 }
        for label in [value, title, detail, second] { label.setAccessibilityElement(false) }
        [ring, value, title, detail, second].forEach(addSubview)
        setAccessibilityElement(true)
        setAccessibilityRole(.unknown)
        setAccessibilityLabel("\(text) kullanımı")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    func set(fraction: Double?, detail text: String, second secondText: String = "", tint custom: NSColor? = nil) {
        // Halka yalnız tam yüzde değişince canlanır; ölçüm gürültüsü yeni animasyon kurmaz.
        let shown = ((fraction ?? 0) * 100).rounded() / 100
        ring.configure(timing: .init(progress: shown, reference: .distantPast, rate: 0, isRunning: false), tint: custom ?? tint, track: Glass.track)
        value.set(fraction.map(Glass.percent) ?? "—")
        detail.set(text)
        second.set(secondText)
        setAccessibilityValue([fraction.map(Glass.percent) ?? "okunamıyor", text, secondText].filter { !$0.isEmpty }.joined(separator: ", "))
    }

    override func layout() {
        super.layout()
        let size: CGFloat = 50, w = bounds.width
        // Halkalar üç karoda aynı hizadadır; ikinci ayrıntı satırı olmayan karoda altı boş kalır.
        let lines = title.lineHeight + 2 * detail.lineHeight - 1
        let top = max((bounds.height - size - 3 - lines) / 2, 5)
        ring.frame = pixelRect(CGRect(x: (w - size) / 2, y: top, width: size, height: size))
        value.frame = CGRect(x: ring.frame.minX, y: ring.frame.midY - value.lineHeight / 2, width: size, height: value.lineHeight)
        var y = top + size + 3
        title.frame = CGRect(x: 6, y: y, width: max(w - 12, 0), height: title.lineHeight)
        y += title.lineHeight
        detail.frame = CGRect(x: 6, y: y, width: max(w - 12, 0), height: detail.lineHeight)
        second.frame = CGRect(x: 6, y: y + detail.lineHeight - 1, width: max(w - 12, 0), height: second.lineHeight)
    }
}

// MARK: - Ekran ve klavye ışığı

/// Dikey ışık kaydırıcısı; ayarlanamıyorsa yerinde soluk simge ve "Yok" yazan karo durur.
private final class LightSliderView: FlippedView {
    private let slider: LevelSlider
    private let unavailable = GlassTile()
    private let icon: SymbolView
    private let text = TextLabel("Yok", font: Fonts.caption2, color: Palette.secondary, alignment: .center)
    private let set: (Float) -> Void
    private weak var system: SystemMonitor?

    init(title: String, symbol: String, system: SystemMonitor, set: @escaping (Float) -> Void) {
        self.set = set
        self.system = system
        slider = LevelSlider(axis: .vertical, symbol: symbol, symbolSize: 14, showsValue: false)
        icon = SymbolView(symbol, size: 14, weight: .semibold, color: Palette.tertiary)
        super.init(frame: .zero)
        slider.cornerRadius = Glass.radius
        slider.target = self
        slider.action = #selector(changed(_:))
        slider.setAccessibilityLabel(title)
        slider.toolTip = title
        text.setAccessibilityElement(false)
        unavailable.toolTip = "\(title): kullanılamıyor"
        unavailable.setAccessibilityElement(true)
        unavailable.setAccessibilityRole(.staticText)
        unavailable.setAccessibilityValue("\(title): kullanılamıyor")
        [icon, text].forEach(unavailable.addSubview)
        [slider, unavailable].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    func set(value: Float?, enabled: Bool) {
        let available = value != nil && enabled
        slider.isHidden = !available
        unavailable.isHidden = available
        if let value, available, !isTracking { slider.doubleValue = Double(value) }
    }

    private var isTracking = false

    @objc private func changed(_ sender: LevelSlider) {
        // Sürükleme dışındaki her değişiklik (bırakma, klavye, VoiceOver) tek adımdır: ölçüm hemen yeniden devralır.
        // Önceden yalnız fare bırakma izlemeyi bitiriyordu; klavyeyle değişiklikten sonra kaydırıcı güncellenmiyordu.
        let type = NSApp.currentEvent?.type
        let dragging = type == .leftMouseDown || type == .leftMouseDragged
        if !isTracking { isTracking = true; system?.setAdjusting(true) }
        set(Float(sender.doubleValue))
        if !dragging { isTracking = false; system?.setAdjusting(false) }
    }

    override func layout() {
        super.layout()
        slider.setAlignmentFrame(bounds)
        unavailable.frame = bounds
        icon.frame = icon.drawingFrame(centeredIn: CGRect(x: 0, y: bounds.height - 31, width: bounds.width, height: 30))
        text.frame = CGRect(x: 0, y: (bounds.height - 30 - text.lineHeight) / 2, width: bounds.width, height: text.lineHeight)
    }
}

// MARK: - Depolama

private final class StorageTile: GlassTile {
    private static let buttonSize: CGFloat = 22
    private let system: SystemMonitor
    private let badge = SymbolBadge("internaldrive.fill", size: 11, radius: 6, fill: NSColor(srgbRed: 0.36, green: 0.36, blue: 0.385, alpha: 1))
    private let name = TextLabel("", font: NSFont.systemFont(ofSize: 12, weight: .semibold))
    /// Birden çok disk varsa ad bir menüdür.
    private let picker = MenuField(frame: .zero, pullsDown: false)
    private let usage = TextLabel("", font: Fonts.rounded(10, .medium), color: Palette.secondary)
    private let clock = SymbolView("clock", size: 9, color: Palette.secondary)
    private let uptime = TextLabel("", font: Fonts.caption2, color: Palette.secondary)
    private let cleanup = PillButton("Temizle", symbol: "sparkles") { StorageCleanupWindow.shared.show() }
    private let refresh: PillButton
    private let settings: PillButton
    private let bar = LevelBarView()
    private let barGroup = FlippedView()
    private let loading = TextLabel("Depolama bilgisi okunuyor veya disk kullanılamıyor.", font: Fonts.caption2, color: Palette.secondary)
    private var selectedID = "/"
    private var volumes: [StorageVolume] = []

    init(system: SystemMonitor) {
        self.system = system
        refresh = PillButton(nil, symbol: "arrow.clockwise") { system.refreshStorage() }
        settings = PillButton(nil, symbol: "arrow.up.right") {
            if let url = URL(string: "x-apple.systempreferences:com.apple.Storage-Settings.extension") { NSWorkspace.shared.open(url) }
        }
        super.init()
        picker.font = name.font
        picker.alignsTitleRight = false
        picker.target = self
        picker.action = #selector(pick(_:))
        picker.toolTip = "Dahili veya harici disk seç"
        picker.setAccessibilityLabel("Disk")
        picker.setAccessibilityHelp("Dahili veya harici disk seç")
        for (button, label) in [(refresh, "Depolama bilgisini yenile"), (settings, "macOS Depolama ayarlarını aç"), (cleanup, "Depolama temizliğini aç")] {
            button.applyGlass(height: Self.buttonSize)
            button.toolTip = label
            button.setAccessibilityLabel(label)
            button.setAccessibilityHelp(label)
        }
        bar.trackColor = Glass.track
        bar.tint = NSColor(white: 0.95, alpha: 1)
        barGroup.addSubview(bar)
        usage.setAccessibilityElement(false)
        usage.minimumScaleFactor = 0.82
        barGroup.setAccessibilityElement(true)
        barGroup.setAccessibilityRole(.unknown)
        [badge, name, picker, usage, clock, uptime, cleanup, refresh, settings, barGroup, loading].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    private var selected: StorageVolume? { volumes.first { $0.id == selectedID } ?? volumes.first }

    func update(_ system: SystemMonitor) {
        let text = "\(Self.uptimeText(system.uptime)) açık"
        if uptime.stringValue != text {
            uptime.set(text)
            uptime.toolTip = "Mac'in çalışma süresi"
            uptime.setAccessibilityLabel("Çalışma süresi")
            needsLayout = true
        }
        if system.storage != volumes {
            volumes = system.storage
            if !volumes.contains(where: { $0.id == selectedID }) { selectedID = volumes.first?.id ?? "/" }
            picker.removeAllItems()
            for v in volumes { picker.addItem(withTitle: v.name); picker.lastItem?.representedObject = v.id }
            showVolume()
        }
    }

    private func showVolume() {
        let volume = selected, multiple = volumes.count > 1
        picker.isHidden = volume == nil || !multiple
        name.isHidden = volume == nil || multiple
        for view in [badge, usage, barGroup] as [NSView] { view.isHidden = volume == nil }
        loading.isHidden = volume != nil
        if let volume {
            if let index = volumes.firstIndex(where: { $0.id == volume.id }) { picker.selectItem(at: index) }
            badge.icon.set(volume.isInternal ? "internaldrive.fill" : "externaldrive.fill", animated: false)
            name.set(volume.name)
            bar.setLevel(volume.usedFraction, animated: false)
            usage.set("\(Self.pair(volume.used, volume.total)) · \(Self.bytes(volume.available)) boş")
            barGroup.setAccessibilityLabel("\(volume.name) depolama alanı")
            barGroup.setAccessibilityValue("\(Self.bytes(volume.used)) kullanılıyor, \(Self.bytes(volume.available)) boş, \(Self.bytes(volume.total)) toplam")
        }
        needsLayout = true
    }

    @objc private func pick(_ sender: NSPopUpButton) {
        guard let id = sender.selectedItem?.representedObject as? String else { return }
        selectedID = id
        showVolume()
    }

    override func layout() {
        super.layout()
        let side: CGFloat = 9, size = Self.buttonSize, row = CGRect(x: 0, y: 7, width: bounds.width, height: size)
        var right = bounds.width - side
        for button in [settings, refresh] {
            button.frame = CGRect(x: right - size, y: row.minY, width: size, height: size)
            right -= size + 6
        }
        let cw = cleanup.preferredWidth + 4
        cleanup.frame = CGRect(x: right - cw, y: row.minY, width: cw, height: size)
        right -= cw + 10
        let uw = pixelCeil(uptime.exactWidth)
        uptime.frame = CGRect(x: right - uw, y: row.midY - uptime.lineHeight / 2, width: uw, height: uptime.lineHeight)
        let s = clock.layoutSize
        clock.frame = clock.drawingFrame(layoutOrigin: CGPoint(x: uptime.frame.minX - 4 - s.width, y: row.midY - s.height / 2))
        right = uptime.frame.minX - 4 - s.width - 10
        badge.frame = CGRect(x: side, y: row.minY, width: size, height: size)
        let x = side + size + 8
        let nameWidth = max(min(picker.isHidden ? name.naturalWidth : picker.preferredWidth, 130, right - x), 0)
        name.frame = CGRect(x: x, y: row.midY - name.lineHeight / 2, width: nameWidth, height: name.lineHeight)
        picker.setAlignmentFrame(CGRect(x: x, y: row.midY - MenuField.height / 2, width: nameWidth, height: MenuField.height))
        let ux = x + nameWidth + 8
        usage.frame = CGRect(x: ux, y: row.midY - usage.lineHeight / 2, width: max(min(usage.naturalWidth, right - ux), 0), height: usage.lineHeight)
        barGroup.frame = pixelRect(CGRect(x: side, y: row.maxY + 7, width: max(bounds.width - 2 * side, 0), height: 9))
        bar.frame = barGroup.bounds
        loading.frame = CGRect(x: side, y: (bounds.height - loading.lineHeight) / 2, width: max(right - side, 0), height: loading.lineHeight)
    }

    private static func uptimeText(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        let days = total / 86_400, hours = total % 86_400 / 3_600, minutes = total % 3_600 / 60
        if days > 0 { return "\(days)g \(hours)s" }
        return hours > 0 ? "\(hours)s \(minutes)dk" : "\(minutes)dk"
    }

    /// "176.14 / 245.11 GB": iki değerin birimi aynıysa bir kez yazılır.
    private static func pair(_ used: Int64, _ total: Int64) -> String {
        let a = bytes(used), b = bytes(total)
        guard let unit = b.split(whereSeparator: \.isWhitespace).last, a.hasSuffix(unit) else { return "\(a) / \(b)" }
        return "\(a.dropLast(unit.count).trimmingCharacters(in: .whitespaces)) / \(b)"
    }

    private static func bytes(_ value: Int64) -> String { ByteCountFormatter.string(fromByteCount: value, countStyle: .file) }
}
