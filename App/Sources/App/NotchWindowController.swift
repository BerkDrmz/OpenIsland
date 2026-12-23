import AppKit
import IslandCore

// AppKit deneyi: ana uygulamanın `NotchWindowController`'ının aynısı; tek fark, içerik olarak SwiftUI
// `IslandRootView` yerine AppKit `IslandCanvasView` takılması. Girdi yönlendirme, sensör ve Space davranışı ortak.

/// Bir ekran için görsel panel + girdi sensörü + view model üçlüsünü yönetir.
///
/// **Neden iki pencere?** Önceki sürümde tek pencere hover'da büyüyüp yay durunca küçülüyordu.
/// WindowServer yeni çerçeveyi anında uygularken SwiftUI içeriği bir kare sonra yeniden yerleştiği için
/// o karede ada yeni sol kenara göre çiziliyor ve sağa zıplayıp geri geliyordu. Şimdi:
///
/// - **Görsel panel** sabit bir tuvaldir; ekran değişimi dışında **hiç** `setFrame` almaz. Tüm morph
///   Core Animation'dadır ve ada, çift genişlikli tuvalin tam ortasında (= çentik merkezi) çizilir.
/// - **Sensör** görünmez ve yalnızca dinlenmedeki ada kadardır; boyutu değişse bile ekranda titreme
///   yaratacak bir çizim yoktur.
///
/// Girdi yönlendirmesi:
/// | Durum | Sensör | Görsel panel |
/// |---|---|---|
/// | Dinlenme (idle/compact, HUD/bildirim dahil) | fareyi alır | fareyi geçirir |
/// | Yükseltilmiş, imleç içeride veya sürükleme sürüyor | geçirir | alır (hover çıkışı tracking area ile) |
/// | Yükseltilmiş, imleç dışarıda (tolerans / pin / kilit / demo) | açık adanın hover alanını kaplar, yeniden girişi yakalar | geçirir; yalnızca dış tıklama için global `mouseDown` |
///
/// Son satırda sistem geneli fare hareketi izlenmez: sabitlenmiş adada imleç başka yerde gezinirken uygulama
/// uyanmaz (önceki global `mouseMoved` izleyicisi 60 Hz harekette sürekli %1,2–1,5 CPU harcıyordu).
@MainActor
final class NotchWindowController {
    private(set) var screen: NotchScreen
    let model: IslandViewModel
    let panel = NotchPanel()
    let sensor = NotchSensorPanel()
    let canvas: IslandCanvasView
    /// Ada genişlediğinde (ör. pano geçmişini tazelemek için).
    var onExpanded: (() -> Void)?

    private let shelf: ShelfStore
    private let preferences: Preferences
    private let container: IslandContainerView
    private let contextMenu: IslandContextMenu
    private var targetLayout: IslandLayout
    private var isPointerInside = false
    /// Yalnızca "yükseltilmiş + imleç dışarıda" iken: dış tıklama izleyicileri (global + yerel `leftMouseDown`).
    private var outsideClickMonitors: [Any] = []
    /// "Her zaman gizle" + tam ekran: ada hover/tıklama ile açılmaz (sensör kapalı).
    private var interactionBlocked = false
    private var managedDropReceiver: ManagedDropReceiver?

    init(screen: NotchScreen, environment: AppEnvironment) {
        self.screen = screen
        shelf = environment.shelf
        preferences = environment.preferences
        let model = IslandViewModel(metrics: Self.metrics(for: screen, preferences: environment.preferences),
                                    configuration: environment.preferences.islandConfiguration)
        model.hapticsEnabled = environment.preferences.hapticsEnabled
        model.motionStyle = environment.preferences.motionStyle
        self.model = model
        targetLayout = model.layout
        let contextMenu = IslandContextMenu(model: model, environment: environment)
        self.contextMenu = contextMenu
        let canvas = IslandCanvasView(model: model, environment: environment)
        self.canvas = canvas
        canvas.fallbackMenu = { contextMenu.make() }
        container = IslandContainerView(content: canvas)

        panel.contentView = container
        panel.onEscape = { [weak model] in model?.send(.escapePressed) }
        container.onPointerEntered = { [weak self] in FrameDriver.note("pointer enter: panel"); self?.pointerDidEnter() }
        container.onPointerExited = { [weak self] in
            if let self, FrameDriver.isLogging {
                let m = NSEvent.mouseLocation
                let top = NSWindow.windowNumber(at: m, belowWindowWithWindowNumber: 0)
                let owner = NSApp.windows.first { $0.windowNumber == top }
                FrameDriver.note("pointer exit: panel mouse=\(m) hit=\(self.activeHitRect) panel=\(self.panel.frame) "
                    + "panelIgnores=\(self.panel.ignoresMouseEvents) sensor=\(self.sensor.frame) sensorIgnores=\(self.sensor.ignoresMouseEvents) "
                    + "top=\(top) panelNo=\(self.panel.windowNumber) sensorNo=\(self.sensor.windowNumber) topOwner=\(owner.map { String(describing: type(of: $0)) } ?? "başka uygulama")")
            }
            self?.pointerDidExit()
        }
        container.onReleaseRectEntered = { [weak self] in
            guard let self, self.retainedHitRect != nil else { return }
            self.retainedHitRect = nil
            self.refreshTrackingArea()
        }
        wireSensor()
        contextMenu.onClose = { [weak self] in self?.reconcilePointerExit() }
        model.onPhaseChange = { [weak self] old, new in self?.phaseDidChange(from: old, to: new) }
        model.onLayoutChange = { [weak self] layout in self?.layoutDidChange(to: layout) }
        model.onTabChange = { [weak self] in self?.scheduleKeyViewLoopRefresh() }

        placeWindows()
        panel.orderFrontRegardless()
        sensor.accessibilityTarget = panel // erişilebilirlik isabetleri görsel adaya
        sensor.orderFrontRegardless()
        SpacePresentationController.shared.attach([panel, sensor])
        wireManagedDropReceiver()
        updateInputRouting()

        if let diagnostics = IslandDiagnostics.shared {
            model.onRenderedFrame = { [weak self] rect in
                guard let self else { return }
                // Hosting view çevrilmiş (sol-üst) koordinat kullanır; ekran koordinatına çevir.
                let frame = self.panel.frame
                diagnostics.recordRendered(CGRect(x: frame.minX + rect.minX, y: frame.maxY - rect.maxY,
                                                  width: rect.width, height: rect.height))
            }
        }
    }

    func update(screen: NotchScreen) {
        self.screen = screen
        var metrics = Self.metrics(for: screen, preferences: preferences)
        metrics.content = model.metrics.content
        model.metrics = metrics
        targetLayout = model.layout
        placeWindows()
        // Ekran eklendi/çıkarıldı, çözünürlük değişti veya uyanıldı: birincil sağlayıcıyla yeniden kurulup doğrulanır.
        SpacePresentationController.shared.attach([panel, sensor])
        updateInputRouting()
    }

    /// Preferences do not change Space membership. Only changed geometry updates the canvas/tracking area.
    func applyPreferences() {
        var metrics = Self.metrics(for: screen, preferences: preferences)
        metrics.content = model.metrics.content
        guard metrics != model.metrics else { return }
        model.metrics = metrics
        targetLayout = model.layout
        placeWindows()
        updateInputRouting()
    }

    /// Ekran ölçüleri ve içerik düzeni: ayarlar mevcut Space bağlantısı korunarak uygulanır.
    private static func metrics(for screen: NotchScreen, preferences: Preferences) -> NotchMetrics {
        var metrics = screen.metrics
        metrics.nookWidgetCount = preferences.nookLayout.widgetCount
        metrics.expandedSurfaceSize = preferences.expandedSurfaceSize
        metrics.tabStripHeight = IslandLayoutEngine.TabStrip.totalHeight
        metrics.usesNotchLight = preferences.notchLight
        metrics.showsNoticeActions = true
        return metrics
    }

    /// Genişletilmiş görünümlerin içerik miktarı (pano, raf, etkinlik…): görünür gövde içerik kadar büyür.
    func setContent(_ content: ExpandedContent) {
        guard model.metrics.content != content else { return }
        model.updateContent(content)
        layoutDidChange(to: model.layout)
    }

    func close() {
        managedDropReceiver?.stop()
        managedDropReceiver = nil
        model.cancelPendingEffects()
        stopOutsideClickMonitor()
        SpacePresentationController.shared.detach([panel, sensor])
        panel.orderOut(nil)
        sensor.orderOut(nil)
        panel.close()
        sensor.close()
    }

    /// Tam ekran bilgisi: Akıllı modda makine canlı etkinlikleri gizler ama hover çalışır;
    /// "Her zaman gizle"de ayrıca girdi sensörü kapatılır.
    func setFullscreen(_ isFullscreen: Bool, behavior: FullscreenBehavior) {
        let hides = isFullscreen && behavior != .alwaysShow
        model.send(.fullscreenChanged(isFullscreen: hides))
        interactionBlocked = isFullscreen && behavior == .alwaysHide
        if interactionBlocked, model.machine.isExpanded { model.send(.escapePressed) }
        refreshTrackingArea()
        updateInputRouting()
    }

    /// Klavye kısayolu: imleç olmadan aç/kapat. Açılınca panel key olur, Esc ile kapanır.
    /// Sekme kısayolu: sekmeyi açar; o sekme zaten açıksa adayı kapatır.
    func toggleFromKeyboard(tab: ExpandedTab) {
        if case .expanded(tab) = model.machine.phase { model.send(.escapePressed); return }
        model.send(.selectTab(tab))
        if !model.machine.isExpanded { toggleFromKeyboard() }
    }

    func toggleFromKeyboard() {
        if model.machine.isExpanded {
            model.send(.escapePressed)
        } else {
            model.send(.tapped)
            panel.makeKeyAndOrderFront(nil)
        }
    }

    // MARK: - Geometri

    /// Adanın merkezi: donanım çentiğinin (veya ekranın) piksel hizalı yatay merkezi.
    private var centerX: CGFloat { screen.anchor.x }

    /// Adanın dikdörtgeni, global ekran koordinatlarında. Genişlik çift nokta olduğu için
    /// `centerX ± width/2` iki kenar da tam piksele düşer: genişleme iki yana birebir simetriktir.
    private func islandRect(for layout: IslandLayout) -> CGRect {
        CGRect(
            x: centerX - layout.size.width / 2,
            y: screen.frame.maxY - layout.topInset - layout.size.height,
            width: layout.size.width,
            height: layout.size.height
        )
    }

    /// Hover/tıklama bölgesi.
    /// - Notch: üst kenar ekranın tepesine uzatılır (Fitts yasası). Çentik bandında menü öğesi olamaz.
    /// - Pill: yalnızca kapsülün kendisi (+4 pt). Menü çubuğu bandına uzatılmaz; aksi halde menü
    ///   çubuğunun ortasındaki öğelerin (uzun uygulama menüleri) tıklamaları yutulurdu.
    /// Açık adanın altındaki hover payı (kullanıcı isteği, ana uygulamadan bilinçli fark): imleç alt kenarın biraz
    /// altına inince ada kapanıp yeniden açılmaz. Ölçülen taşmalar 17–50 pt arasındaydı. Dinlenme hâlindeki sensör
    /// alanı değişmez.
    static let expandedHoverMargin: CGFloat = 40

    private func hitRect(for layout: IslandLayout, hoverMargin: Bool = true) -> CGRect {
        var rect = islandRect(for: layout)
        if hoverMargin, model.machine.isExpanded {
            rect.origin.y -= Self.expandedHoverMargin
            rect.size.height += Self.expandedHoverMargin
        }
        if screen.hasNotch {
            rect.size.height = screen.frame.maxY - rect.minY
        } else {
            rect = rect.insetBy(dx: -4, dy: -4)
        }
        return rect
    }

    /// Açık adada daha kısa bir sekmeye geçilince (şerit altta: tıklanan düğme gövdeyle birlikte yukarı gider) imleç
    /// dışarıda kalabilir. Eski alan, imleç yeni alana girene ya da eskisinden çıkana kadar geçerli kalır; ada
    /// tıklamanın hemen ardından kapanmaz.
    private var retainedHitRect: CGRect?

    private var activeHitRect: CGRect {
        let rect = hitRect(for: targetLayout)
        return retainedHitRect.map(rect.union) ?? rect
    }

    private func updateRetainedHitRect(previous: CGRect) {
        let mouse = NSEvent.mouseLocation
        let keeps = model.machine.isExpanded && isPointerInside && previous.containsInclusive(mouse)
            && !hitRect(for: targetLayout).containsInclusive(mouse)
        retainedHitRect = keeps ? previous : nil
    }

    /// Sensörün boyutu: HUD/bildirim gibi geçici katmanlar değil, dinlenme fazının kendisi.
    /// Böylece geçici genişlemeler menü çubuğu öğelerinin tıklamalarını engellemez.
    /// WindowServer pencere çerçevesini tam noktaya yuvarladığı için (762,5 → 762,0) dikdörtgen dışa
    /// doğru tam noktaya genişletilir: iki kenar da .5 olduğundan genişleme simetrik kalır (762…948).
    private var restHitRect: CGRect {
        hitRect(for: IslandLayoutEngine.layout(for: model.machine.basePresentation, metrics: model.metrics), hoverMargin: false).integral
    }

    /// Sensörün kapladığı alan: düğmeli bildirimde bildirimin tamamı (imleç gelince fare görsel panele geçer).
    private var sensorRect: CGRect {
        model.machine.presentsNoticeActions ? hitRect(for: targetLayout, hoverMargin: false).integral : restHitRect
    }

    /// Yalnızca gerçekten değiştiyse çerçeve atanır: ayar değişiklikleri (ör. kaydırıcı) her adımda
    /// tüm tuvali yeniden çizdirmez.
    private func placeWindows() {
        let canvas = IslandLayoutEngine.canvasSize(for: model.metrics)
        let panelFrame = CGRect(x: centerX - canvas.width / 2, y: screen.frame.maxY - canvas.height,
                                width: canvas.width, height: canvas.height)
        if panel.frame != panelFrame { panel.setFrame(panelFrame, display: true) }
        let sensorFrame = sensorRect
        if sensor.frame != sensorFrame { sensor.setFrame(sensorFrame, display: false) }
        refreshTrackingArea()
    }

    // MARK: - Yerleşim değişimleri (pencere boyutu değişmez)

    /// Sekme değişiminde yeni panelin platform görünümleri (metin alanları, metin düzenleyici) aynı güncellemede
    /// pencereye takılır; SwiftUI key-view döngüsünü ise seçim karesinde, onlar takılmadan önce kurar. Döngü yalnız
    /// bayat olarak işaretlenir ve gerektiği anda bir kez yeniden hesaplanır (`NotchPanel.invalidateKeyViewLoop`).
    /// Ölçüldü: seçimden sonraki run-loop turundaki yeniden hesaplama yeni panelin ilk karesinden önce koşuyor ve
    /// 80 ms'lik hızlı geçişte ilk kareyi geciktiriyordu (Raf'ta seçim başına ~1,3 ms, çoğu E-çekirdekte).
    private func scheduleKeyViewLoopRefresh() {
        panel.invalidateKeyViewLoop()
    }

    private func layoutDidChange(to layout: IslandLayout) {
        let previous = activeHitRect
        targetLayout = layout
        updateRetainedHitRect(previous: previous)
        if !model.machine.isEngaged {
            let rect = sensorRect
            if sensor.frame != rect { sensor.setFrame(rect, display: false) }
        }
        refreshTrackingArea()
        updateInputRouting()
    }

    private func refreshTrackingArea() {
        let rect = activeHitRect
        let mouseLocation = NSEvent.mouseLocation
        let inside = rect.containsInclusive(mouseLocation)
        container.setTrackingRect(container.convert(panel.convertFromScreen(rect), from: nil),
                                  pointerInside: isPointerInside && inside)
        container.setReleaseRect(retainedHitRect == nil ? nil
            : container.convert(panel.convertFromScreen(hitRect(for: targetLayout)), from: nil))
        reconcilePointerExit(mouseLocation: mouseLocation)
    }

    /// Yüzey veya girdi yönlendirmesi değişirken AppKit çıkış üretmeyebilir; yalnızca bu olaylarda
    /// (olay güdümlü) bir kez doğrulanır. Girişler asla buradan üretilmez: HUD veya bildirim duran bir
    /// imlecin altında genişlediğinde ada kendiliğinden açılmamalı.
    func reconcilePointerExit(mouseLocation: NSPoint? = nil) {
        let location = mouseLocation ?? NSEvent.mouseLocation
        guard isPointerInside, !activeHitRect.containsInclusive(location) else { return }
        FrameDriver.note("pointer exit: reconcile mouse=\(location) hit=\(activeHitRect)")
        pointerDidExit()
    }

    // MARK: - Girdi yönlendirmesi

    private func updateInputRouting() {
        managedDropReceiver?.update(frame: activeHitRect, enabled: !interactionBlocked)
        let machine = model.machine
        let dragActive = machine.context.isFileDragActive
        // Düğmeli bildirimde ada kapalıdır ama imleç üzerindeyken fareyi görsel panel alır: düğmeler tıklanabilir.
        let noticeActions = machine.presentsNoticeActions
        let engaged = machine.isEngaged || dragActive || (noticeActions && isPointerInside)
        let panelAccepts = engaged && (isPointerInside || dragActive)
        // Yükseltilmiş + imleç dışarıda: yeniden girişi sensörün kendi tracking area'sı yakalar (olay yalnızca
        // sınır geçişinde); sensör bu sürede açık adanın hover alanını kaplar.
        let watchesReentry = engaged && !noticeActions && !panelAccepts && !interactionBlocked
        if watchesReentry {
            let rect = activeHitRect.integral
            if sensor.frame != rect { sensor.setFrame(rect, display: false) }
        }

        let sensorIgnores = (engaged && !watchesReentry) || interactionBlocked
        if sensor.ignoresMouseEvents != sensorIgnores { sensor.ignoresMouseEvents = sensorIgnores }
        if panel.ignoresMouseEvents == panelAccepts {
            panel.ignoresMouseEvents = !panelAccepts
            FrameDriver.note("routing panelIgnores=\(!panelAccepts) sensorIgnores=\(sensorIgnores) inside=\(isPointerInside)")
        }
        if watchesReentry { startOutsideClickMonitor() } else { stopOutsideClickMonitor() }
    }

    /// Geliştirici ölçümü sanal imleç olaylarını doğrudan modele gönderirken gerçek imleç ve dışarı tıklamalar adayı
    /// etkilemez; yoksa ölçüm sırasında kullanıcının başka yere tıklaması adayı kapatıyordu. Yalnız doğrulama paketi.
    private static let benchmarkOwnsPointer = ProcessInfo.processInfo.environment["OPENISLAND_BENCHMARK_V2"] != nil
        && Bundle.main.bundleIdentifier?.hasPrefix("io.github.openisland.validation.") == true

    private func pointerDidEnter() {
        guard !Self.benchmarkOwnsPointer else { return }
        PointerProbe.note("enter mouse=\(NSEvent.mouseLocation) hit=\(activeHitRect) phase=\(model.machine.phase)")
        guard !isPointerInside else { return }
        isPointerInside = true
        updateInputRouting()
        model.send(.pointerEntered)
    }

    private func pointerDidExit() {
        guard !Self.benchmarkOwnsPointer else { return }
        PointerProbe.note("exit mouse=\(NSEvent.mouseLocation) hit=\(activeHitRect) phase=\(model.machine.phase)")
        guard isPointerInside else { return }
        isPointerInside = false
        if retainedHitRect != nil {
            retainedHitRect = nil
            refreshTrackingArea()
        }
        updateInputRouting()
        model.send(.pointerExited)
    }

    private func phaseDidChange(from old: IslandPhase, to new: IslandPhase) {
        PointerProbe.note("phase \(old) -> \(new) mouse=\(NSEvent.mouseLocation) layout=\(Int(targetLayout.size.width))x\(Int(targetLayout.size.height))")
        if PointerProbe.isEnabled, case .expanded(let tab) = new {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                PointerProbe.note("census \(tab): \(PointerProbe.layerCensus(self?.panel))")
            }
        }
        let wasExpanded = if case .expanded = old { true } else { false }
        panel.acceptsKeyFocus = model.machine.isExpanded
        if wasExpanded, !model.machine.isExpanded { panel.relinquishKeyFocus() }
        if !wasExpanded, model.machine.isExpanded { onExpanded?() }
        if !model.machine.isEngaged, sensor.frame != sensorRect { sensor.setFrame(sensorRect, display: false) }
        refreshTrackingArea()
        updateInputRouting()
    }

    // MARK: - Sensör

    private func wireManagedDropReceiver() {
        let receiver = ManagedDropReceiver(frame: activeHitRect)
        receiver.onEnter = { [weak self] point in
            guard let self else { return }
            IslandDiagnostics.shared?.log("native drop: entered")
            self.model.send(.fileDragEntered)
            self.updateNativeDropZone(at: point)
        }
        receiver.onMove = { [weak self] point in self?.updateNativeDropZone(at: point) }
        receiver.onExit = { [weak self] in
            self?.model.nativeDropZone = nil
            self?.model.send(.fileDragExited)
        }
        receiver.onCancel = { [weak self] in
            self?.model.nativeDropZone = nil
            self?.model.send(.fileDragEnded(dropped: false))
        }
        receiver.onDrop = { [weak self] pasteboard, point in
            guard let self else { return false }
            let airDrop = self.model.presentation == .dropTarget && point.x >= self.screen.anchor.x
            self.model.nativeDropZone = nil
            if airDrop {
                let urls = ShelfStore.fileURLs(from: pasteboard)
                self.model.send(.fileDragEnded(dropped: false))
                guard !urls.isEmpty else { return false }
                self.shelf.airDrop(urls)
                return true
            }
            let accepted = self.shelf.ingest(pasteboard: pasteboard)
            IslandDiagnostics.shared?.log("native drop: accepted=\(accepted)")
            self.model.send(.fileDragEnded(dropped: accepted))
            return accepted
        }
        managedDropReceiver = receiver
    }

    private func updateNativeDropZone(at point: CGPoint) {
        let next: IslandDropZone = model.presentation == .dropTarget && point.x >= screen.anchor.x ? .airDrop : .shelf
        guard model.nativeDropZone != next else { return }
        model.nativeDropZone = next // AppKit DropZoneContentView owns its native control animation.
    }

    private func wireSensor() {
        let view = sensor.sensorView
        view.onPointerEntered = { [weak self] in
            guard let self else { return }
            let isReentry = self.model.machine.isEngaged
            let rect = isReentry ? self.activeHitRect : self.sensor.frame
            guard rect.containsInclusive(NSEvent.mouseLocation) else { return }
            FrameDriver.note("pointer enter: sensor reentry=\(isReentry)")
            self.pointerDidEnter()
            // Yükseltilmiş adaya sensör üzerinden geri dönüldü: panelin hover alanı "imleç içeride" varsayımıyla
            // yenilenir, sonraki çıkış oradan gelir.
            if isReentry || self.model.machine.presentsNoticeActions { self.refreshTrackingArea() }
        }
        view.onPointerExited = { [weak self] in
            // The sensor may have queued this exit just before input moved to the visual panel.
            // Keep it if the pointer really left; crossing only the old sensor edge is not an exit.
            guard let self, !self.activeHitRect.containsInclusive(NSEvent.mouseLocation) else { return }
            FrameDriver.note("pointer exit: sensor")
            self.pointerDidExit()
        }
        view.onClick = { [weak self] in
            guard let self else { return }
            if case .notice(let notice) = self.model.presentation {
                self.model.openRelated(to: notice, visibleTabs: self.preferences.visibleTabs)
            } else { self.model.send(.tapped) }
        }
        view.onContextMenu = { [weak self, weak view] event in
            guard let self, let view else { return }
            NSMenu.popUpContextMenu(self.contextMenu.make(), with: event, for: view)
        }
        view.onDragEntered = { [weak self] in self?.model.send(.fileDragEntered) }
        view.onDragExited = { [weak self] in
            // Ada drop hedefine dönüşünce sürükleme görsel panele devredilir; o durumda sensörden
            // gelen çıkış bir "vazgeçme" değildir.
            guard let self, !self.activeHitRect.containsInclusive(NSEvent.mouseLocation) else { return }
            self.model.send(.fileDragExited)
        }
        view.onDrop = { [weak self] pasteboard in
            guard let self else { return false }
            let accepted = self.shelf.ingest(pasteboard: pasteboard)
            self.model.send(.fileDragEnded(dropped: accepted))
            return accepted
        }
    }

    // MARK: - Dış tıklama izleyicisi (yalnızca "yükseltilmiş + imleç dışarıda")

    /// Yalnızca tıklamada uyanır; fare hareketi dinlenmez (yeniden giriş sensörün işidir).
    private func startOutsideClickMonitor() {
        guard outsideClickMonitors.isEmpty, !Self.benchmarkOwnsPointer else { return }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown, handler: { [weak self] _ in
            let location = NSEvent.mouseLocation
            MainActor.assumeIsolated { self?.handleClick(at: location) }
        }) {
            outsideClickMonitors.append(global)
        }
        // Uygulamanın kendi pencerelerine (ör. Ayarlar) yapılan tıklamalar global izleyiciye gelmez.
        if let local = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown, handler: { [weak self] event in
            let location = NSEvent.mouseLocation
            MainActor.assumeIsolated { self?.handleClick(at: location) }
            return event
        }) {
            outsideClickMonitors.append(local)
        }
    }

    private func stopOutsideClickMonitor() {
        guard !outsideClickMonitors.isEmpty else { return }
        outsideClickMonitors.forEach(NSEvent.removeMonitor)
        outsideClickMonitors.removeAll()
    }

    private func handleClick(at location: CGPoint) {
        if activeHitRect.containsInclusive(location) {
            pointerDidEnter() // tracking area girişinden önce gelen tıklama: adaya dönülmüş sayılır
        } else {
            model.send(.tappedOutside)
        }
    }
}
