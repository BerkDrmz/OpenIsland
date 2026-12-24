import AppKit
import AVFoundation
import CoreAudio
import IslandCore

// MARK: - Raf

/// Genişletilmiş raf (SwiftUI `ShelfPanel`): çoklu seçim, Quick Look, çok öğeli sürükleme, işlemler.
@MainActor
final class ShelfPanelView: FlippedView, IslandPanel {
    private let shelf: ShelfStore
    private let emptyTile = GlassTile()
    private let empty = PlaceholderStack(symbol: "tray", title: "Dosyaları çentiğe sürükleyin",
        detail: "Raftakileri önizleyebilir, topluca bir uygulamaya, Finder'a veya AirDrop'a bırakabilirsiniz.",
        maxDetailWidth: IslandLayoutEngine.Shelf.emptyTextWidth)
    private let scroll = NSScrollView()
    private let document = FlippedView()
    private var cells: [ShelfItem.ID: ShelfItemCell] = [:]
    private let status = TextLabel("", font: Fonts.caption2, color: Palette.tertiary, truncation: .byTruncatingMiddle)
    private let selectAll = PillButton("", action: {})
    /// Eylemler tek kapsülde durur (göz, AirDrop, kopyala, işlemler, kaldır).
    private let toolbar = RoundedView(radius: ShelfPanelView.barHeight / 2, fill: Glass.button)
    private static let barHeight: CGFloat = 24
    private var actions: [PlainButton] = []
    private let operations = NSPopUpButton(frame: .zero, pullsDown: true)
    private var isShown = false
    private var announcedAppear = false
    private lazy var observer = Observer(track: { [shelf] in
        _ = shelf.items; _ = shelf.selection; _ = shelf.thumbnails; _ = shelf.operationStatus; _ = shelf.isOperationRunning
    }, apply: { [weak self] in self?.update() })

    init(shelf: ShelfStore) {
        self.shelf = shelf
        super.init(frame: .zero)
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = false
        scroll.verticalScrollElasticity = .none
        scroll.documentView = document
        selectAll.applyGlass(height: Self.barHeight)
        toolbar.isCapsule = true
        toolbar.stroke = (Palette.rim, 0.5)
        selectAll.action = { [weak self] in
            guard let self else { return }
            self.shelf.selection.count == self.shelf.items.count ? self.shelf.clearSelection() : self.shelf.selectAll()
        }
        for (symbol, title) in [("eye", "Önizle"), ("antenna.radiowaves.left.and.right", "AirDrop"), ("doc.on.doc", "Kopyala"), ("trash", "Kaldır")] {
            let button = PlainButton { [weak self] in self?.perform(title) }
            let icon = SymbolView(symbol, size: 11, weight: .medium, color: title == "Kaldır" ? Glass.softRed : Palette.primary)
            button.addSubview(icon)
            button.toolTip = title
            button.setAccessibilityLabel(title)
            button.setAccessibilityHelp(title)
            actions.append(button)
        }
        operations.isBordered = false
        (operations.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        operations.toolTip = "İşlemler: zip'le, arşivi aç, resmi sıkıştır, yolu kopyala"
        operations.setAccessibilityLabel("İşlemler")
        emptyTile.addSubview(empty)
        [emptyTile, scroll, selectAll, status, toolbar].forEach(addSubview)
        // Çizimdeki sıra: işlemler menüsü "Kaldır"dan önce gelir.
        (actions.dropLast() + [operations] + actions.suffix(1)).forEach(toolbar.addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    /// Uyku hâlindeki ön kurulum: raf hücreleri mevcut öğelerle kurulur (`isShown` yanlış: görünme bildirimi yok).
    func prewarm() { update() }
    func didShow() { isShown = true; observer.start() }
    func didHide() { isShown = false; announcedAppear = false; observer.stop() }

    private func perform(_ title: String) {
        let targets = shelf.actionTargets
        switch title {
        case "Önizle": shelf.quickLook(targets)
        case "AirDrop": shelf.airDrop(targets.map(\.url))
        case "Kopyala": shelf.copyToPasteboard(targets)
        default: shelf.remove(targets)
        }
    }

    private func update() {
        let isEmpty = shelf.items.isEmpty
        emptyTile.isHidden = !isEmpty
        [scroll, status, selectAll, toolbar].forEach { $0.isHidden = isEmpty }
        // SwiftUI'de `onAppear(shelf.panelDidAppear)` yalnız dolu raf görünümündedir.
        if !isEmpty, isShown, !announcedAppear { announcedAppear = true; shelf.panelDidAppear() }
        if isEmpty { announcedAppear = false }
        guard !isEmpty else { return }
        let ids = Set(shelf.items.map(\.id))
        for (id, cell) in cells where !ids.contains(id) { cell.removeFromSuperview(); cells[id] = nil }
        for item in shelf.items {
            let cell = cells[item.id] ?? {
                let c = ShelfItemCell(shelf: shelf)
                cells[item.id] = c
                document.addSubview(c)
                return c
            }()
            cell.configure(item: item, thumbnail: shelf.thumbnails[item.url], isSelected: shelf.selection.contains(item.id))
        }
        let scope = shelf.selection.isEmpty ? "\(shelf.items.count) öğe" : "\(shelf.selection.count) / \(shelf.items.count) seçili"
        status.set(shelf.operationStatus ?? scope)
        status.textColor = shelf.operationStatus == nil ? Palette.secondary : Palette.primary
        let selectTitle = shelf.selection.count == shelf.items.count ? "Seçimi kaldır" : "Tümünü seç"
        selectAll.set(title: selectTitle)
        selectAll.setAccessibilityLabel(selectTitle)
        let targets = shelf.actionTargets
        let ops = shelf.availableOperations(for: targets)
        let menu = NSMenu()
        let head = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        head.image = NSImage(systemSymbolName: "wand.and.stars", accessibilityDescription: "İşlemler")?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
        menu.addItem(head)
        for op in ops { menu.addItem(StatusMenuItem(title: op.title, keyEquivalent: "") { [shelf] in shelf.perform(op, on: targets) }) }
        operations.menu = menu
        operations.isEnabled = !(ops.isEmpty || shelf.isOperationRunning)
        operations.contentTintColor = Palette.primary
        needsLayout = true
    }

    override func layout() {
        super.layout()
        emptyTile.frame = bounds
        empty.frame = emptyTile.bounds.insetBy(dx: Spacing.s, dy: 0)
        let barH = Self.barHeight
        let scrollH = bounds.height - barH - Glass.gap
        scroll.frame = CGRect(x: 0, y: 0, width: bounds.width, height: scrollH)
        var x: CGFloat = 0
        for item in shelf.items {
            guard let cell = cells[item.id] else { continue }
            cell.frame = CGRect(x: x, y: 0, width: IslandLayoutEngine.Shelf.tileSize.width, height: scrollH)
            x += IslandLayoutEngine.Shelf.tileSize.width + Spacing.xs
        }
        document.frame = CGRect(x: 0, y: 0, width: max(x - Spacing.xs, scroll.contentSize.width), height: scrollH)
        let by = bounds.height - barH, slot: CGFloat = 27
        let buttons = toolbar.subviews
        toolbar.frame = CGRect(x: bounds.width - CGFloat(buttons.count) * slot - 6, y: by, width: CGFloat(buttons.count) * slot + 6, height: barH)
        for (index, button) in buttons.enumerated() {
            button.frame = CGRect(x: 3 + CGFloat(index) * slot, y: 0, width: slot, height: barH)
            if let icon = button.subviews.first as? SymbolView { icon.frame = icon.drawingFrame(centeredIn: button.bounds) }
        }
        let aw = selectAll.preferredWidth + 6
        selectAll.frame = CGRect(x: 0, y: by, width: aw, height: barH)
        let sx = aw + Spacing.s
        status.frame = CGRect(x: sx, y: by + (barH - status.lineHeight) / 2,
                              width: max(min(status.naturalWidth, toolbar.frame.minX - Spacing.s - sx), 0), height: status.lineHeight)
    }
}

/// Raf öğesi: kendi cam karosunda küçük resim/simge + ad; seçili: mavi çizgi; hover: açık yüzey. Tıklama/çift tıklama/
/// ⌘⇧ seçim, sağ tık menüsü ve çok öğeli sürükleme oturumu.
@MainActor
private final class ShelfItemCell: GlassTile, NSDraggingSource, TransientStateResettable {
    func resetTransientState() { if isHovering { isHovering = false } }

    private let shelf: ShelfStore
    private var item: ShelfItem?
    private let image = DecorativeImageView()
    private let symbol = SymbolView("doc.fill", size: 28, color: Palette.secondary)
    private let name = TextLabel("", font: Fonts.caption2, color: Palette.secondary, alignment: .center, truncation: .byTruncatingMiddle)
    private var isSelected = false
    private var isHovering = false { didSet { updateColors() } }
    private var hoverArea: NSTrackingArea?
    private var mouseDownEvent: NSEvent?

    init(shelf: ShelfStore) {
        self.shelf = shelf
        super.init(radius: 14)
        image.imageScaling = .scaleProportionallyUpOrDown
        [image, symbol, name].forEach(addSubview)
        name.setAccessibilityElement(false)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityHelp("Seçmek için tıklayın, açmak için çift tıklayın, başka bir uygulamaya sürükleyin")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    func configure(item: ShelfItem, thumbnail: NSImage?, isSelected: Bool) {
        self.item = item
        self.isSelected = isSelected
        if item.isMissing {
            image.isHidden = true
            symbol.isHidden = false
            symbol.set("questionmark.folder", animated: false)
            symbol.setConfiguration(size: 26, weight: .regular)
            symbol.contentTintColor = Palette.tertiary
        } else if let thumbnail {
            image.image = thumbnail
            image.isHidden = false
            symbol.isHidden = true
        } else {
            image.isHidden = true
            symbol.isHidden = false
            symbol.set("doc.fill", animated: false)
            symbol.setConfiguration(size: 28, weight: .regular)
            symbol.contentTintColor = Palette.secondary
        }
        name.set(item.isMissing ? "Bulunamadı" : item.name)
        toolTip = item.url.path
        setAccessibilityLabel(item.isMissing ? "\(item.name), bulunamadı" : item.name)
        setAccessibilitySelected(isSelected)
        updateColors()
        needsLayout = true
    }

    private func updateColors() {
        outline = isSelected ? Glass.blue : nil
        isHighlighted = isHovering
        name.textColor = isSelected ? Palette.primary : Palette.secondary
    }

    override func layout() {
        super.layout()
        let side = max(bounds.height - 7 - 3 - name.lineHeight - 6, 0)
        let box = CGRect(x: (bounds.width - side) / 2, y: 7, width: side, height: side)
        image.frame = box
        symbol.frame = symbol.drawingFrame(centeredIn: box)
        name.frame = CGRect(x: 6, y: box.maxY + 3, width: max(bounds.width - 12, 0), height: name.lineHeight)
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
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func mouseDown(with event: NSEvent) { mouseDownEvent = event }

    override func mouseDragged(with event: NSEvent) {
        guard let down = mouseDownEvent, let item else { return }
        let urls = shelf.dragPayload(startingAt: item)
        guard !urls.isEmpty else { return }
        let distance = hypot(event.locationInWindow.x - down.locationInWindow.x, event.locationInWindow.y - down.locationInWindow.y)
        guard distance > 3 else { return }
        mouseDownEvent = nil
        let origin = convert(down.locationInWindow, from: nil)
        let items = urls.enumerated().map { index, url -> NSDraggingItem in
            let dragItem = NSDraggingItem(pasteboardWriter: url as NSURL)
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            let offset = CGFloat(min(index, 4)) * 6
            dragItem.setDraggingFrame(CGRect(x: origin.x - 24 + offset, y: origin.y - 24 - offset, width: 48, height: 48), contents: icon)
            return dragItem
        }
        let session = beginDraggingSession(with: items, event: down, source: self)
        session.draggingFormation = .pile
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    override func mouseUp(with event: NSEvent) {
        guard mouseDownEvent != nil, let item else { return }
        mouseDownEvent = nil
        if event.clickCount >= 2 { shelf.open(item) } else {
            shelf.select(item, modifiers: event.modifierFlags.intersection(.deviceIndependentFlagsMask))
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard let item else { return false }
        shelf.select(item, modifiers: [])
        return true
    }

    nonisolated func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let item else { return nil }
        let targets = isSelected ? shelf.actionTargets : [item]
        let menu = NSMenu()
        let shelf = self.shelf
        menu.addItem(StatusMenuItem(title: "Aç", keyEquivalent: "") { targets.forEach(shelf.open) })
        menu.addItem(StatusMenuItem(title: "Hızlı Bakış", keyEquivalent: "") { shelf.quickLook(targets) })
        menu.addItem(StatusMenuItem(title: "Finder'da Göster", keyEquivalent: "") { shelf.revealInFinder(targets) })
        menu.addItem(StatusMenuItem(title: "AirDrop ile Gönder", keyEquivalent: "") { shelf.airDrop(targets.map(\.url)) })
        menu.addItem(StatusMenuItem(title: "Kopyala", keyEquivalent: "") { shelf.copyToPasteboard(targets) })
        let operations = shelf.availableOperations(for: targets)
        if !operations.isEmpty, !shelf.isOperationRunning {
            menu.addItem(.separator())
            for operation in operations {
                menu.addItem(StatusMenuItem(title: operation.title, keyEquivalent: "") { shelf.perform(operation, on: targets) })
            }
        }
        menu.addItem(.separator())
        menu.addItem(StatusMenuItem(title: "Raftan Kaldır", keyEquivalent: "") { shelf.remove(targets) })
        return menu
    }
}

// MARK: - Ayna

/// Ayna: kamera önizlemesi karoyu doldurur; kamera seçimi ve gizlilik notu görüntünün üstündedir.
@MainActor
final class MirrorPanelView: FlippedView, IslandPanel {
    private let mirror: CameraMirror
    private let screen = RoundedView(radius: 18, fill: NSColor(srgbRed: 0.1, green: 0.1, blue: 0.106, alpha: 1))
    private let preview = CameraPreview.PreviewView()
    private let stateIcon = SymbolView("web.camera", size: 22, color: Palette.tertiary)
    private let spinner = NSProgressIndicator()
    private let caption = TextLabel("", font: Fonts.caption, color: Palette.secondary, alignment: .center)
    private let actionButton = PillButton("", action: {})
    private static let pillHeight: CGFloat = 24
    private let cameraPill = RoundedView(radius: MirrorPanelView.pillHeight / 2, fill: NSColor(white: 0, alpha: 0.55))
    private let cameraIcon = SymbolView("video.fill", size: 9, weight: .medium)
    private let cameraMenu = MenuField(frame: .zero, pullsDown: false)
    private let privacyPill = RoundedView(radius: MirrorPanelView.pillHeight / 2, fill: NSColor(white: 0, alpha: 0.55))
    private let privacy = TextLabel("Görüntü kaydedilmez", font: Fonts.caption2)
    private lazy var observer = Observer(track: { [mirror] in
        _ = mirror.state; _ = mirror.cameras; _ = mirror.selectedCameraID
    }, apply: { [weak self] in self?.update() })

    init(mirror: CameraMirror) {
        self.mirror = mirror
        super.init(frame: .zero)
        screen.stroke = (Palette.rim, 0.5)
        screen.layer?.masksToBounds = true
        screen.setAccessibilityElement(true)
        screen.setAccessibilityRole(.group)
        screen.setAccessibilityLabel("Kamera önizlemesi")
        preview.wantsLayer = true
        spinner.style = .spinning
        spinner.controlSize = .small
        caption.maximumLines = 0
        cameraMenu.font = Fonts.caption2
        cameraMenu.alignsTitleRight = false
        cameraMenu.toolTip = "Kamera seç"
        cameraMenu.setAccessibilityLabel("Kamera seç")
        cameraMenu.target = self
        cameraMenu.action = #selector(pickCamera(_:))
        for pill in [cameraPill, privacyPill] { pill.isCapsule = true; pill.stroke = (Palette.rim, 0.5) }
        cameraPill.addSubview(cameraIcon)
        cameraPill.addSubview(cameraMenu)
        privacyPill.addSubview(privacy)
        privacyPill.toolTip = "Sekmeden çıkınca kamera kapanır"
        actionButton.applyGlass(height: Self.pillHeight)
        [preview, stateIcon, spinner].forEach(screen.addSubview)
        [screen, caption, actionButton, cameraPill, privacyPill].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    func didShow() {
        mirror.panelDidAppear()
        mirror.refreshCameras() // kamera menüsünün onAppear'ı
        observer.start()
    }

    func didHide() {
        observer.stop()
        mirror.panelDidDisappear()
    }

    @objc private func pickCamera(_ sender: NSPopUpButton) {
        guard let id = sender.selectedItem?.representedObject as? String,
              let camera = mirror.cameras.first(where: { $0.id == id }) else { return }
        mirror.select(camera)
    }

    private func update() {
        let state = mirror.state
        preview.isHidden = state != .running
        if state == .running, preview.previewLayer.session !== mirror.session { preview.previewLayer.session = mirror.session }
        let failed = state == .denied || state == .unavailable
        stateIcon.isHidden = !failed
        stateIcon.set(state == .denied ? "video.slash.fill" : "web.camera", animated: false)
        spinner.isHidden = !(state == .idle || state == .starting)
        if spinner.isHidden { spinner.stopAnimation(nil) } else { spinner.startAnimation(nil) }
        let text: String = switch state {
        case .running: ""
        case .denied: "Kamera izni verilmedi. Sistem Ayarları › Gizlilik ve Güvenlik › Kamera."
        case .unavailable: "Kamera başlatılamadı. Kapak kapalı olabilir ya da kamera az önce başka bir uygulamadaydı."
        case .idle, .starting: "Kamera başlatılıyor…"
        }
        caption.set(text)
        caption.isHidden = state == .running
        actionButton.isHidden = !failed
        if state == .denied {
            actionButton.set(title: "Kamera iznini aç")
            actionButton.action = { NSWorkspace.shared.open(PermissionsCenter.Pane.camera.url) }
        } else if state == .unavailable {
            actionButton.set(title: "Yeniden dene")
            actionButton.action = { [mirror] in mirror.start() }
        }
        actionButton.setAccessibilityLabel(state == .denied ? "Kamera iznini aç" : "Yeniden dene")
        cameraMenu.removeAllItems()
        for camera in mirror.cameras {
            cameraMenu.addItem(withTitle: camera.name)
            cameraMenu.lastItem?.representedObject = camera.id
        }
        if let index = mirror.cameras.firstIndex(where: { $0.id == mirror.selectedCameraID }) { cameraMenu.selectItem(at: index) }
        cameraPill.isHidden = mirror.cameras.isEmpty || state == .denied
        privacyPill.isHidden = state != .running
        needsLayout = true
    }

    override func layout() {
        super.layout()
        screen.frame = bounds
        preview.frame = screen.bounds
        preview.previewLayer.frame = preview.bounds
        let pill = Self.pillHeight, inset: CGFloat = 7, y = bounds.height - inset - pill
        let pw = privacyPill.isHidden ? 0 : pixelCeil(privacy.exactWidth) + 20
        privacyPill.frame = CGRect(x: bounds.width - inset - pw, y: y, width: pw, height: pill)
        privacy.frame = CGRect(x: 10, y: (pill - privacy.lineHeight) / 2, width: max(pw - 20, 0), height: privacy.lineHeight)
        let iw = cameraIcon.layoutSize.width
        let room = bounds.width - 2 * inset - (pw > 0 ? pw + 8 : 0)
        let cw = max(min(10 + iw + 6 + cameraMenu.preferredWidth + 9, room), 0)
        cameraPill.frame = CGRect(x: inset, y: y, width: cw, height: pill)
        cameraIcon.frame = cameraIcon.drawingFrame(centeredIn: CGRect(x: 10, y: 0, width: iw, height: pill))
        cameraMenu.frame = CGRect(x: 10 + iw + 6, y: 0, width: max(cw - 25 - iw, 0), height: pill)
        // Simge/bekleme, açıklama ve düğme birlikte ortalanır.
        let captionWidth = min(bounds.width - 40, 280)
        let ch = caption.isHidden ? 0 : caption.height(forWidth: captionWidth)
        let sp = spinner.fittingSize, icon = stateIcon.layoutSize
        let markH = spinner.isHidden ? icon.height : sp.height
        let ah = actionButton.isHidden ? 0 : pill + 8
        // Düğmeli durumda alttaki kamera seçimine yer kalır.
        let area = bounds.height - (actionButton.isHidden || cameraPill.isHidden ? 0 : pill + inset)
        var cy = max((area - markH - 7 - ch - ah) / 2, 4)
        stateIcon.frame = stateIcon.drawingFrame(layoutOrigin: CGPoint(x: (bounds.width - icon.width) / 2, y: cy))
        spinner.frame = CGRect(x: (bounds.width - sp.width) / 2, y: cy, width: sp.width, height: sp.height)
        cy += markH + 7
        caption.frame = CGRect(x: (bounds.width - captionWidth) / 2, y: cy, width: captionWidth, height: ch)
        cy += ch + 8
        let aw = actionButton.preferredWidth + 8
        actionButton.frame = pixelRect(CGRect(x: (bounds.width - aw) / 2, y: cy, width: aw, height: pill))
    }
}
