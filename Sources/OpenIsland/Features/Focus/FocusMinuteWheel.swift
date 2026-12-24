import AppKit
import IslandCore
import QuartzCore

/// Dakika çarkı (iPhone Saat uygulamasındaki zamanlayıcı seçicisi gibi). Trackpad'le kaydırılır (ataletle döner, en
/// yakın dakikaya oturur), fare tekerleğiyle tek tek, sürükleyerek ya da üst/alt satıra tıklayarak seçilir.
///
/// Çizim yalnız katman özellikleridir: 8 metin katmanı yeniden kullanılır (her dakika hep aynı katmanda: `değer % 8`),
/// kaydırmada yalnız konum, ölçek ve opaklık değişir. Kullanıcı çarkı çevirmiyorken hiçbir iş yapılmaz.
@MainActor
final class FocusMinuteWheel: NSView {
    /// Çark bir dakikaya oturduğunda (kaydırma, sürükleme, tıklama ya da yardımcı teknoloji).
    var onCommit: (Int) -> Void = { _ in }
    /// Kaydırırken her dakika geçişinde (dokunsal tık için).
    var onTick: () -> Void = {}

    private(set) var value: Int
    private var position: CGFloat
    private let range: ClosedRange<Int>
    private let rowHeight: CGFloat
    private static let slotCount = 8
    private var slots: [CATextLayer] = []
    private var slotValues: [Int?]
    private let highlight = CALayer()
    private let content = CALayer()
    private let fade = CAGradientLayer()
    private var lastTickValue: Int
    private var drag: (startY: CGFloat, startPosition: CGFloat, moved: Bool)?

    /// `showsHighlight`: seçili satırın kapsülü (halkanın içindeki çarkta halka zaten seçimi çevreler).
    init(value: Int, range: ClosedRange<Int>, rowHeight: CGFloat, showsHighlight: Bool = true) {
        self.range = range
        self.rowHeight = rowHeight
        self.value = min(max(value, range.lowerBound), range.upperBound)
        position = CGFloat(self.value)
        lastTickValue = self.value
        slotValues = Array(repeating: nil, count: Self.slotCount)
        super.init(frame: .zero)
        // Katman barındıran görünüm; `isFlipped` olduğu için AppKit katman geometrisini de y-aşağı çevirir.
        layer = CALayer()
        wantsLayer = true
        layer?.masksToBounds = true
        highlight.backgroundColor = NSColor(white: 1, alpha: 0.11).cgColor
        highlight.cornerRadius = 8
        highlight.cornerCurve = .continuous
        if showsHighlight { layer?.addSublayer(highlight) }
        layer?.addSublayer(content)
        // Üst ve alt kenarda satırlar kesilmek yerine solar (sabit maske, kare başı iş yok).
        fade.colors = [NSColor.clear, .black, .black, .clear].map(\.cgColor)
        fade.locations = [0, 0.35, 0.65, 1]
        content.mask = fade
        let font = NSFont.monospacedDigitSystemFont(ofSize: 20, weight: .regular)
        for _ in 0..<Self.slotCount {
            let text = CATextLayer()
            text.font = font
            text.fontSize = font.pointSize
            text.alignmentMode = .center
            text.foregroundColor = NSColor.white.cgColor
            text.actions = ["contents": NSNull(), "string": NSNull()]
            content.addSublayer(text)
            slots.append(text)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.incrementor)
        setAccessibilityLabel("Odak süresi")
        updateAccessibilityValue()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    nonisolated override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Dışarıdan gelen değer (ör. ayar başka yerde değişti). Kullanıcı çarkı çevirirken yok sayılır.
    func set(value newValue: Int) {
        let clamped = min(max(newValue, range.lowerBound), range.upperBound)
        guard drag == nil, clamped != value || position != CGFloat(clamped) else { return }
        value = clamped
        position = CGFloat(clamped)
        lastTickValue = clamped
        render(animated: false)
        updateAccessibilityValue()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        content.frame = bounds
        fade.frame = content.bounds
        highlight.frame = CGRect(x: 0, y: (bounds.height - rowHeight - 4) / 2, width: bounds.width, height: rowHeight + 4)
        let scale = window?.backingScaleFactor ?? 2
        let height = ceil(TextMetricsLite.lineHeight(ofSize: 20))
        for slot in slots {
            slot.contentsScale = scale
            slot.bounds = CGRect(x: 0, y: 0, width: bounds.width, height: height)
        }
        CATransaction.commit()
        render(animated: false)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    // MARK: Çizim

    private func render(animated: Bool) {
        guard bounds.height > 0 else { return }
        let window = 3.5
        let low = Int((Double(position) - window).rounded(.up)), high = Int((Double(position) + window).rounded(.down))
        var assignments: [Int?] = Array(repeating: nil, count: Self.slotCount)
        let lo = max(low, range.lowerBound), hi = min(high, range.upperBound)
        if lo <= hi { for v in lo...hi { assignments[v % Self.slotCount] = v } }
        let midY = bounds.midY
        for (index, slot) in slots.enumerated() {
            guard let v = assignments[index] else {
                if slotValues[index] != nil {
                    CATransaction.begin(); CATransaction.setDisableActions(true)
                    slot.opacity = 0
                    CATransaction.commit()
                    slotValues[index] = nil
                }
                continue
            }
            let distance = CGFloat(v) - position
            // Büyük dakikalar altta (iPhone seçicisi gibi).
            let y = midY + distance * rowHeight
            let d = abs(distance)
            let opacity = Float(max(0, 1 - 0.34 * d))
            let scale = 1 - 0.1 * min(d, 3)
            // Katman başka bir dakikaya geçtiyse yeni yerine animasyonsuz konur (aşağıdan yukarı uçmasın).
            let reassigned = slotValues[index] != v
            CATransaction.begin()
            CATransaction.setDisableActions(!animated || reassigned)
            if animated && !reassigned {
                CATransaction.setAnimationDuration(0.2)
                CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
            }
            if reassigned {
                slot.string = String(v)
                slotValues[index] = v
            }
            slot.position = CGPoint(x: bounds.midX, y: y)
            slot.opacity = opacity
            slot.transform = CATransform3DMakeScale(scale, scale, 1)
            CATransaction.commit()
        }
    }

    // MARK: Girdi

    override func scrollWheel(with event: NSEvent) {
        guard !isHidden else { return super.scrollWheel(with: event) }
        if !event.hasPreciseScrollingDeltas {
            // Fare tekerleği: her tık bir dakika (içerik kaydırma yönü, kaydırma görünümleriyle aynı).
            guard event.scrollingDeltaY != 0 else { return }
            select(value + (event.scrollingDeltaY < 0 ? 1 : -1), tick: true)
            return
        }
        if event.phase == .mayBegin { return }
        move(to: position - event.scrollingDeltaY / rowHeight)
        let ended: NSEvent.Phase = [.ended, .cancelled]
        if !event.phase.isDisjoint(with: ended) || !event.momentumPhase.isDisjoint(with: ended) { settle() }
    }

    override func mouseDown(with event: NSEvent) {
        drag = (convert(event.locationInWindow, from: nil).y, position, false)
    }

    override func mouseDragged(with event: NSEvent) {
        guard var current = drag else { return }
        let y = convert(event.locationInWindow, from: nil).y
        if abs(y - current.startY) > 3 { current.moved = true }
        drag = current
        guard current.moved else { return }
        // Parmağı izler: aşağı sürüklemek içeriği aşağı taşır (küçük dakikalar ortaya gelir).
        move(to: current.startPosition - (y - current.startY) / rowHeight)
    }

    override func mouseUp(with event: NSEvent) {
        guard let current = drag else { return }
        drag = nil
        if current.moved { settle(); return }
        let y = convert(event.locationInWindow, from: nil).y
        let rows = Int(((y - bounds.midY) / rowHeight).rounded())
        if rows != 0 { select(value + rows, tick: false) }
    }

    private func move(to newPosition: CGFloat) {
        position = min(max(newPosition, CGFloat(range.lowerBound)), CGFloat(range.upperBound))
        let nearest = Int(position.rounded())
        if nearest != lastTickValue {
            lastTickValue = nearest
            onTick()
        }
        render(animated: false)
    }

    private func settle() {
        select(Int(position.rounded()), tick: false)
    }

    private func select(_ newValue: Int, tick: Bool) {
        let clamped = min(max(newValue, range.lowerBound), range.upperBound)
        let changed = clamped != value
        value = clamped
        position = CGFloat(clamped)
        if tick, clamped != lastTickValue { onTick() }
        lastTickValue = clamped
        render(animated: true)
        updateAccessibilityValue()
        if changed { onCommit(clamped) }
    }

    // MARK: Erişilebilirlik

    private func updateAccessibilityValue() { setAccessibilityValue("\(value) dakika") }
    override func accessibilityPerformIncrement() -> Bool { select(value + 1, tick: false); return true }
    override func accessibilityPerformDecrement() -> Bool { select(value - 1, tick: false); return true }
}

/// Çarkın satır yüksekliği için sistem yazı tipinin satır yüksekliği (paylaşılan kaynakta `TextMetrics` yok).
private enum TextMetricsLite {
    static func lineHeight(ofSize size: CGFloat) -> CGFloat {
        let font = NSFont.systemFont(ofSize: size)
        return font.ascender - font.descender + font.leading
    }
}
