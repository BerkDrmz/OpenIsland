import AppKit
import IslandCore

/// Sekmelerin iOS 27 görünümü: koyu cam karolar, dolgun kaydırıcılar ve halkalı göstergeler. Cam, arka planı örneklemez
/// (siyah adanın arkasında görünecek bir şey yoktur): karo iki düz geçiş katmanıdır, canlı bulanıklık ve maske yoktur.
@MainActor
enum Glass {
    static let radius: CGFloat = 16
    static let gap: CGFloat = 7
    static let orange = NSColor(srgbRed: 1, green: 0.624, blue: 0.039, alpha: 1)
    static let red = NSColor(srgbRed: 1, green: 0.271, blue: 0.227, alpha: 1)
    static let softRed = NSColor(srgbRed: 1, green: 0.5, blue: 0.46, alpha: 1)
    static let blue = NSColor(srgbRed: 0.29, green: 0.64, blue: 1, alpha: 1)
    static let actionBlue = NSColor(srgbRed: 0.04, green: 0.435, blue: 0.84, alpha: 1)
    static let green = NSColor(srgbRed: 0.3, green: 0.85, blue: 0.48, alpha: 1)
    static let yellow = NSColor(srgbRed: 1, green: 0.847, blue: 0.302, alpha: 1)
    /// Dolu yüzeyin (beyaz kaydırıcı, turuncu düğme) üstündeki yazı ve simge.
    static let ink = NSColor(srgbRed: 0.09, green: 0.09, blue: 0.1, alpha: 1)
    static let track = NSColor(srgbRed: 0.204, green: 0.204, blue: 0.22, alpha: 1)
    static let button = NSColor(srgbRed: 0.18, green: 0.18, blue: 0.193, alpha: 1)

    static func percent(_ value: Double) -> String { "%\(Int((value * 100).rounded()))" }
    /// Rengin koyu karo üstünde okunan açık tonu.
    static func readable(_ color: NSColor) -> NSColor { color.blended(withFraction: 0.35, of: .white) ?? color }
}

/// Cam karo: dıştaki geçiş ince kenar ışığıdır (üstte parlak), içteki geçiş yüzeydir. İkisi de saklama alanı olmayan düz
/// katmanlardır; yalnız boyut ya da durum değişince güncellenir.
@MainActor
class GlassTile: FlippedView {
    enum Surface { case neutral, note }
    private let face = CAGradientLayer()
    private let radius: CGFloat
    private let surface: Surface
    /// Seçili karonun çevresindeki renkli çizgi.
    var outline: NSColor? { didSet { if outline != oldValue { applyColors(); placeFace() } } }
    var isHighlighted = false { didSet { if isHighlighted != oldValue { applyColors() } } }

    init(radius: CGFloat = Glass.radius, surface: Surface = .neutral) {
        self.radius = radius
        self.surface = surface
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.cornerRadius = radius
        layer?.cornerCurve = .continuous
        face.cornerCurve = .continuous
        face.zPosition = -1
        face.actions = ["colors": NSNull(), "bounds": NSNull(), "position": NSNull(), "cornerRadius": NSNull()]
        layer?.addSublayer(face)
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    override func makeBackingLayer() -> CALayer { CAGradientLayer() }
    override func layout() { super.layout(); placeFace() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); applyColors() }

    private func placeFace() {
        let inset: CGFloat = outline == nil ? 0.5 : 1.5
        face.frame = bounds.insetBy(dx: inset, dy: inset)
        face.cornerRadius = max(radius - inset, 0)
    }

    private func applyColors() {
        guard let rim = layer as? CAGradientLayer else { return }
        func color(_ hex: UInt32) -> CGColor {
            CGColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        if let outline {
            rim.colors = [outline.cgColor, outline.cgColor]
        } else if Palette.increasedContrast {
            rim.colors = [color(0xA0A0A4), color(0x808084)]
        } else {
            rim.colors = surface == .note ? [color(0x6B6238), color(0x3A351F)] : [color(0x515155), color(0x2E2E31)]
        }
        switch surface {
        case .neutral: face.colors = isHighlighted ? [color(0x343438), color(0x28282B)] : [color(0x262629), color(0x19191B)]
        case .note: face.colors = [color(0x38321C), color(0x252114)]
        }
    }
}

/// Dolgun seviye kaydırıcısı (Denetim Merkezi gibi): dolu kısmın başında simge durur ve hep dolgunun üstünde kalır. Değer
/// değişince yalnız katman konumu güncellenir. Standart `NSSlider`, SDK 27 ile kurulurken kendi SwiftUI ve cam katmanını
/// oluşturduğu için kullanılmaz (bkz. `MenuField`). Simgeden ya da dolgunun kenarından tutunca pay korunur, başka yere
/// tıklayınca dolgu oraya gelir; klavyede ve VoiceOver'da adım %5'tir.
final class LevelSlider: NSControl, AlignedControl {
    enum Axis { case horizontal, vertical }
    let minValue = 0.0, maxValue = 1.0
    private let axis: Axis
    private let icon: SymbolView?
    private let valueText: TextLabel?
    private var value = 0.0
    private let track = CALayer(), fill = CALayer()
    var cornerRadius: CGFloat? { didSet { needsLayout = true } }

    init(axis: Axis = .horizontal, symbol: String? = nil, symbolSize: CGFloat = 12, showsValue: Bool = true) {
        self.axis = axis
        icon = symbol.map { SymbolView($0, size: symbolSize, weight: .semibold, color: Glass.ink) }
        valueText = showsValue ? TextLabel("%0", font: Fonts.rounded(10, .semibold), alignment: .right) : nil
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        for shape in [track, fill] { shape.actions = IslandCanvasView.noActions }
        track.masksToBounds = true
        track.zPosition = -1
        track.addSublayer(fill)
        layer?.addSublayer(track)
        valueText?.setAccessibilityElement(false)
        [icon, valueText].compactMap { $0 }.forEach(addSubview)
        updateColors()
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) }
    override var isEnabled: Bool { didSet { if isEnabled != oldValue { updateColors() } } }
    override var doubleValue: Double {
        get { value }
        set {
            let next = min(max(newValue, minValue), maxValue)
            guard next != value else { return }
            value = next
            valueText?.set(Glass.percent(value))
            placeFill()
        }
    }

    private var length: CGFloat { axis == .horizontal ? bounds.width : bounds.height }
    /// Simgenin durduğu baş kısım: değer sıfırken de dolu görünür.
    private var lead: CGFloat { min(axis == .horizontal ? bounds.height : 30, length) }
    private var travel: CGFloat { max(length - lead, 1) }
    private var edge: CGFloat { lead + travel * CGFloat(value) }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        track.frame = bounds
        track.cornerRadius = cornerRadius ?? min(bounds.width, bounds.height) / 2
        track.cornerCurve = axis == .horizontal ? .circular : .continuous
        if let icon {
            let box = axis == .horizontal ? CGRect(x: 1, y: 0, width: lead, height: bounds.height)
                                          : CGRect(x: 0, y: bounds.height - lead - 1, width: bounds.width, height: lead)
            icon.frame = icon.drawingFrame(centeredIn: box)
        }
        if let valueText {
            valueText.frame = CGRect(x: bounds.width - 10 - 36, y: (bounds.height - valueText.lineHeight) / 2, width: 36, height: valueText.lineHeight)
        }
        placeFill()
    }

    private func placeFill() {
        fill.frame = axis == .horizontal ? CGRect(x: 0, y: 0, width: edge, height: bounds.height)
                                         : CGRect(x: 0, y: bounds.height - edge, width: bounds.width, height: edge)
        // Yazı, altındaki yüzeye göre koyu ya da açık olur.
        valueText?.textColor = edge > bounds.width - 24 ? Glass.ink : Palette.primary.withAlphaComponent(isEnabled ? 1 : 0.6)
    }

    private func updateColors() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        track.backgroundColor = Glass.track.cgColor
        fill.backgroundColor = CGColor(gray: isEnabled ? 0.95 : 0.42, alpha: 1)
        placeFill()
    }

    // MARK: Fare

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func distance(_ event: NSEvent) -> CGFloat {
        let p = convert(event.locationInWindow, from: nil)
        return axis == .horizontal ? p.x : bounds.height - p.y
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, let window else { return }
        let start = distance(event)
        let grab = start <= lead || abs(start - edge) <= 9 ? start - edge : 0
        var event = event
        while true {
            doubleValue = Double((distance(event) - grab - lead) / travel)
            sendAction(action, to: target)
            guard event.type != .leftMouseUp, let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) else { break }
            event = next
        }
        NSAccessibility.post(element: self, notification: .valueChanged)
    }

    // MARK: Klavye ve erişilebilirlik

    private func step(_ delta: Double) -> Bool {
        guard isEnabled else { return false }
        doubleValue = value + delta
        sendAction(action, to: target)
        NSAccessibility.post(element: self, notification: .valueChanged)
        return true
    }

    override var acceptsFirstResponder: Bool { isEnabled && acceptsKeyboardFocus }
    override var canBecomeKeyView: Bool { super.canBecomeKeyView && NSApp.isFullKeyboardAccessEnabled }
    override func keyDown(with event: NSEvent) {
        switch event.specialKey {
        case .leftArrow, .downArrow: _ = step(-0.05)
        case .rightArrow, .upArrow: _ = step(0.05)
        default: super.keyDown(with: event)
        }
    }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        let r = track.cornerRadius
        NSBezierPath(roundedRect: bounds, xRadius: r, yRadius: r).fill()
    }

    override func accessibilityValue() -> Any? { NSNumber(value: value) }
    override func accessibilityValueDescription() -> String? { Glass.percent(value) }
    override func setAccessibilityValue(_ newValue: Any?) {
        if let number = newValue as? NSNumber { _ = step(number.doubleValue - value) }
    }
    override func accessibilityMinValue() -> Any? { NSNumber(value: minValue) }
    override func accessibilityMaxValue() -> Any? { NSNumber(value: maxValue) }
    override func isAccessibilityEnabled() -> Bool { isEnabled }
    override func accessibilityPerformIncrement() -> Bool { step(0.05) }
    override func accessibilityPerformDecrement() -> Bool { step(-0.05) }
    override func accessibilityFrame() -> NSRect { alignmentScreenFrame() ?? super.accessibilityFrame() }
}

/// SwiftUI'nin barındırdığı AppKit denetimi gibi: hizalama dikdörtgeniyle yerleşir, AX çerçevesi o dikdörtgendir.
@MainActor
protocol AlignedControl: NSView {}

extension AlignedControl {
    /// `rect`: üst görünümün (çevrik) koordinatlarında hizalama dikdörtgeni.
    func setAlignmentFrame(_ rect: CGRect) {
        let i = alignmentRectInsets
        frame = CGRect(x: rect.minX - i.left, y: rect.minY - i.top, width: rect.width + i.left + i.right, height: rect.height + i.top + i.bottom)
    }

    func alignmentScreenFrame() -> NSRect? {
        guard let window else { return nil }
        let i = alignmentRectInsets
        let r = CGRect(x: i.left, y: isFlipped ? i.top : i.bottom, width: bounds.width - i.left - i.right, height: bounds.height - i.top - i.bottom)
        return window.convertToScreen(convert(r, to: nil))
    }
}

/// Karo içindeki açılır menü: kutusuz, seçili ad ve çift ok. macOS 26'dan beri kenarlıklı menü ve standart kaydırıcı, daha
/// kurulurken kendi SwiftUI ve cam katmanını oluşturur (ölçüldü: ikisi birlikte adada boşta 8 MB); bu yüzden görünüm
/// burada çizilir. Menü, klavye ve erişilebilirlik AppKit'indir.
final class MenuField: NSPopUpButton, AlignedControl {
    static let height: CGFloat = 18
    override class var cellClass: AnyClass? { get { MenuFieldCell.self } set {} }
    var alignsTitleRight = true { didSet { needsDisplay = true } }
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }
    /// Seçili adın ve okların kapladığı genişlik.
    var preferredWidth: CGFloat {
        let font = font ?? Fonts.caption
        return pixelCeil((titleOfSelectedItem ?? "" as String).size(withAttributes: [.font: font]).width) + MenuFieldCell.arrowSpan
    }
    override var intrinsicContentSize: NSSize { NSSize(width: preferredWidth, height: Self.height) }
    override func accessibilityFrame() -> NSRect { alignmentScreenFrame() ?? super.accessibilityFrame() }
}

private final class MenuFieldCell: NSPopUpButtonCell {
    static let arrowSpan: CGFloat = 13
    override var isBordered: Bool { get { false } set {} }
    override var arrowPosition: NSPopUpButton.ArrowPosition { get { .noArrow } set {} }

    override func draw(withFrame frame: NSRect, in controlView: NSView) {
        let bounds = controlView.bounds, room = max(bounds.width - Self.arrowSpan, 0)
        // Uzun aygıt adı kesilmeden önce %85'e kadar küçülür.
        var font = font ?? Fonts.caption
        let natural = ((titleOfSelectedItem ?? "") as NSString).size(withAttributes: [.font: font]).width
        if natural > room, room > 0 { font = NSFont(descriptor: font.fontDescriptor, size: font.pointSize * max(room / natural - 0.005, 0.85)) ?? font }
        let color = NSColor(white: 1, alpha: isEnabled ? (isHighlighted ? 1 : 0.88) : 0.45)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.alignment = (controlView as? MenuField)?.alignsTitleRight == false ? .left : .right
        let height = TextMetrics.lineHeight(for: font)
        ((titleOfSelectedItem ?? "") as NSString).draw(
            with: CGRect(x: 0, y: (bounds.height - height) / 2, width: room, height: height),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph], context: nil)
        let w: CGFloat = 4.5, gap: CGFloat = 2.5, y = bounds.midY
        let textWidth = min((controlView as? MenuField)?.preferredWidth ?? bounds.width, bounds.width)
        let right = paragraph.alignment == .left ? textWidth : bounds.maxX
        let x = right - 1 - w / 2
        let arrows = NSBezierPath()
        for side: CGFloat in [-1, 1] {
            arrows.move(to: CGPoint(x: x - w / 2, y: y + side * gap / 2))
            arrows.line(to: CGPoint(x: x, y: y + side * (gap + w) / 2))
            arrows.line(to: CGPoint(x: x + w / 2, y: y + side * gap / 2))
        }
        arrows.lineWidth = 1.2
        arrows.lineCapStyle = .round
        arrows.lineJoinStyle = .round
        color.withAlphaComponent(color.alphaComponent * 0.7).setStroke()
        arrows.stroke()
    }
}

/// Renkli kare zemin üzerinde beyaz simge (pano türleri, sistem sesleri, disk).
@MainActor
final class SymbolBadge: RoundedView {
    let icon: SymbolView

    init(_ symbol: String, size: CGFloat, radius: CGFloat = 5, fill: NSColor) {
        icon = SymbolView(symbol, size: size, weight: .semibold, color: Palette.primary)
        super.init(radius: radius, fill: fill)
        addSubview(icon)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() { super.layout(); icon.frame = icon.drawingFrame(centeredIn: bounds) }
}
