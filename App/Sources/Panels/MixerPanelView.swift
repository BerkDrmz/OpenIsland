import AppKit
import CoreAudio
import IslandCore

/// Ses mikseri: üstte çıkış ve mikrofon karoları, altında sistem sesleri ve uygulamaların ortak karosu; hepsi birlikte
/// kayar, "Ayarlar" ve "Çık" altta sabittir. Satırlar kalıcıdır ve yalnız değişen değer güncellenir (seviye değişimi
/// satırları yeniden kurmaz).
@MainActor
final class MixerPanelView: FlippedView, IslandPanel {
    private let mixer: AudioMixerController
    private let header = TextLabel("Uygulamalar", font: NSFont.systemFont(ofSize: 11, weight: .semibold), color: Palette.secondary)
    private let routes = TextLabel("", font: Fonts.caption2, color: Palette.secondary, alignment: .right)
    private let scroll = NSScrollView()
    private let document = FlippedView()
    private let output: DeviceControlView
    private let system: DeviceControlView
    private let input: DeviceControlView
    private let applications = GlassTile()
    private let routingNotice = TextLabel("", font: Fonts.caption, color: .secondaryLabelColor)
    private var rows: [pid_t: ApplicationRowView] = [:]
    private var order: [pid_t] = []
    private let errorLabel = TextLabel("", font: Fonts.caption2, color: .systemOrange)
    private let errorClose = PlainButton()
    private let errorIcon = SymbolView("xmark", size: 13, color: Palette.primary)
    private static let footerHeight: CGFloat = 24
    private let settingsButton: PillButton
    private let quitButton = PillButton("Çık", symbol: "power") { NSApp.terminate(nil) }
    private lazy var observer = Observer(track: { [mixer] in
        _ = mixer.systemAudioCaptureEnabled
        _ = mixer.devices; _ = mixer.applications; _ = mixer.output; _ = mixer.systemOutput; _ = mixer.input
        _ = mixer.outputLevel; _ = mixer.inputLevel; _ = mixer.error; _ = mixer.volumes; _ = mixer.routes; _ = mixer.activeRouteCount
    }, apply: { [weak self] in self?.update() })

    init(mixer: AudioMixerController, settings: @escaping () -> Void) {
        self.mixer = mixer
        settingsButton = PillButton("Ayarlar", symbol: "gearshape", action: settings)
        output = DeviceControlView(title: "Çıkış", symbol: "speaker.wave.2.fill", mixer: mixer,
                                   selector: kAudioHardwarePropertyDefaultOutputDevice, input: false, hasLevel: true)
        system = DeviceControlView(title: "Sistem sesleri", symbol: "bell.fill", mixer: mixer,
                                   selector: kAudioHardwarePropertyDefaultSystemOutputDevice, input: false, hasLevel: false)
        input = DeviceControlView(title: "Mikrofon", symbol: "mic.fill", mixer: mixer,
                                  selector: kAudioHardwarePropertyDefaultInputDevice, input: true, hasLevel: true)
        super.init(frame: .zero)
        // SwiftUI `ScrollView`: dikey kaydırma çubuğu sistem tercihindeki biçimde, kendiliğinden gizlenir.
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = document
        [output, input, system, header, routes, routingNotice, applications].forEach(document.addSubview)
        routingNotice.isHidden = true
        routingNotice.maximumLines = 0
        errorLabel.maximumLines = 0
        errorClose.addSubview(errorIcon)
        errorClose.setAccessibilityLabel("Hata mesajını kapat")
        errorClose.action = { [mixer] in mixer.clearError() }
        for pill in [settingsButton, quitButton] { pill.applyGlass(height: Self.footerHeight) }
        quitButton.textColor = Glass.softRed
        quitButton.symbolColor = Glass.softRed
        routes.isHidden = true
        [scroll, errorLabel, errorClose, settingsButton, quitButton].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    /// Uyku hâlinde: veri ana iş parçacığı dışında okunur ve gelir gelmez satırlar (uygulama simgeleriyle) kurulur. İlk
    /// açılışta kurulum ~24 ms sürüyor ve açılış yayının ortasında kare kaçırıyordu (2 Kasım, gerçek fareyle ölçüldü).
    func prewarm() {
        mixer.prefetch()
        prewarmRows.start()
    }

    private lazy var prewarmRows: Observer = Observer(track: { [mixer] in _ = mixer.applications; _ = mixer.devices }, apply: { [weak self] in
        guard let self, !self.mixer.applications.isEmpty || !self.mixer.devices.isEmpty else { return }
        self.update()
        self.prewarmRows.stop()
        NotificationCenter.default.post(name: ExpandedContentView.panelPreparedContent, object: self)
    })
    func didShow() {
        prewarmRows.stop()
        let t0 = CACurrentMediaTime()
        mixer.showPanel()
        let t1 = CACurrentMediaTime()
        observer.start()
        if FrameDriver.isLogging {
            FrameDriver.note(String(format: "mixer.didShow showPanel %.2f ms, observer %.2f ms", (t1 - t0) * 1000, (CACurrentMediaTime() - t1) * 1000))
        }
    }
    func didHide() { observer.stop(); mixer.hidePanel() }

    private func update() {
        let count = mixer.activeRouteCount
        routes.isHidden = count == 0
        routes.set(count > 0 ? "\(count) özel ses yolu" : "")
        output.update(id: mixer.output, level: mixer.outputLevel)
        system.update(id: mixer.systemOutput, level: nil)
        input.update(id: mixer.input, level: mixer.inputLevel)
        routingNotice.isHidden = mixer.routingNotice == nil
        routingNotice.set(mixer.routingNotice ?? "")
        let visible = mixer.visibleApplications
        let ids = visible.map(\.id)
        for (id, row) in rows where !ids.contains(id) { row.removeFromSuperview(); rows[id] = nil }
        for app in visible {
            if let row = rows[app.id] { row.update(app) } else {
                let row = ApplicationRowView(app: app, mixer: mixer)
                rows[app.id] = row
                applications.addSubview(row)
            }
        }
        order = ids
        for (index, id) in ids.enumerated() { rows[id]?.showsSeparator = index > 0 }
        applications.isHidden = ids.isEmpty
        header.isHidden = ids.isEmpty
        errorLabel.isHidden = mixer.error == nil
        errorClose.isHidden = mixer.error == nil
        errorLabel.set(mixer.error ?? "")
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let footerH = Self.footerHeight, footerY = bounds.height - footerH
        let sw = settingsButton.preferredWidth + 6, qw = quitButton.preferredWidth + 6
        settingsButton.frame = CGRect(x: 0, y: footerY, width: sw, height: footerH)
        quitButton.frame = CGRect(x: w - qw, y: footerY, width: qw, height: footerH)
        var bottom = footerY
        if !errorLabel.isHidden {
            let xs = errorIcon.layoutSize
            let ew = w - 8 - xs.width
            let eh = errorLabel.height(forWidth: ew)
            bottom -= 10 + max(eh, xs.height)
            errorLabel.frame = CGRect(x: 0, y: bottom, width: ew, height: eh)
            errorIcon.place(asLabelOf: errorClose, layoutOrigin: CGPoint(x: w - xs.width, y: bottom))
        }
        scroll.frame = pixelRect(CGRect(x: 0, y: 0, width: w, height: max(bottom - 8, 0)))
        let viewportWidth = scroll.contentSize.width
        layoutDocument(width: viewportWidth)
        // Showing/hiding a legacy scrollbar can resize the viewport when the
        // document height changes. Resolve that one size transition immediately,
        // without polling, global preference changes, or an extra render loop.
        if scroll.contentSize.width != viewportWidth {
            layoutDocument(width: scroll.contentSize.width)
        }
    }

    private func layoutDocument(width: CGFloat) {
        let gap = Glass.gap, half = max((width - gap) / 2, 0)
        output.frame = pixelRect(CGRect(x: 0, y: 0, width: half, height: output.preferredHeight))
        input.frame = pixelRect(CGRect(x: width - half, y: 0, width: half, height: input.preferredHeight))
        var y = max(output.preferredHeight, input.preferredHeight) + gap
        system.frame = CGRect(x: 0, y: y, width: width, height: system.preferredHeight)
        y += system.preferredHeight
        if !routingNotice.isHidden {
            let h = routingNotice.height(forWidth: max(width - 8, 0))
            routingNotice.frame = CGRect(x: 4, y: y + 8, width: max(width - 8, 0), height: h)
            y += 8 + h
        }
        if !order.isEmpty {
            y += 9
            header.frame = CGRect(x: 4, y: y, width: header.naturalWidth, height: header.lineHeight)
            let rw = min(pixelCeil(routes.exactWidth), max(width - header.frame.maxX - 12, 0))
            routes.frame = CGRect(x: width - 4 - rw, y: y, width: rw, height: routes.lineHeight)
            y += header.lineHeight + 5
            let height = CGFloat(order.count) * ApplicationRowView.height
            applications.frame = CGRect(x: 0, y: y, width: width, height: height)
            for (index, id) in order.enumerated() {
                rows[id]?.frame = CGRect(x: 0, y: CGFloat(index) * ApplicationRowView.height, width: width, height: ApplicationRowView.height)
            }
            y += height
        }
        document.frame = CGRect(x: 0, y: 0, width: width, height: y)
    }
}

/// SwiftUI `Label(başlık, systemImage:)` varsayılan biçimi: simge + 8 pt + metin. Simge taban çizgisine hizalanır:
/// yerleşim kutusunun altı, metnin taban çizgisinin `alignmentRect.minY` kadar altındadır. AX'te tek statik metin;
/// çerçevesi simge mürekkebi ile metnin birleşimi (SwiftUI ile aynı).
@MainActor
final class IconLabelView: FlippedView {
    let icon: SymbolView
    let text: TextLabel
    let symbolName: String
    /// Simge pencerenin piksel ızgarasına oturur (kesirli konumdaki etikette SwiftUI gibi; varsayılan kapalı).
    var snapsIconToWindow = false { didSet { if snapsIconToWindow != oldValue { needsLayout = true } } }
    /// Simge ile metin arası (SwiftUI `Label` varsayılanı 8; ölçülmüş yerlerde farklı).
    var spacing: CGFloat = 8 { didSet { if spacing != oldValue { needsLayout = true } } }
    /// Metnin simgeye göre dikey ek kaydırması (yalnız ölçülmüş yerlerde; varsayılan 0).
    var textNudge: CGFloat = 0 { didSet { if textNudge != oldValue { needsLayout = true } } }

    init(_ title: String, symbol: String, font: NSFont = Fonts.caption, color: NSColor = Palette.primary) {
        symbolName = symbol
        icon = SymbolView(symbol, size: font.pointSize, color: color)
        text = TextLabel(title, font: font, color: color)
        super.init(frame: .zero)
        text.setAccessibilityElement(false)
        [icon, text].forEach(addSubview)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityValue(title)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// (simge üstü, metin üstü, yükseklik) — etiketin kendi koordinatlarında.
    private var vertical: (iconTop: CGFloat, textTop: CGFloat, height: CGFloat) {
        let ih = icon.layoutSize.height
        let iconTop = TextMetrics.baseline(for: text.font) + (icon.image?.alignmentRect.minY ?? 0) - ih
        let lh = text.lineHeight
        let top = min(0, iconTop), bottom = max(lh, iconTop + ih)
        return (iconTop - top, -top, bottom - top)
    }

    override var fittingSize: NSSize {
        NSSize(width: icon.layoutSize.width + spacing + pixelCeil(text.exactWidth), height: vertical.height)
    }

    override func layout() {
        super.layout()
        let v = vertical
        let iw = icon.layoutSize.width
        icon.frame = icon.drawingFrame(layoutOrigin: CGPoint(x: 0, y: v.iconTop))
        if snapsIconToWindow {
            icon.frame = backingAlignedRect(icon.frame, options: [.alignMinXNearest, .alignMinYNearest, .alignWidthNearest, .alignHeightNearest])
        }
        text.frame = CGRect(x: iw + spacing, y: v.textTop + textNudge, width: pixelCeil(text.exactWidth), height: text.lineHeight)
    }

    override func accessibilityFrame() -> NSRect {
        guard let window else { return super.accessibilityFrame() }
        let textRect = window.convertToScreen(text.convert(text.bounds, to: nil))
        guard let ink = icon.inkScreenFrame() else { return textRect }
        // SwiftUI: yatayda mürekkep + metin, dikeyde metin satırı.
        return NSRect(x: ink.minX, y: textRect.minY, width: textRect.maxX - ink.minX, height: textRect.height)
    }
}

/// Aygıt karosu. Seviyesi olanlarda (çıkış, mikrofon) başlık + aygıt menüsü ve altında dolgun kaydırıcı; sistem seslerinde
/// tek satır: simge, başlık, aygıt menüsü.
@MainActor
private final class DeviceControlView: GlassTile {
    private let label: TextLabel
    private let badge: SymbolBadge?
    private let picker = MenuField(frame: .zero, pullsDown: false)
    private let slider: LevelSlider?
    private let mixer: AudioMixerController
    private let input: Bool
    private let selector: AudioObjectPropertySelector
    private var deviceSignature: [AudioObjectID] = []

    init(title: String, symbol: String, mixer: AudioMixerController, selector: AudioObjectPropertySelector, input: Bool, hasLevel: Bool) {
        self.mixer = mixer
        self.input = input
        self.selector = selector
        label = TextLabel(title, font: NSFont.systemFont(ofSize: 12, weight: .semibold))
        badge = hasLevel ? nil : SymbolBadge(symbol, size: 10, radius: 6, fill: NSColor(srgbRed: 0.78, green: 0.16, blue: 0.13, alpha: 1))
        slider = hasLevel ? LevelSlider(symbol: symbol) : nil
        super.init()
        slider?.setAccessibilityLabel(title + " seviyesi")
        picker.controlSize = .small
        picker.font = Fonts.caption2
        picker.setAccessibilityLabel(title)
        picker.target = self
        picker.action = #selector(pick(_:))
        slider?.target = self
        slider?.action = #selector(level(_:))
        ([badge, label, picker, slider] as [NSView?]).compactMap { $0 }.forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    var preferredHeight: CGFloat { slider == nil ? 32 : 64 }

    func update(id: AudioObjectID, level: Float?) {
        let devices = mixer.devices.filter { input ? $0.input : $0.output }
        let signature = devices.map(\.id)
        if signature != deviceSignature || picker.itemArray.map(\.title) != devices.map(\.name) {
            deviceSignature = signature
            picker.removeAllItems()
            for device in devices {
                picker.addItem(withTitle: device.name)
                picker.lastItem?.tag = Int(device.id)
            }
            needsLayout = true
        }
        if picker.selectedTag() != Int(id) { picker.selectItem(withTag: Int(id)); needsLayout = true }
        picker.toolTip = picker.titleOfSelectedItem
        if let slider, let level, !isTracking { slider.doubleValue = Double(level) }
    }

    private var isTracking = false

    @objc private func pick(_ sender: NSPopUpButton) {
        needsLayout = true
        mixer.selectDevice(AudioObjectID(sender.selectedTag()), selector: selector)
    }

    @objc private func level(_ sender: LevelSlider) {
        let type = NSApp.currentEvent?.type
        isTracking = type != .leftMouseUp && (type == .leftMouseDown || type == .leftMouseDragged)
        mixer.setDeviceLevel(Float(sender.doubleValue), input: input)
    }

    override func layout() {
        super.layout()
        let side: CGFloat = slider == nil ? 7 : 10, w = bounds.width
        let row = slider == nil ? CGRect(x: 0, y: 0, width: w, height: bounds.height) : CGRect(x: 0, y: 7, width: w, height: 18)
        var x = side
        if let badge {
            badge.frame = CGRect(x: x, y: (row.height - 20) / 2, width: 20, height: 20)
            x += 20 + 8
        }
        label.frame = CGRect(x: x, y: row.midY - label.lineHeight / 2, width: min(label.naturalWidth, max(w - x - side, 0)), height: label.lineHeight)
        let pw = max(min(picker.preferredWidth, w - 11 - label.frame.maxX - 6), 0)
        picker.setAlignmentFrame(pixelRect(CGRect(x: w - 11 - pw, y: row.midY - MenuField.height / 2, width: pw, height: MenuField.height)))
        slider?.setAlignmentFrame(CGRect(x: 8, y: bounds.height - 8 - 28, width: max(w - 16, 0), height: 28))
    }
}

/// Uygulama satırı: simge; ad + çıkış menüsü; başında sessiz düğmesi olan dolgun kaydırıcı; sağda "…" menüsü. Ses oturumu
/// olmayan uygulamada menünün yerinde durumu yazar.
@MainActor
private final class ApplicationRowView: FlippedView {
    static let height: CGFloat = 52
    private var app: MixerApplication
    private let mixer: AudioMixerController
    private let icon = FramedImageView()
    private let name: TextLabel
    private let route = MenuField(frame: .zero, pullsDown: false)
    private let moreCircle = RoundedView(radius: 11, fill: Glass.button)
    private let more = FramedPopUpButton(frame: .zero, pullsDown: true)
    private let slider = LevelSlider()
    private let mute = PlainButton()
    private let muteIcon = SymbolView("speaker.wave.2.fill", size: 9, weight: .semibold, color: Glass.ink)
    private let noAudio = TextLabel("Şu an ses çalmıyor", font: Fonts.caption2, color: Palette.secondary)
    private let separator = SeparatorView()
    var showsSeparator = false { didSet { separator.isHidden = !showsSeparator } }
    private var routeSignature: [String] = []
    private var isTracking = false

    init(app: MixerApplication, mixer: AudioMixerController) {
        self.app = app
        self.mixer = mixer
        name = TextLabel(app.name, font: Fonts.bodyEmphasized)
        super.init(frame: .zero)
        // SwiftUI `Image(nsImage:)`: AX'te etiketsiz görsel.
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.setAccessibilityElement(true)
        icon.setAccessibilityRole(.image)
        icon.setAccessibilityLabel("")
        separator.isHidden = true
        route.controlSize = .small
        route.font = Fonts.caption2
        route.target = self
        route.action = #selector(routeChanged(_:))
        more.isBordered = false
        (more.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        more.contentTintColor = Palette.primary
        moreCircle.isCapsule = true
        moreCircle.stroke = (Palette.rim, 0.5)
        let menu = NSMenu()
        let head = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        head.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 11, weight: .bold))
        menu.addItem(head)
        menu.addItem(StatusMenuItem(title: "Varsayılan sesi geri yükle", keyEquivalent: "") { [weak self, mixer] in
            guard let self else { return }
            mixer.restoreApplication(self.app.id)
        })
        more.menu = menu
        let moreLabel = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil)?.accessibilityDescription ?? ""
        more.setAccessibilityLabel(moreLabel.capitalized(with: Locale(identifier: "tr_TR")))
        slider.target = self
        slider.action = #selector(volumeChanged(_:))
        mute.addSubview(muteIcon)
        mute.action = { [weak self] in
            guard let self else { return }
            let volume = self.mixer.volumes[self.app.id] ?? 1
            self.mixer.setApplicationVolume(volume == 0 ? 1 : 0, pid: self.app.id)
        }
        [separator, icon, name, route, noAudio, moreCircle, more, slider, mute].forEach(addSubview)
        update(app)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    func update(_ app: MixerApplication) {
        self.app = app
        let direct = DirectApplicationVolume.kind(for: app.bundleID)
        let audio = direct != nil || (mixer.canRouteAudio && !app.processes.isEmpty)
        icon.image = app.icon ?? NSImage(systemSymbolName: "app", accessibilityDescription: nil)
        icon.alphaValue = audio ? 1 : 0.45
        name.set(app.name)
        name.textColor = audio ? Palette.primary : Palette.secondary
        let devices = mixer.alternateOutputs
        let signature = [""] + devices.map(\.uid)
        if signature != routeSignature {
            routeSignature = signature
            route.removeAllItems()
            route.addItem(withTitle: "Varsayılan çıkış"); route.lastItem?.representedObject = ""
            for device in devices { route.addItem(withTitle: device.name); route.lastItem?.representedObject = device.uid }
        }
        let current = mixer.routes[app.id] ?? ""
        if let index = route.itemArray.firstIndex(where: { ($0.representedObject as? String) == current }), route.indexOfSelectedItem != index {
            route.selectItem(at: index)
        }
        route.isEnabled = mixer.canRouteAudio && audio
        route.isHidden = !route.isEnabled
        let routeHelp = direct != nil ? "Farklı çıkış aygıtı macOS Sistem Sesi Kaydı izni gerektirir" : "Uygulama ses çıkışı; sistem sesi erişimi gerektirir"
        route.toolTip = routeHelp
        route.setAccessibilityHelp(routeHelp)
        route.setAccessibilityLabel("\(app.name) ses çıkışı")
        more.toolTip = "\(app.name) ses seçenekleri"
        more.setAccessibilityHelp(more.toolTip)
        let volume = mixer.volumes[app.id] ?? 1
        if !isTracking { slider.doubleValue = Double(volume) }
        slider.isEnabled = audio
        slider.setAccessibilityLabel(app.name + " ses seviyesi")
        let sliderHelp = direct?.isBrowser == true ? "Açık sekmedeki video ve müzik oynatıcıları" :
            direct != nil ? "Uygulamanın kendi ses seviyesi" : "Uygulamanın tüm sesi; sistem sesi erişimi gerektirir"
        slider.toolTip = sliderHelp
        slider.setAccessibilityHelp(sliderHelp)
        muteIcon.set(volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill", animated: false)
        mute.isEnabled = audio
        mute.toolTip = volume == 0 ? "Sesi aç" : "Sesi kapat"
        mute.setAccessibilityLabel(app.name + (volume == 0 ? " sesini aç" : " sesini kapat"))
        mute.setAccessibilityEnabled(audio)
        noAudio.isHidden = audio
        needsLayout = true
    }

    @objc private func routeChanged(_ sender: NSPopUpButton) {
        needsLayout = true
        mixer.setApplicationOutput(sender.selectedItem?.representedObject as? String ?? "", pid: app.id)
    }

    @objc private func volumeChanged(_ sender: LevelSlider) {
        let type = NSApp.currentEvent?.type
        isTracking = type != .leftMouseUp && (type == .leftMouseDown || type == .leftMouseDragged)
        mixer.setApplicationVolume(Float(sender.doubleValue), pid: app.id)
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        icon.frame = CGRect(x: 9, y: (h - 30) / 2, width: 30, height: 30)
        moreCircle.frame = CGRect(x: w - 10 - 22, y: (h - 22) / 2, width: 22, height: 22)
        more.frame = moreCircle.frame
        let x: CGFloat = 9 + 30 + 9, right = moreCircle.frame.minX - 9
        separator.frame = CGRect(x: x, y: 0, width: max(w - x, 0), height: 0.5)
        let line = CGRect(x: x, y: 6, width: max(right - x, 0), height: 18)
        let status = noAudio.isHidden ? (route.isHidden ? 0 : route.preferredWidth) : noAudio.naturalWidth
        let sw = min(status, line.width * 0.6)
        route.setAlignmentFrame(pixelRect(CGRect(x: right - 2 - sw, y: line.minY, width: sw, height: line.height)))
        noAudio.frame = CGRect(x: right - 2 - sw, y: line.midY - noAudio.lineHeight / 2, width: sw, height: noAudio.lineHeight)
        name.frame = CGRect(x: x + 1, y: line.midY - name.lineHeight / 2, width: max(min(name.naturalWidth, right - sw - 10 - x), 0), height: name.lineHeight)
        slider.setAlignmentFrame(CGRect(x: x, y: line.maxY + 1, width: line.width, height: 20))
        mute.frame = CGRect(x: x, y: line.maxY + 1, width: 22, height: 20)
        muteIcon.frame = muteIcon.drawingFrame(centeredIn: CGRect(x: 1, y: 0, width: 20, height: 20))
    }
}

/// AX çerçevesi görünüm çerçevesi olan görsel (NSImageView 1 pt kenar ekler; SwiftUI `Image` eklemez).
final class FramedImageView: NSImageView {
    override func accessibilityFrame() -> NSRect {
        guard let window else { return super.accessibilityFrame() }
        return window.convertToScreen(convert(bounds, to: nil))
    }
}
