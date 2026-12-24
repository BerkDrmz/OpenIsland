import AppKit
import IslandCore

/// Açık adanın başlık satırı: çentiğin solunda açık sekmenin adı, sağında iğne. Gövde genişliği sekmeyle değişince ikisi de
/// kenarlarla aynı yayla kayar (katman kayması; kare başına görünüm işi yok).
@MainActor
final class HeaderView: FlippedView {
    private let model: IslandViewModel
    private let title = TextLabel("", font: NSFont.systemFont(ofSize: 13, weight: .semibold))
    private let titleHost = FlippedView()
    private let pinHost = FlippedView()
    private let pin: IconButtonView
    private var targetWidth: CGFloat = 0
    /// Görünen gövde genişliği: ad sol kenara, iğne sağ kenara bağlıdır.
    private lazy var bodyWidth = LayerSpring(0) { [weak self] width in
        guard let self, let left = self.titleHost.layer, let right = self.pinHost.layer else { return [] }
        let dx = (width - self.targetWidth) / 2
        return [(left, "sublayerTransform.translation.x", -dx), (right, "sublayerTransform.translation.x", dx)]
    }

    init(model: IslandViewModel) {
        self.model = model
        pin = IconButtonView(symbol: model.isPinned ? "pin.fill" : "pin",
                             label: model.isPinned ? "Sabitlemeyi kaldır" : "Adayı açık tut", size: 9.5) { [weak model] in
            model?.send(.togglePin)
        }
        super.init(frame: .zero)
        pin.inHeader = true
        wantsLayer = true
        title.setAccessibilityRole(NSAccessibility.Role(rawValue: "AXHeading"))
        for (host, view) in [(titleHost, title), (pinHost, pin)] as [(FlippedView, NSView)] {
            host.wantsLayer = true
            host.addSubview(view)
            addSubview(host)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    func refresh() {
        if let tab = model.presentation.expandedTab { title.set(tab.title) }
        pin.setSymbol(model.isPinned ? "pin.fill" : "pin", label: model.isPinned ? "Sabitlemeyi kaldır" : "Adayı açık tut")
    }

    func layoutRow(bodyWidth width: CGFloat, side: CGFloat, spec: SpringSpec?) {
        targetWidth = width
        let metrics = model.metrics
        let left = (bounds.width - width) / 2 + side, right = (bounds.width + width) / 2 - side
        let gap = metrics.style == .notch ? metrics.notchSize.width : Spacing.m
        let wing = max((width - gap) / 2 - side - Spacing.xs, 0)
        let h = title.lineHeight
        titleHost.frame = pixelRect(CGRect(x: left, y: (bounds.height - h) / 2, width: wing, height: h))
        title.frame = titleHost.bounds
        // Tıklama alanı simgeden geniş: 28 pt.
        let d = IconButtonView.diameter(for: 9.5)
        pinHost.frame = pixelRect(CGRect(x: right - d, y: (bounds.height - d) / 2, width: d, height: d))
        pin.setLayoutFrame(CGRect(x: 0, y: 0, width: d, height: d))
        if bodyWidth.target != width || spec == nil { bodyWidth.animate(to: width, spec: spec) }
    }
}

/// Sekme düğmesi: yaklaşık 37 × 28 pt, 13 pt sembol. Seçili beyaz; değil: üçüncül ton (tek katmanlı sembollerde
/// katman opaklığı, alt yolları üst üste binen Pano/Mikser'de renk alfası — TabIconTintCheck ile aynı karar).
final class TabButtonView: FlippedView {
    let tab: ExpandedTab
    private let icon: SymbolView
    private let action: () -> Void
    private(set) var isSelected = false
    /// Seçim değişimi SwiftUI'deki işlemle aynı: yerleşim değiştiyse `IslandMotion.resize` yayı, değişmediyse anında.
    func setSelected(_ selected: Bool, spec: SpringSpec?) {
        guard selected != isSelected else { return }
        isSelected = selected
        setAccessibilitySelected(selected)
        updateTint(spec: spec)
    }

    func retargetMotion(spec: SpringSpec) {
        if usesLayerOpacity {
            if opacity.isActive { updateTint(spec: spec) }
        } else if colorAmount.isActive {
            colorAmount.animate(to: isSelected ? 1 : 0, spec: spec)
            colorDriver.start()
        }
    }
    /// Seçililik miktarı (0…1). Tek katmanlı sembollerde katman opaklığı (render sunucusunda); Pano/Mikser'de renk alfası
    /// alt yollara ayrı uygulandığı için kare sürücüsüyle renk karışımı (SwiftUI renk animasyonu ile birebir).
    private lazy var opacity = LayerSpring(0) { [weak self] s in
        guard let self, let layer = self.icon.layer else { return [] }
        return [(layer, "opacity", Float(self.unselectedAlpha + (1 - self.unselectedAlpha) * s))]
    }
    private var colorAmount = Spring(0)
    private lazy var colorDriver = FrameDriver(view: self) { [weak self] dt in
        guard let self else { return false }
        self.colorAmount.step(dt)
        self.applyColor()
        return self.colorAmount.isActive
    }
    private var unselectedAlpha: CGFloat { Palette.increasedContrast ? 0.7 : 0.48 }
    /// Kapsülün yüksekliği; altındaki pay yalnız tıklama alanıdır (gövdenin alt kenarına kadar).
    var contentHeight: CGFloat = IslandLayoutEngine.TabStrip.buttonHeight { didSet { if contentHeight != oldValue { needsLayout = true } } }
    private var contentRect: CGRect { CGRect(x: 0, y: 0, width: bounds.width, height: min(contentHeight, bounds.height)) }

    init(tab: ExpandedTab, action: @escaping () -> Void) {
        self.tab = tab
        self.action = action
        icon = SymbolView(tab.stripSymbolName, size: 13, weight: .medium)
        super.init(frame: .zero)
        wantsLayer = true
        icon.wantsLayer = true
        addSubview(icon)
        toolTip = tab.title
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(tab.title)
        setAccessibilityHelp(tab.title)
        updateTint(spec: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    private var usesLayerOpacity: Bool { tab != .mixer && tab != .clipboard }

    private func updateTint(spec: SpringSpec?) {
        let target: Double = isSelected ? 1 : 0
        if usesLayerOpacity {
            icon.contentTintColor = Palette.primary
            opacity.animate(to: CGFloat(target), spec: spec)
        } else if let spec, window != nil {
            colorAmount.animate(to: target, spec: spec)
            colorDriver.start()
        } else {
            colorAmount.set(target)
            applyColor()
        }
    }

    private func applyColor() {
        let a = unselectedAlpha + (1 - unselectedAlpha) * CGFloat(colorAmount.value)
        icon.contentTintColor = NSColor(white: 1, alpha: a)
    }

    override func layout() { super.layout(); layoutIcon() }

    private func layoutIcon() {
        let frame = icon.drawingFrame(centeredIn: contentRect)
        if icon.frame != frame { icon.frame = frame }
    }

    private lazy var press = PressBounce(self)
    override func mouseDown(with event: NSEvent) { press.set(true) }
    override func mouseUp(with event: NSEvent) {
        press.set(false)
        if bounds.contains(convert(event.locationInWindow, from: nil)) { action() }
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// `NSButton` ve SwiftUI düğmesi gibi: klavye odağı yalnız "Klavyeyle gezinme" açıkken ve fareyle tıklamada değil.
    /// Aksi hâlde tıklanan sekme odağı alıp mavi bir odak halkası çiziyordu; hızlı geçişte halkalar yanıp sönüyordu.
    override var acceptsFirstResponder: Bool { acceptsKeyboardFocus }
    override var canBecomeKeyView: Bool { super.canBecomeKeyView && NSApp.isFullKeyboardAccessEnabled }
    override func accessibilityPerformPress() -> Bool { action(); return true }
    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == " " { action() } else { super.keyDown(with: event) }
    }
    override func drawFocusRingMask() {
        let r = IslandLayoutEngine.TabStrip.cornerRadius
        NSBezierPath(roundedRect: contentRect, xRadius: r, yRadius: r).fill()
    }
    override var focusRingMaskBounds: NSRect { contentRect }
}

/// Ada içindeki yuvarlak ikon düğmesi (SwiftUI `IslandIconButton`): hover'da dolgu ve 1,06 ölçek.
final class IconButtonView: FlippedView, TransientStateResettable {
    func resetTransientState() {
        guard isHovering else { return }
        isHovering = false
        updateHover(animated: false)
    }

    static func diameter(for size: CGFloat) -> CGFloat { size * 2.1 }

    private let circle = RoundedView(radius: 0, fill: .clear)
    private let icon: SymbolView
    private let action: () -> Void
    private let isProminent: Bool
    private var hoverArea: NSTrackingArea?
    private var isHovering = false { didSet { if isHovering != oldValue { updateHover(animated: true) } } }
    var labelOffset: CGFloat = 0 { didSet { if labelOffset != oldValue { applyLabelOffset() } } }
    /// Başlık satırındaki düğme (iğne): sembolün yarım piksel yuvarlaması başlık kuralıyla.
    var inHeader = false
    /// Hover miktarı (0…1): dolgu ve 1,06 ölçek aynı `IslandMotion.control` yayıyla, düğme merkezi çevresinde
    /// (SwiftUI `.background(Circle).scaleEffect`).
    private lazy var hover = LayerSpring(0) { [weak self] h in
        guard let self, let layer = self.layer, let circleLayer = self.circle.layer else { return [] }
        let scale = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 1 : 1 + 0.06 * h
        let center = CGPoint(x: self.bounds.midX + self.labelOffset, y: self.bounds.midY)
        var color = CGColor.clear
        self.effectiveAppearance.performAsCurrentDrawingAppearance {
            color = LayerSpring.mix(self.isProminent ? Palette.fill : Palette.clearWhite, Palette.fillHover, h)
        }
        return [(layer, "transform", LayerSpring.scale(scale, about: center, in: layer)),
                (circleLayer, "backgroundColor", color)]
    }

    init(symbol: String, label: String, size: CGFloat, isProminent: Bool = false, action: @escaping () -> Void) {
        self.action = action
        self.isProminent = isProminent
        icon = SymbolView(symbol, size: size, weight: .semibold,
                          color: isProminent ? Palette.primary : Palette.primary.withAlphaComponent(0.85))
        super.init(frame: .zero)
        wantsLayer = true
        circle.wantsLayer = true
        addSubview(circle)
        addSubview(icon)
        setSymbol(symbol, label: label)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        updateHover(animated: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    func setSymbol(_ symbol: String, label: String) {
        icon.set(symbol)
        toolTip = label
        setAccessibilityLabel(label)
        setAccessibilityHelp(label)
    }

    private func updateHover(animated: Bool) {
        // Model değeri (görünüm değişiminde `updateLayer` bunu yeniden yazar); görünen geçiş katman yayında.
        circle.fill = isHovering ? Palette.fillHover : (isProminent ? Palette.fill : .clear)
        hover.animate(to: isHovering ? 1 : 0, spec: animated ? AppMotion.control : nil)
    }

    override func layout() { super.layout(); layoutContent() }

    /// SwiftUI yerleşim çerçevesi: görünüm piksele oturur, AX ham (kesirli) çerçeveyi bildirir (SwiftUI ile aynı).
    private var layoutRect: CGRect?
    func setLayoutFrame(_ rect: CGRect) {
        layoutRect = rect
        frame = pixelRect(rect)
    }

    override func accessibilityFrame() -> NSRect {
        guard let layoutRect, let superview, let window else { return super.accessibilityFrame() }
        return window.convertToScreen(superview.convert(layoutRect, to: nil))
    }

    private func layoutContent() {
        if circle.frame != bounds { circle.frame = bounds }
        circle.layer?.cornerRadius = bounds.width / 2
        let frame = icon.drawingFrame(centeredIn: bounds, halfPixelUp: inHeader)
        if icon.frame != frame { icon.frame = frame }
        applyLabelOffset()
    }

    /// Görünen kayma daireye ve simgeye birlikte katman dönüşümüyle uygulanır; alt görünüm çerçeveleri yerinde kalır
    /// (kayma animasyonunda kare başına çerçeve değişimi izleme alanlarını kirletiyor, sembolü yeniden çizdiriyordu).
    private func applyLabelOffset() {
        // Simge piksel adımlarıyla kayar (bkz. `SymbolView.setVisualOffset`); piksel arası kaydırma titreme gibi görünür.
        let scale = window?.backingScaleFactor ?? 2
        let dx = (labelOffset * scale).rounded() / scale
        let transform = dx == 0 ? CATransform3DIdentity : CATransform3DMakeTranslation(dx, 0, 0)
        if let layer, !CATransform3DEqualToTransform(layer.sublayerTransform, transform) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.sublayerTransform = transform
            CATransaction.commit()
        }
        if hover.target != 0 { hover.animate(to: hover.target, spec: nil) } // ölçek merkezi yeni sınırlara/kaymaya göre
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { action() }
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { acceptsKeyboardFocus }
    override var canBecomeKeyView: Bool { super.canBecomeKeyView && NSApp.isFullKeyboardAccessEnabled }
    override func accessibilityPerformPress() -> Bool { action(); return true }
    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == " " { action() } else { super.keyDown(with: event) }
    }
}

/// HUD seviyesi ve olay bildirimleri genişletilmiş adada alt kenarda kısa bir kapsül olarak görünür.
final class BannerHostView: FlippedView {
    private let model: IslandViewModel
    private let capsule = RoundedView(radius: 13, fill: .black)
    private let icon = SymbolView("speaker.wave.2.fill", size: 11, weight: .semibold)
    private let bar = LevelBarView()
    private let text = TextLabel("", font: Fonts.caption)
    private var progress = Spring(0)
    private lazy var driver = FrameDriver(view: self) { [weak self] dt in
        guard let self else { return false }
        self.progress.step(dt)
        self.applyProgress()
        return self.progress.isActive
    }

    init(model: IslandViewModel) {
        self.model = model
        super.init(frame: .zero)
        capsule.stroke = (Palette.fillHover, 0.5)
        addSubview(capsule)
        [icon, bar, text].forEach(capsule.addSubview)
        capsule.wantsLayer = true
        capsule.isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func refresh() {
        let hud = model.hud
        let notice = model.notice.map(NoticePresentation.init)
        let visible = hud != nil || (notice?.showsInExpandedIsland ?? false)
        if let hud {
            icon.set(Self.bannerSymbol(hud))
            bar.isHidden = false
            text.isHidden = true
            bar.setLevel(hud.level, animated: true)
            capsule.setAccessibilityLabel("Seviye")
            capsule.setAccessibilityValue("%\(Int((hud.level * 100).rounded()))")
        } else if let notice, notice.showsInExpandedIsland {
            icon.set(notice.bannerSymbol)
            bar.isHidden = true
            text.isHidden = false
            text.set(notice.bannerText)
            capsule.setAccessibilityLabel(notice.bannerText)
        }
        let target: Double = visible ? 1 : 0
        if progress.target != target {
            progress.animate(to: target, spec: AppMotion.hud)
            driver.start()
        }
        needsLayout = true
    }

    private static func bannerSymbol(_ hud: HUDPayload) -> String {
        switch hud.kind {
        case .volume(let muted): muted ? "speaker.slash.fill" : "speaker.wave.2.fill"
        case .brightness: "sun.max.fill"
        case .keyboardBacklight: "light.max"
        }
    }

    override func layout() {
        super.layout()
        let s = icon.layoutSize
        let contentWidth = s.width + Spacing.s + (bar.isHidden ? text.naturalWidth : 120)
        let w = contentWidth + 2 * Spacing.m
        let h: CGFloat = max(s.height, 14) + 12
        capsule.frame = CGRect(x: (bounds.width - w) / 2, y: bounds.height - h, width: w, height: h)
        capsule.layer?.cornerRadius = h / 2
        icon.frame = icon.drawingFrame(layoutOrigin: CGPoint(x: capsule.frame.minX + Spacing.m, y: capsule.frame.minY + (h - s.height) / 2))
            .offsetBy(dx: -capsule.frame.minX, dy: -capsule.frame.minY)
        let x = Spacing.m + s.width + Spacing.s
        bar.frame = CGRect(x: x, y: (h - 4) / 2, width: 120, height: 4)
        let th = ceil(text.intrinsicContentSize.height)
        text.frame = CGRect(x: x, y: (h - th) / 2, width: text.naturalWidth, height: th)
        applyProgress()
    }

    private func applyProgress() {
        let p = max(0, min(1, progress.value))
        capsule.isHidden = p <= 0.001
        capsule.layer?.opacity = Float(p)
        capsule.layer?.setAffineTransform(CGAffineTransform(translationX: 0, y: CGFloat(1 - p) * 4))
    }
}

extension ExpandedTab {
    /// `ExpandedTab.symbol` (UI/ExpandedIslandView.swift) ile aynı.
    var symbolName: String { symbol }

    /// Alt şeritte çizgisel simgeler: seçili olan renkle ve kapsülle ayrılır.
    var stripSymbolName: String {
        switch self {
        case .media: "music.note"
        case .nook: "square.grid.2x2"
        case .shelf: "tray"
        case .clipboard: "list.clipboard"
        case .mixer: "slider.horizontal.3"
        case .focus: "timer"
        case .notes: "note.text"
        case .mirror: "person.crop.circle"
        case .system: "cpu"
        }
    }
}
