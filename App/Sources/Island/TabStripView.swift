import AppKit
import IslandCore

/// Açık adanın alt kenarındaki sekme şeridi. Düğmeler her sekmede aynı yatay yerdedir (genişlik en dar gövdeden gelir),
/// her biri tek tıkla açılır. Gövde boyu sekmeyle değişince şerit, yüzeyin alt kenarıyla aynı yayla iner ve çıkar; yay
/// Core Animation'dadır, uygulama kare üretmez. İsabet alanı ve erişilebilirlik çerçevesi hedefe tek adımda geçer.
@MainActor
final class TabStripView: FlippedView {
    private let model: IslandViewModel
    private let environment: AppEnvironment
    private var buttons: [ExpandedTab: TabButtonView] = [:]
    private var visibleTabs: [ExpandedTab] = []
    private var selectedTab: ExpandedTab?
    private var lastMotionStyle: MotionStyle?
    /// Seçim kapsülü düğme katmanlarının altında düz bir katmandır; yayı Core Animation'da çalışır.
    private let capsule = CALayer()
    static let selectionLayerName = "selection"
    /// Düğmelerin ardındaki tek parça yuva (macOS 27 sekme denetimi gibi): seçili sekmeden bağımsız, durağan katman.
    private let track = CALayer()
    private lazy var capsuleMotion = NativeCapsuleMotion(layer: capsule)
    /// Görünen dikey konum: çerçeve hedefte, fark katman kaymasında.
    private lazy var top = LayerSpring(0) { [weak self] y in
        guard let self, let layer = self.layer else { return [] }
        return [(layer, "sublayerTransform.translation.y", y - self.targetTop)]
    }
    private var targetTop: CGFloat = 0

    init(model: IslandViewModel, environment: AppEnvironment) {
        self.model = model
        self.environment = environment
        super.init(frame: .zero)
        wantsLayer = true
        for shape in [track, capsule] {
            shape.cornerRadius = IslandLayoutEngine.TabStrip.cornerRadius
            shape.cornerCurve = .circular
        }
        capsule.borderWidth = 0.5
        capsule.name = Self.selectionLayerName
        ensureCapsuleLayer()
        rebuildButtons()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    /// Düğmelerin arası da şeridindir; yanlardaki boşluk değildir.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    private func rebuildButtons() {
        let visible = IslandLayoutEngine.TabStrip.order.filter(environment.preferences.visibleTabs.contains)
        guard visible != visibleTabs else { return }
        visibleTabs = visible
        buttons.values.forEach { $0.removeFromSuperview() }
        buttons.removeAll()
        for tab in visible {
            let button = TabButtonView(tab: tab) { [weak model, weak self] in
                guard let self, tab != self.selectedTab else { return }
                model?.send(.selectTab(tab))
            }
            button.setSelected(tab == selectedTab, spec: nil)
            buttons[tab] = button
            addSubview(button)
        }
        needsLayout = true
    }

    func refresh() {
        rebuildButtons()
        let style = AppMotion.effectiveStyle(model.motionStyle)
        if let lastMotionStyle, lastMotionStyle != style {
            for button in buttons.values { button.retargetMotion(spec: AppMotion.resize(style: style)) }
        }
        lastMotionStyle = style
        let tab = model.presentation.expandedTab
        guard tab != selectedTab else { return }
        let animates = selectedTab != nil && tab != nil && window != nil
        selectedTab = tab
        for (key, button) in buttons { button.setSelected(key == tab, spec: animates ? AppMotion.resize(style: style) : nil) }
    }

    /// `y`: şeridin gövde içindeki üst kenarı; `below`: şeridin altındaki pay (gövde kenarına kadar düğme sayılır).
    func layoutStrip(tab: ExpandedTab, y: CGFloat, width: CGFloat, below: CGFloat, spec: SpringSpec?) {
        let height = IslandLayoutEngine.TabStrip.buttonHeight
        let next = CGRect(x: 0, y: y, width: width, height: height + below)
        targetTop = y
        if frame != next { frame = next }
        if top.target != y || spec == nil { top.animate(to: y, spec: spec) }
        let frames = IslandLayoutEngine.tabStripFrames(for: visibleTabs, bodyWidth: width, metrics: model.metrics)
        if let first = frames.first, let last = frames.last {
            let slot = pixelRect(first.union(last))
            if track.frame != slot {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                track.frame = slot
                CATransaction.commit()
            }
        }
        for (key, rect) in zip(visibleTabs, frames) {
            guard let button = buttons[key] else { continue }
            button.contentHeight = height
            let frame = pixelRect(CGRect(x: rect.minX, y: 0, width: rect.width, height: height + below))
            if button.frame != frame { button.frame = frame }
            if key == tab {
                ensureCapsuleLayer()
                capsuleMotion.move(to: pixelRect(rect), spec: spec)
            }
        }
    }

    private func ensureCapsuleLayer() {
        // Düğmeler yeniden kurulduğunda da en altta kalsın.
        if layer?.sublayers?.first !== track || layer?.sublayers?.dropFirst().first !== capsule {
            layer?.insertSublayer(capsule, at: 0)
            layer?.insertSublayer(track, at: 0)
        }
        if let scale = window?.backingScaleFactor, capsule.contentsScale != scale { capsule.contentsScale = scale }
    }

    override func updateLayer() {
        // Dinamik renk (Kontrastı Artır) görünümün görünüşüyle çözülür; görünüş değişince AppKit yeniden çağırır.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            capsule.backgroundColor = Palette.fillHover.cgColor
            capsule.borderColor = Palette.rim.cgColor
            track.backgroundColor = Palette.fill.cgColor
        }
        CATransaction.commit()
    }
}
