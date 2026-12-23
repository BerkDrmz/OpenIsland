import AppKit
import IslandCore

/// Albüm kapağı ve müzik nabzı: durumlar arasında kimliğini koruyan kalıcı katmanlar (SwiftUI `MediaLayers`).
/// Yerleri `IslandLayoutEngine` yuvalarından gelir ve yüzeyle aynı yayla canlanır. Yuva yoksa öğe saydamlıkla
/// söner; yeniden belirince `islandReveal` girişiyle (saydamlık + bulanıklık) açılır.
@MainActor
final class MediaLayersView: FlippedView {
    private let mediaController: MediaController
    private let preferences: Preferences
    private let model: IslandViewModel
    private let artwork = ArtworkLayerView()
    private let waveform = WaveformRenderer()
    private var artworkItem = SlotItem()
    private var waveformItem = SlotItem()
    private var coverMotion: CoverMotion?
    private struct CoverMotion {
        let canvasWidth: CGFloat
        let deadline: CFTimeInterval
    }
    private var presentation: IslandPresentation = .idle
    private var metrics: NotchMetrics?
    private var style: MotionStyle = .expressive
    // Layout springs and the native shell share a wall clock. A late display
    // callback must not leave the artwork on a different step from its mask.
    private var stamp = CACurrentMediaTime()
    var onNeedsClientFrames: (@MainActor () -> Void)?
    var requiresClientFrames: Bool {
        artworkItem.needsClientFrames || waveformItem.needsClientFrames
    }

    init(media: MediaController, preferences: Preferences, model: IslandViewModel) {
        mediaController = media
        self.preferences = preferences
        self.model = model
        super.init(frame: .zero)
        wantsLayer = true
        let noBlur = ProcessInfo.processInfo.environment["OPENISLAND_APPKIT_NOBLUR"] != nil
        layerUsesCoreImageFilters = !noBlur
        addSubview(artwork)
        waveform.layer.actions = IslandCanvasView.noActions
        waveform.layer.zPosition = 1 // The pulse stays above the cover, as in the view hierarchy.
        waveform.layer.isGeometryFlipped = true // Match the old NSView's layer under the flipped parent.
        layer?.addSublayer(waveform.layer)
        // Çerçevesi yuva yayıyla her karede değişir; çerçeve bildirimini dinleyen yok.
        artwork.postsFrameChangedNotifications = false
        artwork.setAccessibilityElement(true)
        artwork.setAccessibilityRole(.image)
        observeMedia()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil } // SwiftUI `.allowsHitTesting(false)`

    private func observeMedia() {
        withObservationTracking {
            _ = mediaController.nowPlaying; _ = mediaController.artwork; _ = mediaController.isPlaying
            _ = mediaController.accentColor; _ = mediaController.pulseNSColor; _ = preferences.albumColoredPulse
            _ = model.energySaving
        } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.mediaDidChange() } }
        }
        refreshMedia()
    }

    private func mediaDidChange() {
        observeMedia()
        if let metrics { retarget(presentation: presentation, metrics: metrics, spec: nil) }
        onNeedsClientFrames?()
    }

    private func refreshMedia() {
        artwork.image = mediaController.artwork
        let color = preferences.albumColoredPulse ? (mediaController.pulseNSColor ?? Palette.pulse) : Palette.pulse
        // SwiftUI `WaveformView`: Hareketi Azalt veya enerji tasarrufunda nabız durağandır.
        waveform.update(isPlaying: mediaController.isPlaying, color: color,
                        reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || model.energySaving)
        if let info = mediaController.nowPlaying {
            artwork.setAccessibilityLabel("Şimdi çalıyor: \(info.title)" + (info.artist.isEmpty ? "" : ", \(info.artist)"))
        }
        artwork.shadowColor = NSColor(mediaController.accentColor)
    }

    /// Yeni sunuma göre yuvaları hedefler. `spec` nil ise yalnız görünürlük/veri güncellenir.
    func retarget(presentation: IslandPresentation, metrics: NotchMetrics, spec: SpringSpec?, style: MotionStyle? = nil,
                  at time: CFTimeInterval = CACurrentMediaTime(), closingFrom: IslandPresentation? = nil,
                  openingFrom openingWidth: CGFloat? = nil) {
        _ = advance(to: time)
        if spec != nil || self.metrics != metrics || self.presentation != presentation { cancelCoverMotion() }
        self.presentation = presentation
        self.metrics = metrics
        let hasMedia = mediaController.nowPlaying != nil
        if let style { self.style = style }
        let artSlot = hasMedia ? IslandLayoutEngine.artworkSlot(for: presentation, metrics: metrics) : nil
        let waveSlot = hasMedia ? IslandLayoutEngine.waveformSlot(for: presentation, metrics: metrics) : nil
        let departure = closingFrom.flatMap { MediaCloseDeparture(from: $0, metrics: metrics) }
        // Çentik ışığında kapalı adanın kapağı yoktur: açılırken kenarla sürüklenip başlığın üstünden geçmek yerine
        // son yerinde belirir (yuvanın kayması gövdenin yarı genişlemesini tam karşılar).
        let widening = openingWidth.map { ($0 - IslandLayoutEngine.layout(for: presentation, metrics: metrics).size.width) / 2 } ?? 0
        artworkItem.retarget(rect: artSlot?.rect, radius: artSlot?.cornerRadius ?? 0, spec: spec, style: self.style,
                            departure: departure.map { ($0.artwork.rect, $0.artwork.cornerRadius) }, enteringOffset: widening)
        waveformItem.retarget(rect: waveSlot, radius: 0, spec: spec, style: self.style,
                             departure: departure.map { ($0.waveform, 0) }, enteringOffset: widening)
        artwork.shadowOpacity = presentation.isExpanded ? 0.3 : 0
        refreshMedia()
        if !artworkItem.hasSlot || artwork.image == nil { cancelCoverMotion() }
    }

    private func cancelCoverMotion() {
        guard coverMotion != nil else { return }
        artwork.removeCoverMotion()
        coverMotion = nil
    }

    /// For a continuously visible real cover, use the same geometry spring
    /// and clock as the shell. A stalled main queue must not strand the album
    /// at its previous size while the moving mask keeps clipping it.
    func submitCoverMotion(canvasWidth: CGFloat, shell: NativeSurfaceMotion.State, at start: CFTimeInterval) {
        guard canvasWidth > 0, artwork.image != nil, !artwork.isHidden, artworkItem.hasSlot,
              artworkItem.progress.value == 1, !artworkItem.progress.isActive else { return }
        var slot = artworkItem
        var surface = shell
        func pose() -> ArtworkLayerView.CoverPose {
            ArtworkLayerView.CoverPose(frame: CGRect(x: (canvasWidth - surface.width.value) / 2 + slot.x.value,
                y: surface.topInset.value + slot.y.value, width: max(slot.w.value, 0), height: max(slot.h.value, 0)),
                radius: slot.r.value)
        }
        var samples = [pose()]
        let step = 1.0 / 240
        var active = true
        while active && samples.count < 961 {
            let advancing = slot.step(step)
            surface.step(step)
            active = advancing || surface.width.isActive || surface.topInset.isActive
            samples.append(pose())
        }
        guard !active, let final = samples.last, final != samples[0],
              samples.allSatisfy({ $0.frame.width > 0 && $0.frame.height > 0 }) else { return }
        let duration = Double(samples.count - 1) * step
        guard artwork.submitCoverMotion(samples, at: start, duration: duration) else { return }
        coverMotion = CoverMotion(canvasWidth: canvasWidth, deadline: start + duration)
    }

    func advance(to time: CFTimeInterval) -> Bool {
        let dt = max(0, time - stamp)
        stamp = max(stamp, time)
        let a = artworkItem.step(dt)
        let w = waveformItem.step(dt)
        return a || w
    }

    func apply(surfaceWidth: CGFloat, canvasWidth: CGFloat, topInset: CGFloat) {
        let offset = CGPoint(x: (canvasWidth - surfaceWidth) / 2, y: topInset)
        if let coverMotion, coverMotion.canvasWidth != canvasWidth || stamp >= coverMotion.deadline {
            cancelCoverMotion()
        }
        if coverMotion != nil {
            // The artwork's model frame is already at the endpoint.
        } else if let pose = artworkItem.visiblePose(offset: offset) {
            artwork.setGeometry(frame: pose.frame, cornerRadius: artworkItem.r.value)
            if let layer = artwork.layer, layer.opacity != Float(pose.opacity) { layer.opacity = Float(pose.opacity) }
            RevealBlur.apply(radius: artworkItem.hasSlot ? (1 - pose.opacity) * 6 : 0, to: artwork.layer)
            if artwork.isHidden { artwork.isHidden = false }
        } else if !artwork.isHidden {
            artwork.isHidden = true
        }
        let pulse = waveform.layer
        if let pose = waveformItem.visiblePose(offset: offset) {
            waveform.setSlotFrame(pose.frame, scale: window?.backingScaleFactor ?? 2)
            if pulse.opacity != Float(pose.opacity) { pulse.opacity = Float(pose.opacity) }
            RevealBlur.apply(radius: waveformItem.hasSlot ? (1 - pose.opacity) * 6 : 0, to: pulse)
            if pulse.isHidden { pulse.isHidden = false }
        } else if !pulse.isHidden {
            pulse.isHidden = true
        }
    }
}

/// Music's two media layers survive closure: they travel into the compact
/// wings, instead of appearing there after the panel has vanished. When a
/// panel doesn't show one of the layers, seed that travel at Music's inset
/// from the corresponding edge of the outgoing shell, with zero opacity.
struct MediaCloseDeparture {
    let artwork: SlotFrame
    let waveform: CGRect

    init?(from presentation: IslandPresentation, metrics: NotchMetrics) {
        let music = IslandPresentation.expanded(.media)
        guard presentation.isExpanded, presentation != music,
              let artwork = IslandLayoutEngine.artworkSlot(for: music, metrics: metrics),
              let waveform = IslandLayoutEngine.waveformSlot(for: music, metrics: metrics) else { return nil }
        let extraWidth = IslandLayoutEngine.layout(for: presentation, metrics: metrics).size.width
            - IslandLayoutEngine.layout(for: music, metrics: metrics).size.width
        self.artwork = artwork
        self.waveform = waveform.offsetBy(dx: extraWidth, dy: 0)
    }
}

/// Bir medya katmanının yuvası: konum/boyut yayları + görünürlük (islandReveal).
struct SlotItem {
    var x = Spring(0), y = Spring(0), w = Spring(0), h = Spring(0), r = Spring(0)
    var progress = Spring(0)
    var hasSlot = false
    var needsClientFrames: Bool {
        hasSlot || progress.value > 0.001 || progress.isActive
            || x.isActive || y.isActive || w.isActive || h.isActive || r.isActive
    }

    mutating func retarget(rect: CGRect?, radius: CGFloat, spec: SpringSpec?, style: MotionStyle,
                           departure: (rect: CGRect, radius: CGFloat)? = nil, enteringOffset: CGFloat = 0) {
        guard let rect else {
            if hasSlot {
                hasSlot = false
                progress.animate(to: 0, spec: AppMotion.contentOut(style)) // donarak söner
            }
            return
        }
        if !hasSlot {
            if let departure, spec != nil {
                // Preserve an in-flight layer on fast retargets. Otherwise
                // introduce it along Music's exit path, never at the endpoint.
                if progress.value <= 0.001 {
                    setGeometry(departure.rect, radius: departure.radius)
                    progress.set(0)
                }
                progress.animate(to: 1, spec: AppMotion.contentOut(style))
                hasSlot = true
            } else {
                setGeometry(rect, radius: radius)
                progress.set(0)
                progress.animate(to: 1, spec: AppMotion.contentIn(style))
                hasSlot = true
                if enteringOffset != 0, let spec {
                    x.set(rect.minX + enteringOffset)
                    x.animate(to: rect.minX, spec: spec)
                }
                return
            }
        }
        if let spec {
            x.animate(to: rect.minX, spec: spec); y.animate(to: rect.minY, spec: spec)
            w.animate(to: rect.width, spec: spec); h.animate(to: rect.height, spec: spec)
            r.animate(to: radius, spec: spec)
        } else if w.target != rect.width || h.target != rect.height || x.target != rect.minX
                    || y.target != rect.minY || r.target != radius {
            setGeometry(rect, radius: radius)
        }
    }

    private mutating func setGeometry(_ rect: CGRect, radius: CGFloat) {
        x.set(rect.minX); y.set(rect.minY); w.set(rect.width); h.set(rect.height); r.set(radius)
    }

    mutating func step(_ dt: Double) -> Bool {
        x.step(dt); y.step(dt); w.step(dt); h.step(dt); r.step(dt); progress.step(dt)
        return x.isActive || y.isActive || w.isActive || h.isActive || r.isActive || progress.isActive
    }

    func visiblePose(offset: CGPoint) -> (frame: CGRect, opacity: CGFloat)? {
        let p = max(0, min(1, progress.value))
        guard p > 0.001 else { return nil }
        return (CGRect(x: offset.x + x.value, y: offset.y + y.value,
                       width: max(w.value, 0), height: max(h.value, 0)), p)
    }
}

/// Albüm kapağı (SwiftUI `ArtworkView`): sürekli eğrilikli köşe, 0,5 pt beyaz %8 kontur; kapak yoksa koyu degrade +
/// nota simgesi. Genişletilmiş adada vurgu renginde yumuşak gölge.
final class ArtworkLayerView: NSView {
    private let imageLayer = CALayer()
    private let placeholder = CAGradientLayer()
    private let note = SymbolView("music.note", size: 10, weight: .semibold, color: Palette.secondary)
    private let border = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        placeholder.colors = [NSColor(white: 0.24, alpha: 1).cgColor, NSColor(white: 0.14, alpha: 1).cgColor]
        placeholder.startPoint = CGPoint(x: 0, y: 1)
        placeholder.endPoint = CGPoint(x: 1, y: 0)
        for l in [imageLayer, placeholder, border] {
            l.cornerCurve = .continuous
            l.masksToBounds = true
            l.actions = IslandCanvasView.noActions
            layer?.addSublayer(l)
        }
        imageLayer.contentsGravity = .resizeAspectFill
        imageLayer.minificationFilter = .trilinear
        border.borderWidth = 0.5
        border.borderColor = NSColor.white.withAlphaComponent(0.08).cgColor
        addSubview(note)
        layer?.shadowRadius = 12
        layer?.shadowOffset = CGSize(width: 0, height: -4)
        layer?.shadowOpacity = 0
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("desteklenmiyor") }

    var image: NSImage? {
        didSet {
            guard image !== oldValue else { return }
            imageLayer.contents = image
            placeholder.isHidden = image != nil
            note.isHidden = image != nil
            if image == nil { layoutPlaceholder() }
        }
    }

    /// Doğrudan yerleştirilir (`layout()` yok): `needsLayout` kare başına pencere yerleşim geçişi tetikliyordu.
    private var cornerRadius: CGFloat = 0
    var shadowColor: NSColor = .clear {
        didSet { if shadowColor != oldValue { layer?.shadowColor = shadowColor.cgColor } }
    }
    var shadowOpacity: Float = 0 {
        didSet {
            guard shadowOpacity != oldValue else { return }
            if oldValue == 0 && shadowOpacity > 0 { updateShadowPath() }
            layer?.shadowOpacity = shadowOpacity
        }
    }

    // Both values are sampled from the same spring step. Applying them as a
    // pair avoids laying out and committing the entire cover twice per frame.
    func setGeometry(frame targetFrame: CGRect, cornerRadius targetRadius: CGFloat) {
        let changed = frame.size != targetFrame.size || cornerRadius != targetRadius
        cornerRadius = targetRadius
        if frame != targetFrame { frame = targetFrame }
        if changed { layoutLayers() }
    }

    struct CoverPose: Equatable {
        let frame: CGRect
        let radius: CGFloat
    }

    private static let motionKey = "OpenIsland.cover."

    func removeCoverMotion() {
        guard let layer else { return }
        for (target, keys) in [(layer, ["position", "bounds", "shadowPath"]),
                               (imageLayer, ["position", "bounds", "cornerRadius"]),
                               (border, ["position", "bounds", "cornerRadius"])] {
            for key in keys { target.removeAnimation(forKey: Self.motionKey + key) }
        }
    }

    @discardableResult
    func submitCoverMotion(_ samples: [CoverPose], at start: CFTimeInterval, duration: CFTimeInterval) -> Bool {
        guard let layer, let last = samples.last else { return false }
        setGeometry(frame: last.frame, cornerRadius: last.radius)
        // A backing layer's anchor is set by AppKit. Compute each position
        // relative to the actual model endpoint, including the anchor offset.
        let endpoint = layer.position
        let anchor = layer.anchorPoint
        let local = samples.map { CGRect(origin: layer.bounds.origin, size: $0.frame.size) }
        let sampleTimes = samples.indices.map { NSNumber(value: Double($0) / Double(samples.count - 1)) }
        func add(_ key: String, values: [Any], to target: CALayer) {
            let a = CAKeyframeAnimation(keyPath: key)
            a.values = values; a.keyTimes = sampleTimes
            a.calculationMode = .linear
            a.timingFunction = CAMediaTimingFunction(name: .linear)
            a.beginTime = target.convertTime(start, from: nil)
            a.duration = duration
            target.add(a, forKey: Self.motionKey + key)
        }
        add("position", values: samples.map {
            NSValue(point: CGPoint(x: endpoint.x + $0.frame.minX - last.frame.minX + anchor.x * ($0.frame.width - last.frame.width),
                                   y: endpoint.y + $0.frame.minY - last.frame.minY + anchor.y * ($0.frame.height - last.frame.height)))
        }, to: layer)
        add("bounds", values: local.map { NSValue(rect: $0) }, to: layer)
        for target in [imageLayer, border] {
            let center = target.anchorPoint
            add("position", values: local.map { NSValue(point: CGPoint(x: $0.minX + $0.width * center.x,
                                                                       y: $0.minY + $0.height * center.y)) }, to: target)
            add("bounds", values: local.map { NSValue(rect: CGRect(origin: target.bounds.origin, size: $0.size)) }, to: target)
            add("cornerRadius", values: samples.map { NSNumber(value: Double($0.radius)) }, to: target)
        }
        if shadowOpacity > 0 {
            add("shadowPath", values: zip(local, samples).map {
                CGPath(roundedRect: $0, cornerWidth: $1.radius, cornerHeight: $1.radius, transform: nil)
            }, to: layer)
        }
        return true
    }

    private func layoutLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for l in [imageLayer, placeholder, border] {
            l.frame = bounds
            l.cornerRadius = cornerRadius
        }
        // Compact/closing artwork has no shadow. Recreate its path only
        // when the shadow is actually used, including on the next opening.
        if shadowOpacity > 0 { updateShadowPath() }
        // A real album image covers this glyph. Do not recreate/rasterize the
        // hidden placeholder at every step of the artwork's size/radius spring.
        if image == nil { layoutPlaceholder() }
        CATransaction.commit()
    }

    private func updateShadowPath() {
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
    }

    private func layoutPlaceholder() {
        note.setConfiguration(size: max(bounds.width * 0.38, 6), weight: .semibold)
        let frame = note.drawingFrame(centeredIn: bounds)
        if note.frame != frame { note.frame = frame }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
