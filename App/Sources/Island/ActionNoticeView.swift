import AppKit
import IslandCore

/// Kendi işini sunan bildirim: kanatlarda simge ve değer, altında olayın adı ve iki düğme. Gövdeye tıklamak ilgili sekmeyi açar.
@MainActor
final class ActionNoticeContentView: FlippedView, IslandContentView {
    private let notice: IslandNotice
    private let model: IslandViewModel
    private let environment: AppEnvironment
    private let icon: SymbolView
    private let value: TextLabel
    private let caption = TextLabel("", font: NSFont.systemFont(ofSize: 12, weight: .medium), alignment: .center, truncation: .byTruncatingMiddle)
    private let buttons: [NoticeButton]

    init(notice: IslandNotice, model: IslandViewModel, environment: AppEnvironment) {
        self.notice = notice
        self.model = model
        self.environment = environment
        let presentation = NoticePresentation(notice)
        if case let .symbol(name, color) = presentation.leading {
            icon = SymbolView(name, size: 14, weight: .semibold, color: NSColor(color))
        } else { icon = SymbolView("bell", size: 14, weight: .semibold) }
        if case let .value(text, color) = presentation.trailing {
            value = TextLabel(text, font: Fonts.numeric, color: NSColor(color), alignment: .right)
        } else { value = TextLabel("") }
        buttons = NoticeAction.actions(for: notice).enumerated().map { index, action in
            NoticeButton(action.title, isPrimary: index == 0, hint: action.hint) { [environment] in environment.perform(action) }
        }
        super.init(frame: .zero)
        caption.set(presentation.caption)
        [icon, value, caption].forEach(addSubview)
        buttons.forEach(addSubview)
        value.setAccessibilityElement(false)
        toolTip = presentation.caption
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    func fittingFrameSize(canvas: CGSize, metrics: NotchMetrics) -> CGSize {
        IslandLayoutEngine.layout(for: .notice(notice), metrics: metrics).size
    }

    func refresh() {}

    override func layout() {
        super.layout()
        let metrics = model.metrics
        let layout = IslandLayoutEngine.layout(for: .notice(notice), metrics: metrics)
        let top = metrics.notchSize.height
        let body = IslandLayoutEngine.bodyInset(for: layout, style: metrics.style)
        let side = body + (top - 18) / 2 + 2
        let s = icon.layoutSize
        icon.frame = icon.drawingFrame(layoutOrigin: CGPoint(x: side, y: (top - s.height) / 2))
        let gap = metrics.style == .notch ? metrics.notchSize.width : Spacing.s
        let wing = (bounds.width - gap) / 2 - side
        value.frame = CGRect(x: bounds.width - side - wing, y: (top - value.lineHeight) / 2, width: wing, height: value.lineHeight)
        caption.frame = pixelRect(CGRect(x: body + Spacing.m, y: top + 3, width: bounds.width - 2 * (body + Spacing.m), height: caption.lineHeight))
        let height = IslandLayoutEngine.noticeButtonHeight
        let widths = buttons.map(\.preferredWidth)
        var x = (bounds.width - widths.reduce(0, +) - 6 * CGFloat(max(buttons.count - 1, 0))) / 2
        let y = bounds.height - height - 9
        for (button, width) in zip(buttons, widths) {
            button.frame = pixelRect(CGRect(x: x, y: y, width: width, height: height))
            x += width + 6
        }
    }

    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        model.openRelated(to: notice, visibleTabs: environment.preferences.visibleTabs)
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

extension IslandViewModel {
    /// Bildirime dokunma: son açık sekme değil, olayla ilgili sekme açılır.
    func openRelated(to notice: IslandNotice, visibleTabs: [ExpandedTab]) {
        if let tab = notice.relatedTab, visibleTabs.contains(tab) { send(.selectTab(tab)) }
        send(.noticeHandled)
        send(.tapped)
    }
}

/// Kapsül düğme: asıl iş beyaz, sessiz seçenek koyu.
@MainActor
private final class NoticeButton: PlainButton {
    private let background: RoundedView
    private let label: TextLabel
    private let isPrimary: Bool
    private var hoverArea: NSTrackingArea?
    private var isHovering = false { didSet { if isHovering != oldValue { applyFill() } } }

    init(_ title: String, isPrimary: Bool, hint: String, action: @escaping () -> Void) {
        self.isPrimary = isPrimary
        background = RoundedView(radius: IslandLayoutEngine.noticeButtonHeight / 2, fill: .clear)
        label = TextLabel(title, font: NSFont.systemFont(ofSize: 11.5, weight: .semibold), color: isPrimary ? .black : Palette.primary,
                          alignment: .center)
        super.init(action: action)
        bounces = true
        background.isCapsule = true
        if !isPrimary { background.stroke = (Palette.rim, 0.5) }
        label.setAccessibilityElement(false)
        addSubview(background)
        addSubview(label)
        setAccessibilityLabel(title)
        setAccessibilityHelp(hint)
        applyFill()
    }

    var preferredWidth: CGFloat { pixelCeil(label.exactWidth) + 24 }

    private func applyFill() {
        background.fill = isPrimary ? NSColor(white: isHovering ? 0.88 : 1, alpha: 1) : NSColor(white: 1, alpha: isHovering ? 0.26 : 0.18)
    }

    override func layout() {
        super.layout()
        background.frame = bounds
        label.frame = CGRect(x: 0, y: (bounds.height - label.lineHeight) / 2, width: bounds.width, height: label.lineHeight)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }
    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }
}
