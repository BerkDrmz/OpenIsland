import AppKit
import IslandCore

/// Hızlı not (sol, sarı tonlu karo) + uygulama ve kısayol başlatıcısı (sağ karo; son hücre ekleme menüsüdür).
@MainActor
final class NotesPanelView: FlippedView, IslandPanel, NSTextViewDelegate {
    /// SwiftUI `NotesPanel`: not sütunu önce (`PanelAXOrder.first`), başlatıcı sonra.
    func axNavigationRank(of view: NSView) -> Int? {
        [noteTile].contains { view.isDescendant(of: $0) } ? 3 : 0
    }
    private let notes: NotesStore
    private let launcher: LauncherStore
    private let noteLabel = TextLabel("Hızlı Not", font: NSFont.systemFont(ofSize: 11, weight: .bold), color: Glass.yellow)
    private let noteTile = GlassTile(surface: .note)
    private let scroll: NSScrollView = NotesScrollView()
    private let textView: NSTextView
    private let launcherTile = GlassTile()
    private static let cell: CGFloat = 32
    private let addOutline = CAShapeLayer()
    private let addButton = FramedPopUpButton(frame: .zero, pullsDown: true)
    private let grid = NSScrollView()
    private let gridDocument = LazyStackView()
    private var tiles: [UUID: LauncherTileView] = [:]
    private var refreshTask: Task<Void, Never>?
    private lazy var observer = Observer(track: { [notes, launcher] in
        _ = notes.text; _ = launcher.items; _ = launcher.availableShortcuts
    }, apply: { [weak self] in self?.update() })

    init(notes: NotesStore, launcher: LauncherStore) {
        self.notes = notes
        self.launcher = launcher
        let textView = NotesTextView(frame: .zero)
        self.textView = textView
        super.init(frame: .zero)
        // SwiftUI `TextEditor`'ün metin görünümü ayarlarıyla birebir (çalışma anında okunmuştur): ekleme imleci sarı,
        //, akıllı tırnak/tire, metin değiştirme, otomatik düzeltme ve tamamlama açık; sürekli imla denetimi kapalı.
        textView.font = Fonts.body
        textView.textColor = Palette.primary
        textView.insertionPointColor = Glass.yellow
        textView.drawsBackground = false
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = true
        textView.isAutomaticDashSubstitutionEnabled = true
        textView.isAutomaticTextReplacementEnabled = true
        textView.isAutomaticSpellingCorrectionEnabled = true
        textView.isAutomaticTextCompletionEnabled = true
        textView.isGrammarCheckingEnabled = true
        textView.isContinuousSpellCheckingEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 5
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.delegate = self
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = false
        scroll.scrollerStyle = .overlay
        scroll.verticalScrollElasticity = .allowed
        scroll.documentView = textView
        noteTile.addSubview(noteLabel)
        noteTile.addSubview(scroll)

        addButton.isBordered = false
        addButton.pullsDown = true
        (addButton.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        addButton.setAccessibilityLabel("Başlatıcıya ekle")
        grid.drawsBackground = false
        grid.hasVerticalScroller = false
        grid.documentView = gridDocument
        grid.wantsLayer = true
        grid.layer?.cornerRadius = Glass.radius
        grid.layer?.masksToBounds = true
        addButton.wantsLayer = true
        addOutline.fillColor = nil
        addOutline.strokeColor = NSColor(white: 1, alpha: 0.34).cgColor
        addOutline.lineWidth = 1
        addOutline.lineDashPattern = [3.5, 3]
        addOutline.actions = IslandCanvasView.noActions
        gridDocument.wantsLayer = true
        gridDocument.layer?.addSublayer(addOutline)
        gridDocument.addSubview(addButton)
        launcherTile.addSubview(grid)
        launcherTile.setAccessibilityLabel("Başlatıcı")
        [noteTile, launcherTile].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    /// Uyku hâlindeki ön kurulum: not metni, menü ve kutucuklar mevcut veriden doldurulur; metin yerleşimi ve ilk çizim
    /// ilk açılıştan önce boşta yapılır (ölçüldü: ilk açılışta ~70 ms). Gözlem başlamaz.
    func prewarm() { update() }

    func didShow() {
        observer.start()
        refreshTask = Task { [launcher] in await launcher.refreshShortcutsIfNeeded() } // SwiftUI `.task`
    }

    func didHide() {
        observer.stop()
        refreshTask?.cancel()
        refreshTask = nil
    }

    private func update() {
        if textView.string != notes.text && !(window?.firstResponder === textView && textView.hasMarkedText()) {
            textView.string = notes.text
        }
        rebuildMenu()
        rebuildTiles()
        needsLayout = true
    }

    func textDidChange(_ notification: Notification) {
        if notes.text != textView.string { notes.text = textView.string }
    }

    /// Menü yalnız kısayol listesi değişince yeniden kurulur: yeni menü atamak açılır düğmenin simgesini her
    /// gösterimde yeniden rasterleştiriyordu.
    private var menuShortcuts: [String]?

    private func rebuildMenu() {
        guard menuShortcuts != launcher.availableShortcuts else { return }
        menuShortcuts = launcher.availableShortcuts
        let menu = NSMenu()
        let symbol = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        symbol.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .regular))
        menu.addItem(symbol) // açılır düğmenin başlık öğesi (yalnız simge)
        menu.addItem(StatusMenuItem(title: "Uygulama ekle…", keyEquivalent: "") { [launcher] in launcher.addApplication() })
        menu.addItem(StatusMenuItem(title: "Bağlantı ekle…", keyEquivalent: "") { [launcher] in launcher.addLink() })
        let shortcuts = NSMenuItem(title: "Kısayol sabitle", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        if launcher.availableShortcuts.isEmpty {
            let none = NSMenuItem(title: "Kısayol bulunamadı", action: nil, keyEquivalent: "")
            none.isEnabled = false
            sub.addItem(none)
        }
        for name in launcher.availableShortcuts {
            sub.addItem(StatusMenuItem(title: name, keyEquivalent: "") { [launcher] in launcher.pinShortcut(name) })
        }
        shortcuts.submenu = sub
        menu.addItem(shortcuts)
        addButton.menu = menu
        if addButton.contentTintColor != Palette.secondary { addButton.contentTintColor = Palette.secondary }
    }

    private func rebuildTiles() {
        let ids = launcher.items.map(\.id)
        for (id, tile) in tiles where !ids.contains(id) { tile.removeFromSuperview(); tiles[id] = nil }
        for item in launcher.items where tiles[item.id] == nil {
            let tile = LauncherTileView(title: launcher.title(for: item), icon: launcher.icon(for: item),
                                        launch: { [launcher] in launcher.launch(item) },
                                        remove: { [launcher] in launcher.remove(item) })
            tiles[item.id] = tile
            gridDocument.addSubview(tile)
        }
        let n = IslandLayoutEngine.Notes.self
        grid.verticalScrollElasticity = launcher.items.count < n.launcherColumns * n.launcherMaxRows ? .none : .allowed
    }

    override func layout() {
        super.layout()
        let n = IslandLayoutEngine.Notes.self
        let side: CGFloat = 9, cell = Self.cell
        let launcherWidth = n.launcherWidth + 2 * side
        let noteWidth = max(bounds.width - launcherWidth - Glass.gap, 0)
        noteTile.frame = CGRect(x: 0, y: 0, width: noteWidth, height: bounds.height)
        noteLabel.frame = CGRect(x: 11, y: 8, width: noteLabel.naturalWidth, height: noteLabel.lineHeight)
        let top = noteLabel.frame.maxY + 2
        // Metin görünümünün 5 pt'lik iç payı düşülür: not, başlıkla aynı hizada başlar.
        scroll.frame = CGRect(x: 6, y: top, width: max(noteWidth - 10, 0), height: max(bounds.height - top - 6, 0))
        textView.frame.size.width = scroll.contentSize.width
        textView.minSize = NSSize(width: 0, height: scroll.contentSize.height)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)

        launcherTile.frame = CGRect(x: noteWidth + Glass.gap, y: 0, width: launcherWidth, height: bounds.height)
        grid.frame = launcherTile.bounds
        // Üç sütun; öğelerden sonraki hücre ekleme yeridir. İki satıra sığınca dikeyde ortalanır, sığmayınca satır arası
        // daralır ve alttaki satır ucundan görünür.
        let count = launcher.items.count + 1
        let rows = (count + n.launcherColumns - 1) / n.launcherColumns
        let fits = rows <= n.launcherMaxRows
        let rowGap: CGFloat = fits ? 7 : 5
        let height = CGFloat(rows) * cell + CGFloat(rows - 1) * rowGap
        let y0 = fits ? max((bounds.height - CGFloat(n.launcherMaxRows) * cell - rowGap) / 2, 4) : 5
        func frame(_ index: Int) -> CGRect {
            pixelRect(CGRect(x: side + CGFloat(index % n.launcherColumns) * (cell + n.launcherSpacing),
                             y: y0 + CGFloat(index / n.launcherColumns) * (cell + rowGap), width: cell, height: cell))
        }
        var index = 0
        for item in launcher.items {
            guard let tile = tiles[item.id] else { continue }
            tile.frame = frame(index)
            index += 1
        }
        addButton.frame = frame(index)
        addOutline.frame = addButton.frame
        addOutline.path = CGPath(roundedRect: addOutline.bounds.insetBy(dx: 3, dy: 3), cornerWidth: 7, cornerHeight: 7, transform: nil)
        gridDocument.frame = CGRect(x: 0, y: 0, width: launcherWidth, height: max(y0 + height + 5, grid.contentSize.height))
    }
}

/// Başlatıcı kutucuğu: 32 pt simge, hover'da 1,08 ölçek, sağ tıkta "Kaldır".
@MainActor
final class LauncherTileView: PlainButton, TransientStateResettable {
    func resetTransientState() { hover.animate(to: 0, spec: nil) }

    private let image = DecorativeImageView()
    private let remove: () -> Void
    private var hoverArea: NSTrackingArea?

    init(title: String, icon: NSImage, launch: @escaping () -> Void, remove: @escaping () -> Void) {
        self.remove = remove
        super.init(action: launch)
        image.image = icon
        image.imageScaling = .scaleProportionallyUpOrDown
        image.wantsLayer = true
        image.setAccessibilityElement(false)
        addSubview(image)
        toolTip = title
        setAccessibilityLabel(title)
        setAccessibilityHelp(title)
    }

    override func layout() {
        super.layout()
        image.frame = bounds
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { setHover(true) }
    override func mouseExited(with event: NSEvent) { setHover(false) }

    /// 1,08 hover ölçeği `IslandMotion.control` yayıyla, simge merkezi çevresinde.
    private lazy var hover = LayerSpring(0) { [weak self] h in
        guard let layer = self?.image.layer else { return [] }
        return [(layer, "transform", LayerSpring.scale(1 + 0.08 * h, about: CGPoint(x: layer.bounds.midX, y: layer.bounds.midY), in: layer))]
    }

    private func setHover(_ on: Bool) { hover.animate(to: on ? 1 : 0, spec: AppMotion.control) }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(StatusMenuItem(title: "Kaldır", keyEquivalent: "") { [remove] in remove() })
        return menu
    }
}

/// The island is deliberately nonactivating. A standard NSTextView discards
/// the first click while making that panel key, leaving the window itself as
/// first responder. Accept that same click in this editor only, as the island's
/// other controls do; do not activate the application or steal focus on hover.
/// Erişilebilirlikte saydam kaydırma görünümü: metin alanı ve kaydırma çubuğu AX ağacında kalır, üst kaba taşınır.
/// Tam Klavye Erişimi, bir tıklama paneli anahtar pencere yaptığında pencere-anahtar oldu işleyicisinde ~1 sn klavye
/// odağı izlemesini kapatıyor ve imleci pencereye girişte odak zincirindeki ilk durağa koyuyordu. Bu durak kaydırma
/// alanı olunca fareyle düzenleyiciye tıklandıktan sonraki ilk Ctrl-Tab metin alanına inmekte harcanıyordu.
private final class NotesScrollView: NSScrollView {
    override func isAccessibilityElement() -> Bool { false }
}

private final class NotesTextView: NSTextView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
