import AppKit
import IslandCore
import ServiceManagement

/// Ayarlar penceresi (macOS 27 Sistem Ayarları düzeninde): pencerenin kenarına kadar uzanan kenar çubuğu, araç çubuğunda
/// sayfa başlığı ve araç çubuğunun altından kayan gruplu kartlar. Malzeme, seçim ve kaydırma kenarı AppKit'indir;
/// eski macOS sürümlerinde aynı düzen o sürümün kendi görünümüyle çizilir.
@MainActor
enum SettingsWindowFactory {
    static let contentSize = NSSize(width: 800, height: 620)

    static func makeWindow(environment: AppEnvironment) -> NSWindow {
        let controller = SettingsSplitController(environment: environment)
        let window = NSWindow(contentViewController: controller)
        window.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
        let toolbar = NSToolbar(identifier: "OpenIslandSettings")
        toolbar.delegate = controller
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.setContentSize(contentSize)
        return window
    }
}

/// Kenar çubuğu ve seçili sayfa. Sayfalar ilk seçilişte kurulur; pencere başlığı sayfanın adıdır (`title` ile bağlı).
@MainActor
final class SettingsSplitController: NSSplitViewController, NSToolbarDelegate {
    struct Page {
        let title: String
        let symbol: String
        let tint: NSColor
        let make: () -> NSView
    }

    static let sidebarWidth: CGFloat = 220
    private let pages: [Page]
    private var built: [Int: NSView] = [:]
    private var current = -1
    private let container = NSView()

    init(environment: AppEnvironment) {
        pages = [
            Page(title: "Ada", symbol: "capsule.fill", tint: .systemIndigo) { SettingsContent.general(environment) },
            Page(title: "Bildirimler", symbol: "bell.badge.fill", tint: .systemRed) { SettingsContent.notifications(environment) },
            Page(title: "Modüller", symbol: "square.grid.2x2.fill", tint: .systemPurple) { SettingsContent.modules(environment.preferences) },
            Page(title: "Kısayollar", symbol: "command", tint: .systemTeal) { SettingsContent.shortcuts(environment) },
            Page(title: "Sistem", symbol: "gearshape.fill", tint: .systemGray) { SettingsContent.system(environment) },
            Page(title: "İzinler", symbol: "hand.raised.fill", tint: .systemBlue) { SettingsContent.permissions(environment) },
        ]
        super.init(nibName: nil, bundle: nil)
        let side = NSViewController()
        side.view = SettingsSidebarView(pages: pages) { [weak self] in self?.show($0) }
        let sidebar = NSSplitViewItem(sidebarWithViewController: side)
        sidebar.minimumThickness = Self.sidebarWidth
        sidebar.maximumThickness = Self.sidebarWidth
        sidebar.canCollapse = false
        addSplitViewItem(sidebar)
        let detail = NSViewController()
        detail.view = container
        addSplitViewItem(NSSplitViewItem(viewController: detail))
        view.frame = CGRect(origin: .zero, size: SettingsWindowFactory.contentSize)
        show(0)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    private func show(_ index: Int) {
        guard index != current, pages.indices.contains(index) else { return }
        current = index
        title = pages[index].title
        let page = built[index] ?? {
            let page = pages[index].make()
            built[index] = page
            container.addSubview(page)
            return page
        }()
        for (key, other) in built { other.isHidden = key != index }
        page.frame = container.bounds
        page.autoresizingMask = [.width, .height]
    }

    // Başlık, kenar çubuğunun değil sayfanın üstünde durur.
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.sidebarTrackingSeparator] }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.sidebarTrackingSeparator] }
}

/// Kenar çubuğu: sayfa listesi, en altta uygulama başlığı.
@MainActor
private final class SettingsSidebarView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private let pages: [SettingsSplitController.Page]
    private let onSelect: (Int) -> Void
    private let header = SettingsSidebarHeader()
    private let scroll = NSScrollView()
    private let table = SettingsSidebarTable()

    init(pages: [SettingsSplitController.Page], onSelect: @escaping (Int) -> Void) {
        self.pages = pages
        self.onSelect = onSelect
        super.init(frame: .zero)
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("page")))
        table.headerView = nil
        table.style = .sourceList
        table.rowHeight = 32
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.focusRingType = .none
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel("Ayarlar bölümleri")
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        [scroll, header].forEach(addSubview)
        table.reloadData()
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    func numberOfRows(in tableView: NSTableView) -> Int { pages.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let page = pages[row]
        return SettingsSidebarCell(title: page.title, symbol: page.symbol, tint: page.tint)
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        table.enumerateAvailableRowViews { view, row in
            (view.view(atColumn: 0) as? SettingsSidebarCell)?.setSelected(row == table.selectedRow)
        }
        if table.selectedRow >= 0 { onSelect(table.selectedRow) }
    }

    func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
        (rowView.view(atColumn: 0) as? SettingsSidebarCell)?.setSelected(row == tableView.selectedRow)
    }

    override func layout() {
        super.layout()
        header.frame = CGRect(x: 0, y: 12, width: bounds.width, height: 52)
        scroll.frame = CGRect(x: 0, y: header.frame.maxY, width: bounds.width, height: bounds.height - header.frame.maxY)
    }
}

/// Kenar çubuğu başlığı: uygulama simgesi, adı ve sürümü.
@MainActor
private final class SettingsSidebarHeader: FlippedView {
    private let icon = NSImageView()
    private let name = TextLabel("OpenIsland", font: .systemFont(ofSize: 13, weight: .semibold), color: .labelColor)
    private let version: TextLabel

    override init(frame: NSRect) {
        let value = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        version = TextLabel(value.isEmpty ? "Ayarlar" : "Sürüm \(value)", font: .systemFont(ofSize: 11), color: .secondaryLabelColor)
        super.init(frame: frame)
        icon.image = NSApp.applicationIconImage
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.setAccessibilityElement(false)
        [icon, name, version].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    override func layout() {
        super.layout()
        icon.frame = CGRect(x: 14, y: 4, width: 44, height: 44)
        let x: CGFloat = 14 + 44 + 8
        name.frame = CGRect(x: x, y: 9, width: min(pixelCeil(name.exactWidth), bounds.width - x - 8), height: 16)
        version.frame = CGRect(x: x, y: 27, width: min(pixelCeil(version.exactWidth), bounds.width - x - 8), height: 14)
    }
}

/// Kaynak listesi: klavyeyle (oklar) ve VoiceOver ile gezilir.
private final class SettingsSidebarTable: NSTableView {
    override var acceptsFirstResponder: Bool { true }
}

/// Kenar çubuğu satırı: renkli simge kutucuğu + sayfa adı.
@MainActor
private final class SettingsSidebarCell: NSTableCellView {
    private let tile: SettingsIconTile
    private let label: NSTextField

    init(title: String, symbol: String, tint: NSColor) {
        tile = SettingsIconTile(symbol: symbol, tint: tint)
        label = NSTextField(labelWithString: title)
        super.init(frame: .zero)
        label.font = .systemFont(ofSize: 13)
        label.lineBreakMode = .byTruncatingTail
        textField = label
        [tile, label].forEach(addSubview)
        setAccessibilityLabel(title)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    /// macOS 27: seçili sayfa yarı kalın yazılır.
    func setSelected(_ selected: Bool) { label.font = .systemFont(ofSize: 13, weight: selected ? .semibold : .regular) }

    override func layout() {
        super.layout()
        tile.frame = CGRect(x: 6, y: (bounds.height - SettingsIconTile.size) / 2, width: SettingsIconTile.size, height: SettingsIconTile.size)
        let h = label.fittingSize.height
        label.frame = CGRect(x: 6 + SettingsIconTile.size + 10, y: (bounds.height - h) / 2, width: bounds.width - 46, height: h)
    }
}

/// Sayfaların içeriği. Metinler ve ayar anahtarları önceki form ile aynı; ayarlar ilgili sayfalara bölündü.
@MainActor
enum SettingsContent {
    private static func toggle(_ p: Preferences, _ title: String, _ keyPath: ReferenceWritableKeyPath<Preferences, Bool>,
                               symbol: String, tint: NSColor, detail: String? = nil, enabled: (() -> Bool)? = nil) -> SettingsToggleRow {
        SettingsToggleRow(title, symbol: symbol, tint: tint, detail: detail,
                          get: { p[keyPath: keyPath] }, set: { p[keyPath: keyPath] = $0 }, enabled: enabled)
    }

    /// Ada: önizleme, görünüm, hareket ve ekranlar.
    static func general(_ environment: AppEnvironment) -> NSView {
        let p = environment.preferences
        let notch = environment.screens.screens.first { $0.isBuiltIn && $0.hasNotch }?.notchRect?.size
        let preview = IslandPreviewView(preferences: p, notchSize: notch ?? IslandPreviewView.typicalNotch)
        func segmented<T: Equatable>(_ title: String, symbol: String, tint: NSColor, _ cases: [T], titles: (T) -> String,
                                     _ keyPath: ReferenceWritableKeyPath<Preferences, T>) -> SettingsSegmentedRow {
            SettingsSegmentedRow(title, symbol: symbol, tint: tint, items: cases.map(titles),
                                 get: { cases.firstIndex(of: p[keyPath: keyPath]) ?? -1 },
                                 set: { if cases.indices.contains($0) { p[keyPath: keyPath] = cases[$0] } })
        }
        func popup<T: Equatable>(_ title: String, symbol: String, tint: NSColor, _ cases: [T], titles: (T) -> String,
                                 _ keyPath: ReferenceWritableKeyPath<Preferences, T>) -> SettingsPopUpRow {
            SettingsPopUpRow(title, symbol: symbol, tint: tint, items: cases.map(titles),
                             get: { cases.firstIndex(of: p[keyPath: keyPath]) ?? -1 },
                             set: { if cases.indices.contains($0) { p[keyPath: keyPath] = cases[$0] } })
        }
        let sizes: [ExpandedSurfaceSize] = [.compact, .standard]
        let sections = [
            SettingsSection(rows: [SettingsViewRow(preview, fullBleed: true) { preview.preferredHeight }],
                            footer: "Önizleme: üzerine gel veya tıkla; seçili hareket stiliyle açılır."),
            SettingsSection(header: "Görünüm", rows: [
                segmented("Açık ada boyutu", symbol: "arrow.up.left.and.arrow.down.right", tint: .systemTeal, sizes,
                          titles: { $0 == .compact ? "Kompakt" : "Standart" }, \.expandedSurfaceSize),
                segmented("Kapalıyken ilerleme", symbol: "light.min", tint: .systemOrange, [false, true],
                          titles: { $0 ? "Çentik ışığı" : "Kanatlar" }, \.notchLight),
            ], footer: "Kompakt görünüm çevredeki boşluğu azaltır; sekmeler ve içerikler aynı boyutta kalır. Kanatlar iki yanda simge ve süre açar; ada kapanırken albüm kapağı kanada taşınır. Çentik ışığı odağı, toplantıyı, indirmeyi ve şarkıyı çentiğin çevresindeki ince çizgide gösterir. Çentiksiz ekranlarda hep kanatlar kullanılır."),
            SettingsSection(header: "Hareket ve his", rows: [
                segmented("Üzerine gelince aç", symbol: "cursorarrow.rays", tint: .systemBlue, HoverPreset.allCases, titles: \.title, \.hoverPreset),
                segmented("Hareket", symbol: "wind", tint: .systemCyan, MotionStyle.allCases, titles: \.title, \.motionStyle),
                toggle(p, "Dokunsal geri bildirim (Force Touch trackpad)", \.hapticsEnabled, symbol: "hand.tap.fill", tint: .systemPink),
                toggle(p, "Düşük Güç Modu'nda pil tasarrufu", \.energySaving, symbol: "leaf.fill", tint: .systemGreen),
                toggle(p, "Müzik nabzı albüm renginde", \.albumColoredPulse, symbol: "waveform", tint: .systemOrange),
            ], footer: "Hızlı: 60 ms bekleme. Canlı: hızlı açılır (~0,22 sn) ve kapanır (~0,18 sn). Sakin: yumuşak ve yavaş. Sistemdeki \"Hareketi Azalt\" ayarı açıksa hareket her zaman azaltılmış olur. Pil tasarrufu: Düşük Güç Modu açıkken veya Mac ısındığında müzik nabzı sabitlenir ve hareket kısalır; seçtiğin Hareket ayarı değişmez."),
            SettingsSection(header: "Ekranlar", rows: [
                popup("Gösterilecek ekran", symbol: "display", tint: .systemBlue, DisplayTarget.allCases, titles: \.title, \.displayTarget),
                popup("Tam ekranda", symbol: "rectangle.inset.filled", tint: .systemIndigo, FullscreenBehavior.allCases, titles: \.title, \.fullscreenBehavior),
            ], dynamicFooter: { p.fullscreenBehavior.summary + " Çentiksiz ekranlarda ada, menü çubuğunun altında yüzen bir kapsüldür." }),
        ]
        return SettingsFormView(title: "Ada", subtitle: "Çentikteki adanın görünümü, hareketi ve hangi ekranda görüneceği.", sections: sections)
    }

    /// Bildirimler: adanın kısa süre gösterdiği olaylar.
    static func notifications(_ environment: AppEnvironment) -> NSView {
        let p = environment.preferences
        let calendar = environment.calendar
        return SettingsFormView(title: "Bildirimler", subtitle: "Ada, kısa süreli olayları çentikte gösterir. Görmek istediklerini seç.", sections: [
            SettingsSection(header: "Geçici bildirimler", rows: [
                toggle(p, "Ağ bağlantısı kesildi / geri geldi", \.networkNotices, symbol: "wifi", tint: .systemBlue),
                toggle(p, "Harici ekran ve ekran düzeni değişikliği", \.displayNotices, symbol: "display.2", tint: .systemTeal),
                toggle(p, "Pil ve şarj (adaptör, %20, %10, %100)", \.batteryNotices, symbol: "battery.100percent.bolt", tint: .systemGreen),
                toggle(p, "Ses aygıtı bağlandı / ayrıldı (AirPods, kulaklık)", \.audioDeviceNotices, symbol: "headphones", tint: .systemPurple),
                toggle(p, "Parça değişimi", \.trackChangeNotices, symbol: "music.note", tint: .systemPink),
                toggle(p, "Kilit açıldı", \.unlockNotices, symbol: "lock.open.fill", tint: .systemGray),
            ]),
            SettingsSection(header: "Toplantılar", rows: [
                toggle(p, "Toplantı hatırlatması", \.meetingReminders, symbol: "calendar", tint: .systemRed),
                SettingsPopUpRow("Ne kadar önce", symbol: "clock.fill", tint: .systemOrange,
                                 items: MeetingRules.leadMinutes.map { "\($0) dakika" },
                                 get: { MeetingRules.leadMinutes.firstIndex(of: p.meetingLeadMinutes) ?? -1 },
                                 set: { if MeetingRules.leadMinutes.indices.contains($0) { p.meetingLeadMinutes = MeetingRules.leadMinutes[$0] } }),
                SettingsMenuRow("Takvimler", symbol: "checklist", tint: .systemBlue, summary: {
                    let all = calendar.calendars
                    guard calendar.hasAccess, !all.isEmpty else { return nil }
                    let shown = all.filter { !p.hiddenCalendars.contains($0.id) }.count
                    return shown == all.count ? "Tümü" : "\(shown) / \(all.count)"
                }, unavailable: "Takvim izni verilince seçilebilir", menu: { calendarMenu(calendar, p) }),
            ], footer: "Bağlantısı olan toplantıda bildirimdeki \"Katıl\" düğmesi görüşmeyi açar, \"Sonra\" 1 dakika kala yeniden hatırlatır. Gizlenen takvimler Nook'ta da görünmez."),
        ])
    }

    private static func calendarMenu(_ calendar: CalendarService, _ p: Preferences) -> NSMenu {
        let menu = NSMenu()
        for info in calendar.calendars {
            let hidden = p.hiddenCalendars.contains(info.id)
            let item = StatusMenuItem(title: info.title, keyEquivalent: "") {
                if hidden { p.hiddenCalendars.removeAll { $0 == info.id } } else { p.hiddenCalendars.append(info.id) }
            }
            item.state = hidden ? .off : .on
            if let color = info.color {
                item.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: 8, weight: .regular).applying(.init(paletteColors: [color])))
            }
            menu.addItem(item)
        }
        return menu
    }

    /// Kısayollar: adayı aç/kapat ve sekmeleri doğrudan açan bileşimler.
    static func shortcuts(_ environment: AppEnvironment) -> NSView {
        let p = environment.preferences
        let hotKey = environment.hotKey
        func row(_ action: ShortcutAction, _ title: String, symbol: String, tint: NSColor) -> SettingsShortcutRow {
            SettingsShortcutRow(title, symbol: symbol, tint: tint, get: { p.shortcuts[action] },
                                set: { p.setShortcut($0, for: action) },
                                problem: { p.globalHotKey ? hotKey.problems[action].map(shortcutProblem) : nil },
                                enabled: { p.globalHotKey }, recording: { hotKey.setSuspended($0) })
        }
        return SettingsFormView(title: "Kısayollar", subtitle: "Adayı ve sekmeleri her uygulamadan klavyeyle aç.", sections: [
            SettingsSection(rows: [
                toggle(p, "Klavye kısayolları", \.globalHotKey, symbol: "keyboard", tint: .systemGray),
                row(.toggle, "Adayı aç / kapat", symbol: "capsule.fill", tint: .systemIndigo),
            ], footer: "Değiştirmek için kutuya tıkla ve yeni tuşlara bas. Esc vazgeçer, ⌫ kısayolu siler."),
            SettingsSection(header: "Sekmeler", rows: IslandLayoutEngine.TabStrip.order.map {
                row(.tab($0), $0.title, symbol: $0.stripSymbolName, tint: .systemTeal)
            }, footer: "Sekme zaten açıksa aynı kısayol adayı kapatır. Kapalı modülün kısayolu çalışmaz."),
        ])
    }

    private static func shortcutProblem(_ problem: HotKeyService.Problem) -> String {
        switch problem {
        case .duplicate(.toggle): "\"Adayı aç / kapat\" ile aynı; çalışmıyor."
        case .duplicate(.tab(let tab)): "\"\(tab.title)\" ile aynı; çalışmıyor."
        case .system: "macOS da bu kısayolu kullanıyor; ikisi birden çalışabilir."
        case .unavailable: "Başka bir uygulama kullanıyor; çalışmıyor."
        }
    }

    /// Sistem: Dock, pencere kapatma, başlangıç, güncelleme ve demo modu.
    static func system(_ environment: AppEnvironment) -> NSView {
        let p = environment.preferences
        p.refreshLaunchAtLogin()
        let form = SettingsFormView(title: "Sistem", subtitle: "Ekran, ses, pencereler, başlangıç ve güncelleme ayarları.", sections: [
            SettingsSection(header: "Ekran ve sistem sesi", rows: [
                toggle(p, "Dock'ta pencere önizlemeleri", \.dockWindowPreviews, symbol: "dock.rectangle", tint: .systemBlue,
                       detail: "Dock simgesinin üzerinde durduğunda her görünür pencere kartı için tek kare alır. Erişilebilirlik ve ekran izni gerekir."),
                toggle(p, "Uygulama sesini yönlendir", \.systemAudioCaptureEnabled, symbol: "waveform", tint: .systemPurple,
                       detail: "Mikserde seçtiğin uygulamanın sesini işler. macOS bunu sistem sesi kaydı olarak gösterir. Spotify ve Müzik ses düzeyi için gerekmez.",
                       enabled: { environment.audioMixer.supportsApplicationMixer }),
            ]),
            SettingsSection(header: "Pencereler", rows: [
                toggle(p, "Son pencereyi kırmızı düğmeden kapatınca uygulamadan çık", \.quitOnLastWindowClose, symbol: "xmark.circle.fill", tint: .systemRed,
                       detail: "Erişilebilirlik izni gerekir. Diğer açık pencereler ve kaydetme uyarıları korunur; Finder kapanmaz."),
            ]),
            SettingsSection(header: "Başlatma", rows: [
                SettingsToggleRow("Oturum açılışında başlat", symbol: "power", tint: .systemGreen, get: { p.launchAtLogin },
                                  set: { p.launchAtLogin = $0 }, enabled: { AppPaths.isRunningAsBundle }),
                SettingsToggleRow("Oturumda erken başlat", symbol: "bolt", tint: .systemGreen,
                                  detail: "Diğer pencerelerin geri yüklenmesini beklemeden açılmayı dener. Tek seferlik bir macOS arka plan öğesi kullanır.",
                                  get: { p.earlyLoginRegistered }, set: { p.selectEarlyLogin($0) },
                                  enabled: { EarlyLogin.bundled != nil && p.launchAtLogin }),
                SettingsButtonRow("Oturum Açma Öğeleri’nde Onayla", visible: { p.loginApprovalNeeded || p.launchAtLoginStatus == .requiresApproval }) {
                    SMAppService.openSystemSettingsLoginItems()
                },
                SettingsButtonRow("Erken başlatmaya geçişi tamamla", visible: {
                    p.earlyLoginRegistered && p.standardLoginRegistered && !p.loginApprovalNeeded
                }) { p.selectEarlyLogin(true) },
                SettingsCaptionRow { p.launchAtLoginError },
                toggle(p, "Demo modu (ekran kaydı ve sunum)", \.demoMode, symbol: "play.rectangle.fill", tint: .systemPurple),
            ], dynamicFooter: { "Demo modunda ada kendiliğinden kapanmaz, duraklatılan müzik kanatta kalır ve tam ekranda da görünür. Adayı kapatmak için ona sağ tıkla\(p.globalHotKey ? p.shortcuts[.toggle].map { " veya " + $0.displayText + " kısayolunu kullan" } ?? "" : ""); demo modu da aynı menüden açılıp kapanır. Saklanmaz: uygulama yeniden açılınca kapalı başlar." }),
            SettingsSection(header: "Güncelleme", rows: [
                SettingsToggleRow("Yeni sürümü günde bir kez denetle", symbol: "arrow.triangle.2.circlepath", tint: .systemBlue,
                                  detail: "Açılışta ve uyanmada GitHub'daki sürüm sayfasına bakar. Kendiliğinden indirme ya da kurma yapmaz.",
                                  get: { p.checksForUpdates }, set: {
                                      p.checksForUpdates = $0
                                      environment.updates.checkIfDue(enabled: $0)
                                  }),
                SettingsStatusRow(symbol: "shippingbox.fill", tint: .systemGray, source: { updateContent(environment.updates) }) {
                    if case .available = environment.updates.state { environment.updates.openRelease() } else { environment.updates.checkNow() }
                },
            ]),
        ])
        SettingsActivation.observe(form) { p.refreshLaunchAtLogin() }
        return form
    }

    static func modules(_ p: Preferences) -> NSView {
        let layouts = NookLayout.allCases
        return SettingsFormView(title: "Modüller", subtitle: "Açık adanın sekmeleri ve sistem entegrasyonları.", sections: [
            SettingsSection(rows: [
                SettingsSegmentedRow("Nook düzeni", symbol: "square.split.2x1.fill", tint: .systemIndigo, items: layouts.map(\.title),
                                     get: { layouts.firstIndex(of: p.nookLayout) ?? -1 },
                                     set: { if layouts.indices.contains($0) { p.nookLayout = layouts[$0] } }),
            ], dynamicFooter: { p.nookLayout.summary }),
            SettingsSection(header: "Sekmeler", rows: [
                toggle(p, "Pano geçmişi ve bağlantıdan indirme", \.clipboardHistoryEnabled, symbol: "doc.on.clipboard.fill", tint: .systemOrange),
                toggle(p, "Odak: zamanlayıcı, takvim, anımsatıcılar", \.focusModule, symbol: "timer", tint: .systemRed),
                toggle(p, "Notlar ve uygulama kısayolları", \.notesModule, symbol: "note.text", tint: .systemYellow),
                toggle(p, "Ayna (kamera önizlemesi)", \.mirrorModule, symbol: "camera.fill", tint: .systemGray),
                toggle(p, "Sistem: CPU, GPU, bellek, sıcaklık, parlaklık", \.systemModule, symbol: "cpu.fill", tint: .systemGreen),
            ], footer: "Kapalı modülün sekmesi gösterilmez ve arka planda hiçbir şey çalıştırmaz. Nook, Medya ve Raf her zaman açıktır."),
            SettingsSection(header: "Pano geçmişi", rows: [
                SettingsPopUpRow("Kopyaları sakla", symbol: "clock.arrow.circlepath", tint: .systemOrange,
                                 items: ClipboardRetention.allCases.map(\.title),
                                 get: { ClipboardRetention.allCases.firstIndex(of: p.clipboardRetention) ?? -1 },
                                 set: { if ClipboardRetention.allCases.indices.contains($0) { p.clipboardRetention = ClipboardRetention.allCases[$0] } }),
                SettingsMenuRow("Kaydedilmeyen uygulamalar", symbol: "eye.slash.fill", tint: .systemGray, summary: {
                    p.clipboardExcludedApps.isEmpty ? "Yok" : "\(p.clipboardExcludedApps.count) uygulama"
                }, menu: { excludedAppsMenu(p) }),
            ], footer: "En son 40 kopya tutulur; sabitlenenler sayıya ve süreye girmez. Görseller tam boyutuyla saklanır. Kayıtlar yalnız bu Mac'te, yalnız senin hesabının okuyabildiği dosyalardadır; şifrelenmez. Parola yöneticilerinin gizli işaretlediği kopyalar hiç kaydedilmez."),
            SettingsSection(header: "Sistem entegrasyonu", rows: [
                toggle(p, "Sıcaklık, parlaklık ve klavye ışığı", \.systemPrivateSensors, symbol: "thermometer.medium", tint: .systemOrange),
                toggle(p, "Trackpad jestleri (yatay: parça, dikey: ses)", \.gesturesEnabled, symbol: "hand.draw.fill", tint: .systemBlue),
                toggle(p, "Medya jestini ters çevir (sağa kaydır: sonraki parça)", \.reversesMediaSwipe, symbol: "arrow.left.arrow.right",
                       tint: .systemBlue, enabled: { p.gesturesEnabled }),
                toggle(p, "İndirme / aktarım canlı etkinliği", \.transferActivity, symbol: "arrow.down.circle.fill", tint: .systemTeal),
                toggle(p, "Pomodoro canlı etkinliği (kalan dakika)", \.timerActivity, symbol: "timer", tint: .systemRed),
            ]),
        ])
    }

    private static func excludedAppsMenu(_ p: Preferences) -> NSMenu {
        let menu = NSMenu()
        func icon(_ url: URL?) -> NSImage? {
            guard let url else { return nil }
            let image = NSWorkspace.shared.icon(forFile: url.path)
            image.size = NSSize(width: 16, height: 16)
            return image
        }
        for id in p.clipboardExcludedApps {
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
            let item = StatusMenuItem(title: url.map { FileManager.default.displayName(atPath: $0.path) } ?? id, keyEquivalent: "") {
                p.clipboardExcludedApps.removeAll { $0 == id }
            }
            item.state = .on
            item.image = icon(url)
            item.toolTip = "Tıkla: yeniden kaydet"
            menu.addItem(item)
        }
        if menu.numberOfItems > 0 { menu.addItem(.separator()) }
        menu.addItem(.sectionHeader(title: "Açık uygulamalardan ekle"))
        let own = Bundle.main.bundleIdentifier
        let running = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.bundleIdentifier != nil && $0.bundleIdentifier != own
                && !p.clipboardExcludedApps.contains($0.bundleIdentifier!)
        }.sorted { ($0.localizedName ?? "").localizedStandardCompare($1.localizedName ?? "") == .orderedAscending }
        for app in running {
            guard let id = app.bundleIdentifier else { continue }
            let item = StatusMenuItem(title: app.localizedName ?? id, keyEquivalent: "") {
                if !p.clipboardExcludedApps.contains(id) { p.clipboardExcludedApps.append(id) }
            }
            item.image = icon(app.bundleURL)
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(StatusMenuItem(title: "Uygulama seç…", keyEquivalent: "") {
            let panel = NSOpenPanel()
            panel.directoryURL = URL(fileURLWithPath: "/Applications")
            panel.allowedContentTypes = [.application]
            panel.prompt = "Ekle"
            guard panel.runModal() == .OK, let id = panel.url.flatMap(Bundle.init(url:))?.bundleIdentifier,
                  !p.clipboardExcludedApps.contains(id) else { return }
            p.clipboardExcludedApps.append(id)
        })
        return menu
    }

    /// İzinler: durumlar yalnız bu sekme açılınca ve uygulama yeniden etkinleşince okunur (SwiftUI ile aynı).
    static func permissions(_ environment: AppEnvironment) -> NSView {
        let permissions = environment.permissions
        let rows = PermissionsCenter.Kind.allCases.map { kind in
            SettingsStatusRow(symbol: permissionIcon(kind).0, tint: permissionIcon(kind).1, source: {
                let entry = permissions.entries.first { $0.kind == kind }!
                return SettingsStatusRow.Content(title: entry.title, detail: entry.reason, status: entry.state.label,
                                                 symbol: permissionSymbol(entry.state), positive: entry.state == .granted,
                                                 action: permissionAction(entry), waiting: entry.isRequesting)
            }, perform: { permissions.resolve(kind, reminders: environment.reminders, calendar: environment.calendar) })
        }
        let space = SettingsStatusRow(symbol: "rectangle.3.group.fill", tint: .systemIndigo,
                                      source: { spaceContent(SpacePresentationController.shared.status) })
        let form = SettingsFormView(title: "İzinler", subtitle: "OpenIsland'in kullandığı izinler ve ada penceresinin durumu.", sections: [
            SettingsSection(rows: rows, footer: "Hiçbir izin zorunlu değildir. İzin verilmeyen özellik sessizce geriler; uygulamanın geri kalanı etkilenmez."),
            SettingsSection(header: "Ada penceresi", rows: [space]),
        ])
        permissions.refresh()
        SettingsActivation.observe(form) { permissions.refresh() }
        return form
    }

    private static func permissionIcon(_ kind: PermissionsCenter.Kind) -> (String, NSColor) {
        switch kind {
        case .accessibility: ("accessibility", .systemBlue)
        case .screenCapture: ("rectangle.dashed.badge.record", .systemPurple)
        case .camera: ("camera.fill", .systemGray)
        case .calendar: ("calendar", .systemRed)
        case .reminders: ("checklist", .systemOrange)
        case .spotify: ("music.note", .systemGreen)
        case .music: ("music.note.list", .systemPink)
        case .clipboard: ("doc.on.clipboard.fill", .systemOrange)
        case .notifications: ("bell.badge.fill", .systemRed)
        }
    }

    private static func permissionSymbol(_ state: PermissionsCenter.State) -> String {
        switch state {
        case .granted: "checkmark.circle.fill"
        case .notGranted: "xmark.circle"
        case .askOnUse: "questionmark.circle"
        case .unsupported, .featureOff: "minus.circle"
        case .unavailable: "exclamationmark.circle"
        }
    }

    private static func permissionAction(_ entry: PermissionsCenter.Entry) -> String? {
        switch entry.state {
        case .granted, .unsupported, .featureOff: nil
        case .askOnUse: entry.kind == .clipboard ? "Ayarlar" : "İzin İste"
        case .notGranted: "Ayarları Aç"
        case .unavailable: "Yeniden Dene"
        }
    }

    private static func updateContent(_ updates: UpdateChecker) -> SettingsStatusRow.Content {
        let detail: String, status: String, symbol: String, action: String
        switch updates.state {
        case .idle: (detail, status, symbol, action) = ("Henüz denetlenmedi.", "", "minus.circle", "Şimdi denetle")
        case .checking: (detail, status, symbol, action) = ("GitHub'a bakılıyor.", "Denetleniyor", "clock", "Şimdi denetle")
        case .upToDate: (detail, status, symbol, action) = ("Daha yeni bir sürüm yayımlanmamış.", "Güncel", "checkmark.circle.fill", "Yeniden denetle")
        case .available(let release):
            (detail, status, symbol, action) = ("\(release.version) sürümü yayımlandı.", "Yeni sürüm", "arrow.down.circle.fill", "Sayfasını aç")
        case .failed:
            (detail, status, symbol, action) = ("GitHub'a ulaşılamadı. İnternet bağlantısını denetle.", "Ulaşılamadı", "exclamationmark.circle", "Yeniden dene")
        }
        return SettingsStatusRow.Content(title: "OpenIsland \(updates.currentVersion)", detail: detail, status: status, symbol: symbol,
                                         positive: updates.state == .upToDate, action: action, waiting: false)
    }

    private static func spaceContent(_ status: SpacePresentationStatus) -> SettingsStatusRow.Content {
        var behavior: SpaceBehavior?
        var provider: SpaceProviderKind?
        if case .settled(let p, let b) = status { provider = p; behavior = b }
        let title: String, symbol: String
        switch behavior {
        case nil: (title, symbol) = ("Denetleniyor", "clock")
        case .pinned: (title, symbol) = ("Ada sabit", "checkmark.circle.fill")
        case .unverified: (title, symbol) = ("Doğrulanamadı", "questionmark.circle")
        case .slides: (title, symbol) = ("Yedek mod", "exclamationmark.circle")
        case .hidden: (title, symbol) = ("Ada görünmüyor", "xmark.octagon")
        }
        let method: String = switch provider {
        case .privateSpace: "ayrı WindowServer Space'i"
        case .publicStationary: "yalnızca public AppKit"
        case .safeFallback: "güvenli yedek"
        case nil: ""
        }
        let detail: String = switch behavior {
        case nil: "Ada penceresinin davranışı doğrulanıyor."
        case .pinned: "Dört parmakla kaydırmada, tam ekrana giriş ve çıkışta ve Mission Control'de ada yerinde kalır (\(method))."
        case .unverified: "Ada görünür; bu macOS sürümünde sabit kaldığı doğrulanamıyor (\(method))."
        case .slides: "Ada görünür ama Space değişirken kayabilir (\(method)). Uyanma, kilit açma veya ekran değişiminde yeniden denenir."
        case .hidden: "Ada bir ekranda görünmüyor; uyanma, kilit açma veya ekran değişiminde yeniden denenir."
        }
        return SettingsStatusRow.Content(title: "Space geçişleri", detail: detail, status: title, symbol: symbol,
                                         positive: behavior == .pinned, action: nil, waiting: false)
    }
}

/// SwiftUI `.onReceive(NSApplication.didBecomeActiveNotification)`: görünüm yaşadıkça uygulama etkinleşince çalışır.
@MainActor
enum SettingsActivation {
    static func observe(_ owner: NSView, _ action: @escaping @MainActor () -> Void) {
        let token = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { action() }
        }
        objc_setAssociatedObject(owner, &key, SettingsObserverToken(token), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    private static var key: UInt8 = 0
}

private final class SettingsObserverToken {
    let token: NSObjectProtocol
    init(_ token: NSObjectProtocol) { self.token = token }
    deinit { NotificationCenter.default.removeObserver(token) }
}
