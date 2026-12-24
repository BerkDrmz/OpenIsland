import AppKit
import IslandCore

/// Pano geçmişi tam genişlikte: üstte arama, temizleme ve "İndir"; altında satırlar. İndirme formu aynı alanda açılır
/// (panel boyutu değişmez); kapatılınca geçmiş geri gelir.
/// Liste sanallaştırılmıştır: yalnız görünen satırlar kurulur ve kaydırınca yeniden kullanılır.
@MainActor
final class ClipboardPanelView: FlippedView, IslandPanel, NSTextFieldDelegate {
    private typealias Metrics = IslandLayoutEngine.ClipboardList
    private let history: ClipboardHistory
    private let downloader: LinkDownloader
    private let list: ClipListView
    private let listTile: ClipListTile
    private let searchBox = RoundedView(radius: Metrics.searchHeight / 2, fill: Glass.button)
    private let searchIcon = SymbolView("magnifyingglass", size: 10, weight: .medium, color: Palette.secondary)
    private let search = NSTextField()
    private let clear: PillButton
    private let download: PillButton
    /// macOS 27.2+ pano izni "Sor": bekleyen kopyayı kullanıcı isteğiyle ekler / izin ayarını açar.
    private let addPending: PillButton
    private let pasteSettings: PillButton
    private let placeholder = PlaceholderStack(symbol: "doc.on.clipboard", title: "", detail: "", spacing: 6)
    private let noResult = TextLabel("", font: Fonts.caption, color: Palette.secondary, alignment: .center)
    private let downloadView: LinkDownloadView
    private var showsDownload = false
    private var isShown = false
    private lazy var observer = Observer(track: { [history, downloader] in
        _ = history.items; _ = history.isBlockedBySystem; _ = history.isRunning; _ = history.needsPasteAccess
        _ = downloader.phase; _ = downloader.progress
    }, apply: { [weak self] in self?.update() })

    init(history: ClipboardHistory, downloader: LinkDownloader, preferences: Preferences) {
        self.history = history
        self.downloader = downloader
        list = ClipListView(history: history, preferences: preferences)
        listTile = ClipListTile(list: list)
        clear = PillButton(nil, symbol: "trash") { history.clear() }
        download = PillButton("", symbol: "arrow.down") {}
        addPending = PillButton("Yeni kopyayı ekle") { history.addPendingCopy() }
        pasteSettings = PillButton("İzin ayarı") { NSWorkspace.shared.open(PermissionsCenter.Pane.pasteboard.url) }
        downloadView = LinkDownloadView(downloader: downloader)
        super.init(frame: .zero)
        search.isBordered = false
        search.isBezeled = false
        search.drawsBackground = false
        search.focusRingType = .none
        search.font = Fonts.caption
        search.textColor = Palette.primary
        search.cell?.isScrollable = true
        search.placeholderAttributedString = NSAttributedString(string: "Geçmişte ara",
            attributes: [.font: Fonts.caption, .foregroundColor: Palette.secondary])
        search.setAccessibilityLabel("Geçmişte ara")
        search.delegate = self
        searchBox.addSubview(searchIcon)
        searchBox.addSubview(search)
        searchIcon.setAccessibilityElement(false)
        clear.setAccessibilityLabel("Geçmişi temizle")
        clear.toolTip = "Geçmişi temizle (sabitlenenler kalır)"
        clear.setAccessibilityHelp("Sabitlenen kayıtlar kalır")
        download.toolTip = "Bağlantıdan video veya ses indir"
        download.setAccessibilityLabel("Bağlantıdan indir")
        download.action = { [weak self] in self?.setShowsDownload(true) }
        addPending.setAccessibilityHelp("macOS panodan okumak için izin isteyebilir")
        pasteSettings.setAccessibilityLabel("Pano izin ayarını aç")
        pasteSettings.toolTip = "\"Her zaman izin ver\" seçilirse macOS bir daha sormaz"
        pasteSettings.setAccessibilityHelp("\"Her zaman izin ver\" seçilirse macOS bir daha sormaz")
        for pill in [clear, download, addPending, pasteSettings] { pill.applyGlass(height: Metrics.searchHeight) }
        searchBox.isCapsule = true
        searchBox.stroke = (Palette.rim, 0.5)
        downloadView.isHidden = true
        noResult.isHidden = true
        downloadView.onClose = { [weak self] in self?.setShowsDownload(false) }
        [placeholder, searchBox, addPending, pasteSettings, clear, download, noResult, listTile, downloadView].forEach(addSubview)
    }

    /// Form ile geçmiş arasında geçiş (animasyonsuz, aynı alan). Sürmekte olan indirme etkilenmez.
    private func setShowsDownload(_ value: Bool) {
        guard showsDownload != value else { return }
        showsDownload = value
        if isShown { value ? downloadView.didShow() : downloadView.didHide() }
        update()
        if value { downloadView.focusField() } else { window?.makeFirstResponder(nil) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    /// Uyku hâlindeki ön kurulum: geçmiş satırları mevcut veriden kurulur (gözlem başlamaz).
    func prewarm() { update() }

    func didShow() {
        isShown = true
        list.refreshAges()
        observer.start()
        if showsDownload { downloadView.didShow() }
    }

    func didHide() {
        isShown = false
        observer.stop(); list.endHover()
        if showsDownload { downloadView.didHide() }
        // Bir sonraki açılış bütün geçmişle başlar.
        if !search.stringValue.isEmpty { search.stringValue = ""; update() }
    }

    private func update() {
        let blocked = history.isBlockedBySystem
        let empty = history.items.isEmpty
        let pending = history.needsPasteAccess && !blocked
        let query = search.stringValue
        let shown = query.isEmpty ? history.items : history.items.filter { $0.matches(query) }
        downloadView.isHidden = !showsDownload
        download.isHidden = showsDownload
        placeholder.isHidden = !(blocked || empty) || showsDownload
        listTile.isHidden = blocked || empty || showsDownload || shown.isEmpty
        searchBox.isHidden = blocked || empty || pending || showsDownload
        clear.isHidden = searchBox.isHidden || !history.hasUnpinned
        [addPending, pasteSettings].forEach { $0.isHidden = !pending || showsDownload }
        noResult.isHidden = blocked || empty || showsDownload || !shown.isEmpty
        if blocked {
            placeholder.update(symbol: "hand.raised.fill", title: "Pano erişimi engellendi",
                               detail: "Sistem Ayarları › Gizlilik ve Güvenlik bölümünden OpenIsland'in panoya erişimine izin verin.")
        } else if empty && pending {
            placeholder.update(symbol: "doc.on.clipboard", title: "Yeni kopya izin bekliyor",
                               detail: "macOS okumadan önce izin ister.")
        } else if empty {
            placeholder.update(symbol: "doc.on.clipboard", title: "Pano geçmişi boş",
                               detail: history.isRunning ? "Kopyaladığınız metin, görsel ve dosyalar burada görünür." : "Pano geçmişi Ayarlar'dan kapatılmış.")
        } else if shown.isEmpty {
            noResult.set("\u{201C}\(query)\u{201D} için sonuç yok")
        }
        if !blocked { list.set(items: shown) }
        updateDownloadPill()
        needsLayout = true
    }

    private func updateDownloadPill() {
        func percent(_ prefix: String, _ fallback: String) -> String {
            downloader.progress.map { prefix + String(format: "%%%d", Int(($0 * 100).rounded())) } ?? fallback
        }
        let title = switch downloader.phase {
        case .inspecting: "İnceleniyor…"
        case .downloading: percent("", "İndiriliyor")
        case .finalizing: "Hazırlanıyor"
        case .installingEngine: percent("Motor ", "Motor")
        default: ""
        }
        download.set(title: title)
        download.setAccessibilityValue(downloader.phase.isBusy ? title : nil)
    }

    // MARK: Arama

    func controlTextDidChange(_ notification: Notification) {
        list.scrollToTop()
        update()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.cancelOperation(_:)) where !search.stringValue.isEmpty:
            search.stringValue = "" // ilk Esc aramayı siler, ikincisi adayı kapatır
            update()
            return true
        case #selector(NSResponder.insertNewline(_:)):
            list.copyFirst()
            return true
        default: return false
        }
    }

    override func layout() {
        super.layout()
        let w = bounds.width, row = Metrics.searchHeight, gap: CGFloat = 5
        let dw = max(download.preferredWidth + 4, row)
        download.frame = CGRect(x: w - dw, y: 0, width: dw, height: row)
        var right = w - dw - gap
        if !clear.isHidden {
            clear.frame = CGRect(x: right - row, y: 0, width: row, height: row)
            right -= row + gap
        }
        searchBox.frame = CGRect(x: 0, y: 0, width: right, height: row)
        let s = searchIcon.layoutSize
        searchIcon.frame = searchIcon.drawingFrame(layoutOrigin: CGPoint(x: 10, y: (row - s.height) / 2))
        let fh = TextMetrics.lineHeight(for: Fonts.caption) + 3
        search.frame = pixelRect(CGRect(x: 25, y: (row - fh) / 2, width: max(searchBox.bounds.width - 35, 0), height: fh))
        let aw = addPending.preferredWidth + 6
        addPending.frame = CGRect(x: 0, y: 0, width: aw, height: row)
        pasteSettings.frame = CGRect(x: aw + gap, y: 0, width: pasteSettings.preferredWidth + 6, height: row)
        let top = row + Metrics.searchGap
        let area = CGRect(x: 0, y: top, width: w, height: bounds.height - top)
        listTile.frame = CGRect(x: 0, y: top, width: w, height: min(area.height, max(CGFloat(list.count), 1) * Metrics.rowHeight))
        noResult.frame = CGRect(x: Spacing.m, y: area.midY - noResult.lineHeight / 2, width: w - 2 * Spacing.m, height: noResult.lineHeight)
        placeholder.frame = addPending.isHidden ? bounds : area
        downloadView.frame = bounds
    }
}

/// Satırların ortak cam karosu; liste karonun yuvarlak köşelerinde kesilir. Az kayıtta karo satırlar kadar uzundur.
@MainActor
private final class ClipListTile: GlassTile {
    let list: ClipListView

    init(list: ClipListView) {
        self.list = list
        super.init(radius: 14)
        list.wantsLayer = true
        list.layer?.cornerRadius = 13.5
        list.layer?.cornerCurve = .continuous
        list.layer?.masksToBounds = true
        addSubview(list)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    override func layout() { super.layout(); list.frame = bounds.insetBy(dx: 0.5, dy: 0) }
}

/// Sanallaştırılmış dikey liste (gösterge çubuğu yok). Satırlar 25 pt, bitişik.
@MainActor
private final class ClipListView: NSScrollView {
    private let history: ClipboardHistory
    private let preferences: Preferences
    private let document = LazyStackView()
    private var items: [ClipItem] = []
    private var rows: [UUID: ClipRowView] = [:]
    private var pool: [ClipRowView] = []
    private static let rowHeight = IslandLayoutEngine.ClipboardList.rowHeight

    init(history: ClipboardHistory, preferences: Preferences) {
        self.history = history
        self.preferences = preferences
        super.init(frame: .zero)
        drawsBackground = false
        hasVerticalScroller = false
        hasHorizontalScroller = false
        verticalScrollElasticity = .allowed
        documentView = document
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: contentView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    func set(items newItems: [ClipItem]) {
        guard newItems != items else { return } // panel her gösterildiğinde aynı liste gelir
        items = newItems
        let ids = Set(items.map(\.id))
        for (id, row) in rows where !ids.contains(id) { row.removeFromSuperview(); rows[id] = nil; pool.append(row) }
        // Yeni içerik: görünen satırlar mevcut nesnelerini korur, verisi güncellenir.
        for (id, row) in rows { if let item = items.first(where: { $0.id == id }) { row.configure(item) } }
        layoutRows()
    }

    var count: Int { items.count }
    func scrollToTop() { contentView.scroll(to: .zero); reflectScrolledClipView(contentView) }
    func copyFirst() { items.first.map { rows[$0.id]?.copyItem() } }
    /// "4 dk" gibi yaşlar yalnız panel açılırken tazelenir (dakikalık zamanlayıcı yok).
    func refreshAges() { rows.values.forEach { $0.refreshMeta() } }

    func endHover() { rows.values.forEach { $0.endHover() } }

    @objc private func scrolled() { layoutRows() }

    override func layout() {
        super.layout()
        layoutRows()
    }

    private func layoutRows() {
        let width = contentView.bounds.width
        let total = CGFloat(items.count) * Self.rowHeight
        let size = CGSize(width: width, height: max(total, contentView.bounds.height))
        if document.frame.size != size { document.frame.size = size }
        // LazyVStack gibi: görünen alan + aşağıda bir görünür yükseklik kadar önceden kurulur.
        var visible = contentView.bounds
        visible.size.height *= 2
        var keep = Set<UUID>()
        for (index, item) in items.enumerated() {
            let y = CGFloat(index) * Self.rowHeight
            let frame = CGRect(x: 0, y: y, width: width, height: Self.rowHeight)
            guard frame.intersects(visible) else { continue }
            keep.insert(item.id)
            let row = rows[item.id] ?? dequeue(item)
            if row.frame != frame { row.frame = frame }
            if row.showsSeparator != (index > 0) { row.showsSeparator = index > 0 }
        }
        for (id, row) in rows where !keep.contains(id) { row.removeFromSuperview(); rows[id] = nil; pool.append(row) }
    }

    private func dequeue(_ item: ClipItem) -> ClipRowView {
        let row = pool.popLast() ?? ClipRowView(history: history, preferences: preferences)
        row.configure(item)
        document.addSubview(row)
        rows[item.id] = row
        return row
    }
}

/// Pano satırı: tür simgesi (görselde küçük önizleme), içerik, "uygulama · süre" ve iğne. İmleç üzerindeyken sil ve
/// sabitle düğmeleri görünür; tıklayınca kopyalar ve 1,2 sn "Kopyalandı" yazar.
@MainActor
private final class ClipRowView: RoundedView, TransientStateResettable {
    func resetTransientState() {
        resetWork?.cancel()
        guard isHovering || didCopy else { return }
        didCopy = false
        isHovering = false
        updateState()
    }

    private let history: ClipboardHistory
    private let preferences: Preferences
    private var item: ClipItem?
    private let badge = SymbolBadge("doc", size: 9, fill: ClipRowView.fileColor)
    private let hover = RoundedView(radius: 8, fill: Palette.clearWhite)
    private let separator = SeparatorView()
    private static let fileColor = NSColor(srgbRed: 0.36, green: 0.36, blue: 0.385, alpha: 1)
    private static let linkColor = Glass.actionBlue
    private static let textColor = NSColor(srgbRed: 0.6, green: 0.4, blue: 0.02, alpha: 1)
    private static let codeColor = NSColor(srgbRed: 0.43, green: 0.345, blue: 0.8, alpha: 1)
    private static let imageColor = NSColor(srgbRed: 0.13, green: 0.52, blue: 0.27, alpha: 1)
    private static let codeFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    private let thumbnail = DecorativeImageView()
    private let text = TextLabel("", font: Fonts.body)
    private let meta = TextLabel("", font: Fonts.caption2, color: Palette.secondary, alignment: .right)
    private let pin = PlainButton()
    private let pinIcon = SymbolView("pin", size: 10, weight: .medium, color: Palette.secondary)
    private let trash = PlainButton()
    private let trashIcon = SymbolView("trash", size: 10, weight: .medium, color: Palette.secondary)
    private var hoverArea: NSTrackingArea?
    private var isHovering = false { didSet { if isHovering != oldValue { updateState() } } }
    private var didCopy = false { didSet { if didCopy != oldValue { updateState() } } }
    private var resetWork: DispatchWorkItem?
    private var didResolveCleanLink = false
    private var cleanLink: String?

    init(history: ClipboardHistory, preferences: Preferences) {
        self.history = history
        self.preferences = preferences
        super.init(radius: 0, fill: .clear)
        trash.addSubview(trashIcon)
        trash.setAccessibilityLabel("Geçmişten sil")
        trash.toolTip = "Geçmişten sil"
        trash.isHidden = true
        pin.addSubview(pinIcon)
        pin.isHidden = true
        thumbnail.imageScaling = .scaleProportionallyUpOrDown
        thumbnail.wantsLayer = true
        thumbnail.layer?.cornerRadius = 4
        thumbnail.layer?.masksToBounds = true
        thumbnail.layer?.contentsGravity = .resizeAspectFill
        meta.setAccessibilityElement(false)
        [separator, hover, badge, thumbnail, text, meta, trash, pin].forEach(addSubview)
        trash.action = { [weak self] in self?.delete() }
        pin.action = { [weak self] in self?.togglePin() }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityHelp("Panoya kopyalar")
        text.setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    /// İlk satırın üstünde ayırıcı olmaz.
    var showsSeparator = true { didSet { separator.isHidden = !showsSeparator } }

    func configure(_ item: ClipItem) {
        guard item != self.item else { return }
        let changed = self.item?.id != item.id
        self.item = item
        didResolveCleanLink = false
        cleanLink = nil
        if changed { resetWork?.cancel(); didCopy = false; isHovering = false }
        var symbol = "doc.fill", color = Self.fileColor, font = Fonts.body, preview: NSImage?, label: String
        switch item.content {
        case .text(let value):
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            text.set(LinkDisplay.compact(trimmed) ?? Self.visiblePrefix(trimmed))
            switch ClipboardRules.kind(of: trimmed) {
            case .link: symbol = "link"; color = Self.linkColor
            case .code: symbol = "chevron.left.forwardslash.chevron.right"; color = Self.codeColor; font = Self.codeFont
            case .plain: symbol = "textformat"; color = Self.textColor
            }
            label = trimmed
        case .image(let image):
            text.set(image.title)
            preview = history.thumbnail(for: image)
            symbol = "photo.fill"
            color = Self.imageColor
            label = image.title
        case .files(let urls):
            label = urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) dosya"
            text.set(label)
            if urls.count > 1 { symbol = "doc.on.doc.fill" }
        }
        thumbnail.image = preview
        thumbnail.isHidden = preview == nil
        badge.isHidden = preview != nil
        badge.icon.set(symbol, animated: false)
        badge.fill = color
        text.font = font
        setAccessibilityLabel(item.isPinned ? label + ", sabit" : label)
        updateState()
    }

    /// Satır tek satırdır; CoreText'in bütün dizgiyi şekillendirmemesi için yalnız görünen kısım verilir: ilk 512 görünür
    /// karakter (satır genişliğinin birkaç katı) ve devamı varsa ilk satır sonu, böylece kesme ve "…" aynı kalır.
    static func visiblePrefix(_ text: String) -> String {
        var visible = 0
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            index = text.index(after: index)
            if !character.isWhitespace { visible += 1 }
            if visible >= 512 { break }
        }
        return index < text.endIndex ? String(text[..<index]) + "\n…" : text
    }

    func refreshMeta() {
        guard let item else { return }
        if didCopy {
            meta.set("Kopyalandı")
            meta.textColor = Palette.primary
        } else {
            let age = ClipboardRules.age(of: item.date, now: Date())
            meta.set(item.sourceApp.map { "\($0) · \(age)" } ?? age)
            meta.textColor = Palette.secondary
        }
        needsLayout = true
    }

    private func updateState() {
        let pinned = item?.isPinned ?? false
        hover.fill = isHovering ? Palette.fillHover : Palette.clearWhite
        trash.isHidden = !isHovering
        pin.isHidden = !isHovering && !pinned
        pinIcon.set(pinned ? "pin.fill" : "pin", animated: false)
        pinIcon.contentTintColor = pinned ? .systemOrange : Palette.secondary
        pin.toolTip = pinned ? "Sabitlemeyi kaldır" : "Sabitle"
        pin.setAccessibilityLabel(pin.toolTip)
        meta.isHidden = isHovering && !didCopy
        refreshMeta()
    }

    func endHover() { isHovering = false }

    func copyItem() {
        guard let item, history.copy(item) else { return }
        confirmCopy()
    }

    private func togglePin() { if let item { history.togglePin(item) } }

    // Resolve only when the user opens the menu or queries this row's AX actions,
    // not on hover, panel animation frames, or in a clipboard/background monitor.
    private func resolvedCleanLink() -> String? {
        if !didResolveCleanLink {
            didResolveCleanLink = true
            if let item, case .text(let value) = item.content { cleanLink = TrackingURLCleaner.clean(value) }
        }
        return cleanLink
    }

    @discardableResult
    private func copyCleanLink() -> Bool {
        guard let item, let value = resolvedCleanLink() else { return false }
        history.copy(ClipItem(content: .text(value), date: Date(), sourceApp: item.sourceApp, sourceBundleID: item.sourceBundleID))
        confirmCopy()
        return true
    }

    private func confirmCopy() {
        didCopy = true
        resetWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.didCopy = false }
        resetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    private func delete() {
        guard let item else { return }
        history.remove(item)
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        // Simge sütununun ortası sabittir: metinler her türde aynı yerden başlar.
        let column: CGFloat = 18
        hover.frame = CGRect(x: 3, y: 2, width: max(bounds.width - 6, 0), height: h - 4)
        separator.frame = CGRect(x: 36, y: 0, width: max(bounds.width - 36, 0), height: 0.5)
        if !thumbnail.isHidden {
            thumbnail.frame = pixelRect(CGRect(x: column - 11, y: (h - 17) / 2, width: 22, height: 17))
        } else {
            badge.frame = pixelRect(CGRect(x: column - 9, y: (h - 18) / 2, width: 18, height: 18))
        }
        let x: CGFloat = 36
        var right = bounds.width - 6
        // Tıklama alanları satır boyunca 22 pt.
        for (button, symbol) in [(pin, pinIcon), (trash, trashIcon)] where !button.isHidden {
            button.frame = CGRect(x: right - 22, y: 0, width: 22, height: h)
            symbol.frame = symbol.drawingFrame(centeredIn: button.bounds)
            right -= 22
        }
        if pin.isHidden { right -= 22 } // iğne sütunu boşken de ayrılır: süreler alt alta durur
        if !meta.isHidden {
            let mw = min(meta.naturalWidth, (bounds.width - x) * 0.45)
            meta.frame = CGRect(x: right - 4 - mw, y: (h - meta.lineHeight) / 2, width: mw, height: meta.lineHeight)
            right = meta.frame.minX
        }
        text.frame = CGRect(x: x, y: (h - text.lineHeight) / 2, width: min(text.naturalWidth, max(right - 8 - x, 0)), height: text.lineHeight)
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
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard frame.contains(point) else { return nil }
        let local = convert(point, from: superview)
        return trash.hitTest(local) ?? pin.hitTest(local) ?? self
    }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { copyItem() }
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func accessibilityPerformPress() -> Bool { copyItem(); return true }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        var actions = [NSAccessibilityCustomAction(name: item?.isPinned == true ? "Sabitlemeyi kaldır" : "Sabitle") { [weak self] in
            self?.togglePin(); return true
        }, NSAccessibilityCustomAction(name: "Geçmişten sil") { [weak self] in self?.delete(); return true }]
        if resolvedCleanLink() != nil {
            actions.append(NSAccessibilityCustomAction(name: "Takipsiz bağlantıyı kopyala") { [weak self] in
                self?.copyCleanLink() ?? false
            })
        }
        return actions
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let item else { return nil }
        let menu = NSMenu()
        menu.addItem(StatusMenuItem(title: "Kopyala", keyEquivalent: "") { [weak self] in self?.copyItem() })
        if resolvedCleanLink() != nil {
            menu.addItem(StatusMenuItem(title: "Takipsiz bağlantıyı kopyala", keyEquivalent: "") { [weak self] in self?.copyCleanLink() })
        }
        menu.addItem(StatusMenuItem(title: item.isPinned ? "Sabitlemeyi kaldır" : "Sabitle", keyEquivalent: "") { [weak self] in self?.togglePin() })
        menu.addItem(StatusMenuItem(title: "Geçmişten sil", keyEquivalent: "") { [weak self] in self?.delete() })
        if let bundleID = item.sourceBundleID, !preferences.clipboardExcludedApps.contains(bundleID) {
            menu.addItem(.separator())
            menu.addItem(StatusMenuItem(title: "\(item.sourceApp ?? bundleID) kopyalarını kaydetme", keyEquivalent: "") { [preferences] in
                preferences.clipboardExcludedApps.append(bundleID)
            })
        }
        return menu
    }
}
