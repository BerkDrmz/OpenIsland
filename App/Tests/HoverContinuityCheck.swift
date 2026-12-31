import AppKit
import IslandCore
import QuartzCore
import ScreenCaptureKit
import os

/// A visible native canvas in a separate, non-activating window. Never sends
/// system-wide input or starts the production coordinator.
@main @MainActor
final class HoverContinuityCheck: NSObject, NSApplicationDelegate {
    private static var retained: HoverContinuityCheck?
    static func main() {
        TestIsolationGuard.validate()
        guard TestIsolationGuard.isValidationBundle, CommandLine.arguments.count > 1,
              (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool != true else { exit(78) }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = HoverContinuityCheck()
        retained = delegate
        app.delegate = delegate
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) { Task { await run() } }

    private var checks = 0
    private var failures: [String] = []
    private func check(_ condition: Bool, _ name: String) {
        checks += 1
        if !condition { failures.append(name); print("FAIL: \(name)") }
    }
    private func wait(_ milliseconds: Int, _ predicate: () -> Bool) async -> Bool {
        let end = CACurrentMediaTime() + Double(milliseconds) / 1000
        while !predicate() {
            guard CACurrentMediaTime() < end else { return false }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return true
    }
    private func nextMainTurn(_ inspect: @escaping @MainActor () -> Void) async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { inspect(); continuation.resume() }
        }
    }

    private func stallMainQueue() -> ClosedRange<Double> {
        let start = CACurrentMediaTime()
        Thread.sleep(forTimeInterval: 0.13)
        return start...CACurrentMediaTime()
    }

    private func run() async {
        // All-tab checks may visit Mirror, but must never open a real camera
        // or prompt for system permissions.
        if CommandLine.arguments.last == "--routed" {
            await verifyRoutedMotion()
            exit(failures.isEmpty ? 0 : 1)
        }
        if CommandLine.arguments.last == "--cover" {
            await verifyCoverContinuity()
            exit(failures.isEmpty ? 0 : 1)
        }
        let env = AppEnvironment(mirror: CameraMirror(readAuthorization: { .denied }, requestAuthorization: { _ in
            preconditionFailure("Camera permission requested by an isolated animation check")
        }))
        env.system.privateEnabled = false
        let metrics = NotchMetrics(notchSize: CGSize(width: 186, height: 33.5), style: .notch)
        let model = IslandViewModel(metrics: metrics, configuration: IslandConfiguration(hoverExpandDelay: 0.10),
                                    hapticPerformer: { _ in })
        model.hapticsEnabled = false
        model.motionStyle = .expressive
        let window = NSPanel(contentRect: CGRect(x: 35, y: 65, width: 800, height: 370),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        // Contrast is for pixel measurement in the fixture only.
        window.backgroundColor = NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1)
        window.isOpaque = true
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        let canvas = IslandCanvasView(model: model, environment: env)
        window.contentView = canvas
        window.orderFrontRegardless()
        canvas.layoutSubtreeIfNeeded()
        let shape = canvas.subviews.compactMap { $0 as? ShapeView }.first!.shapeLayer
        let park = shape.path!.boundingBoxOfPath
        if CommandLine.arguments.last == "--uniform" {
            await verifyUniformMotion(model: model, canvas: canvas, shape: shape)
            window.close()
            env.shutdown()
            exit(failures.isEmpty ? 0 : 1)
        }
        if CommandLine.arguments.last == "--resources" {
            await measureResources(model: model, shape: shape, park: park)
            window.close()
            env.shutdown()
            exit(failures.isEmpty ? 0 : 1)
        }
        let capture = try? await OutlineRecording.start(window)
        print("Own-window recording:", capture != nil)
        func nativeAnimation() -> CAKeyframeAnimation? {
            shape.animation(forKey: NativeSurfaceMotion.animationKey) as? CAKeyframeAnimation
        }
        func expanded(in view: NSView) -> ExpandedContentView? {
            if let v = view as? ExpandedContentView { return v }
            return view.subviews.lazy.compactMap { expanded(in: $0) }.first
        }

        // A cancellable hover must not submit a full-width morph before a
        // panel can enter. Keeps cold construction off the critical motion.
        model.send(.pointerEntered)
        await nextMainTurn {
            self.check(model.presentation == .peek(nil), "hover fixture did not reach peek")
            self.check(nativeAnimation() == nil && shape.path?.boundingBoxOfPath == park,
                       "unconfirmed cold hover started the expanded outline")
            model.send(.pointerExited)
        }
        _ = await wait(1500) { nativeAnimation() == nil }
        var openingStall: ClosedRange<Double>?
        model.send(.pointerEntered)
        let opened = await wait(1700) { model.presentation.isExpanded && nativeAnimation() != nil }
        check(opened, "confirmed hover did not animate")
        if opened { openingStall = stallMainQueue() }
        let openSettled = await wait(3000) { nativeAnimation() == nil && expanded(in: canvas)?.isDormant == false }
        check(openSettled, "confirmed opening did not settle")
        let host = expanded(in: canvas)
        check(host != nil && host?.isHidden == false, "expanded host missing")
        var closingStall: ClosedRange<Double>?
        model.send(.pointerExited)
        model.send(.escapePressed)
        await nextMainTurn {
            guard let close = nativeAnimation(),
                  let layer = host?.layer,
                  let fade = layer.animation(forKey: ContentSlot.revealAnimationKey) as? CAKeyframeAnimation else {
                self.check(false, "close outline or content fade missing"); return
            }
            let surfaceStart = shape.convertTime(close.beginTime, to: nil)
            let fadeStart = layer.convertTime(fade.beginTime, to: nil)
            self.check(abs(surfaceStart - fadeStart) < 0.000_001, "outline and closing fade did not share a clock")
            // Deliberately starve the app's main queue before it can run
            // another turn. Only actual WindowServer frames count here.
            closingStall = self.stallMainQueue()
        }
        model.send(.pointerEntered)
        let reopened = await wait(2600) {
            guard let v = expanded(in: canvas), let layer = v.layer else { return false }
            return model.presentation.isExpanded && v === host && !v.isHidden
                && (layer.presentation()?.opacity ?? layer.opacity) > 0.90
        }
        check(reopened, "rapid reopen lost its existing host or reveal")
        model.send(.pointerExited)
        model.send(.escapePressed)
        let closed = await wait(3000) { nativeAnimation() == nil && host?.isHidden == true && host?.isDormant == true }
        check(closed && shape.path?.boundingBoxOfPath == park, "final close did not release the visible host")
        check(!canvas.compositorOnlyMotion, "final close retained compositor ownership")
        var rendered: [String: Any] = [:]
        if let (stream, recording) = capture {
            try? await stream.stopCapture()
            for (name, stall, opening) in [("open", openingStall, true), ("close", closingStall, false)] {
                guard let stall else { check(false, "missing \(name) stall"); continue }
                let frames = recording.frames.withLock { $0.filter { stall.contains($0.time) } }
                let widths = frames.map(\.width)
                rendered[name] = widths
                print("Rendered \(name) widths during main-queue stall:", widths)
                let low = Int(park.width.rounded()) + 12
                let high = Int((IslandLayoutEngine.layout(for: .expanded(model.machine.context.lastTab), metrics: metrics).size.width).rounded()) - 12
                let middle = widths.filter { $0 > low && $0 < high }
                let progress = zip(middle, middle.dropFirst()).filter { opening ? $1 > $0 + 2 : $1 < $0 - 2 }
                check(middle.count >= 2 && !progress.isEmpty, "no successive rendered intermediate widths during \(name) stall")
            }
        } else { check(false, "WindowServer frame capture unavailable") }
        model.cancelPendingEffects()
        window.close()
        env.shutdown()
        let data = try! JSONSerialization.data(withJSONObject: ["checks": checks, "failures": failures, "renderedWidths": rendered], options: [.prettyPrinted, .sortedKeys])
        try! data.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
        print("\(checks) checks, \(failures.count) failures")
        exit(failures.isEmpty ? 0 : 1)
    }

    /// A vivid private fixture cover lets us measure the album itself, not
    /// merely the outline. No production process, input, or user files.
    private func verifyCoverContinuity() async {
        let source = MotionMediaSource()
        let env = AppEnvironment(mirror: CameraMirror(readAuthorization: { .denied }, requestAuthorization: { _ in
            preconditionFailure("Camera permission requested by isolated cover test")
        }), media: MediaController(testSource: source))
        env.system.privateEnabled = false
        env.preferences.albumColoredPulse = false // green pixels must belong to the cover, not to the waveform
        let model = IslandViewModel(metrics: NotchMetrics(notchSize: CGSize(width: 186, height: 33.5), style: .notch),
                                   configuration: IslandConfiguration(hoverExpandDelay: 0.10, collapseGraceDelay: 0.10),
                                   hapticPerformer: { _ in })
        model.hapticsEnabled = false
        model.motionStyle = .expressive
        let window = NSPanel(contentRect: CGRect(x: 90, y: 85, width: 800, height: 370),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.backgroundColor = NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1)
        window.isOpaque = true; window.hasShadow = false; window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        let canvas = IslandCanvasView(model: model, environment: env)
        window.contentView = canvas; window.orderFrontRegardless(); canvas.layoutSubtreeIfNeeded()
        defer { model.cancelPendingEffects(); window.close(); env.shutdown() }
        guard let (stream, recording) = try? await OutlineRecording.start(window, measuresCover: true),
              let shape = canvas.subviews.compactMap({ ($0 as? ShapeView)?.shapeLayer }).first else {
            check(false, "fixture recording unavailable"); return
        }
        env.media.onPlaybackChange = { [weak model] in model?.send(.mediaPlaybackChanged(isPlaying: $0)) }
        source.publish(solidFixture: true, playing: true)
        check(env.media.artwork != nil, "private artwork did not load")
        try? await Task.sleep(for: .milliseconds(750))
        func isAnimating() -> Bool { shape.animation(forKey: NativeSurfaceMotion.animationKey) != nil }
        for playing in [true, false] {
            if !playing { source.publish(solidFixture: true, playing: false) }
            for tab in [ExpandedTab.media, .nook] {
                for block in [false, true] {
                    model.send(.selectTab(tab))
                    model.send(.pointerEntered)
                    let didOpen = await wait(1500) { model.presentation == .expanded(tab) && isAnimating() }
                    check(didOpen, "\(tab) did not open")
                    if block && didOpen { CATransaction.flush(); try? await Task.sleep(for: .milliseconds(24)) }
                    let openSpan = block && didOpen ? stallMainQueue() : nil
                    let settledOpen = await wait(2500) { !isAnimating() }
                    check(settledOpen, "\(tab) did not settle open")
                    try? await Task.sleep(for: .milliseconds(175))
                    model.send(.pointerExited)
                    let didClose = await wait(1500) { !model.presentation.isExpanded && isAnimating() }
                    check(didClose, "\(tab) did not close")
                    if block && didClose { CATransaction.flush(); try? await Task.sleep(for: .milliseconds(24)) }
                    let closeSpan = block && didClose ? stallMainQueue() : nil
                    let settledClose = await wait(2500) { !isAnimating() }
                    check(settledClose, "\(tab) did not settle closed")
                    for (moving, span, label) in [(true, openSpan, "open"), (false, closeSpan, "close")] {
                        guard let span else { continue }
                        let frames = recording.frames.withLock { $0.filter { span.contains($0.time) } }
                        let widths = frames.map(\.coverWidth)
                        print("Cover", tab, playing ? "playing" : "paused", label, "outline",
                              frames.map(\.width), "cover", widths, "center", frames.map(\.coverX))
                        // Paused/idle may hide the artwork after its fade or
                        // before the opening slot is exposed. Report it, but
                        // only require continuous travel between real slots.
                        if playing {
                            check(zip(widths, widths.dropFirst()).contains { $0 > 3 && $1 > 3 && (moving ? $1 >= $0 + 3 : $1 <= $0 - 3) },
                                  "\(tab) cover did not traverse rendered intermediate sizes during \(label) stall")
                        }
                    }
                }
            }
        }
        // Esc closes under the pointer into `.peek(.media)`. Every tab hands the pulse to the wing along Music's path;
        // it used to appear next to the notch and run outwards for every tab but Music.
        check(!env.preferences.notchLight, "closed island does not rest in the wings by default")
        source.publish(solidFixture: true, playing: true)
        let mediaView = canvas.subviews.flatMap { [$0] + $0.subviews }.compactMap { $0 as? MediaLayersView }.first
        for tab in [ExpandedTab.media, .nook, .notes] {
            model.send(.selectTab(tab)); model.send(.pointerEntered)
            let opened = await wait(1500) { model.presentation == .expanded(tab) && isAnimating() }
            let settled = await wait(2500) { !isAnimating() }
            check(opened && settled, "\(tab) did not open before Esc")
            model.send(.escapePressed)
            var gaps: [CGFloat] = []
            let deadline = CACurrentMediaTime() + 0.45
            while CACurrentMediaTime() < deadline {
                try? await Task.sleep(for: .milliseconds(8))
                guard let pulse = mediaView?.layer?.sublayers?.first(where: { !($0.delegate is NSView) }), !pulse.isHidden, pulse.opacity > 0.02,
                      let outline = (shape.presentation() ?? shape).path?.boundingBoxOfPath else { continue }
                gaps.append(outline.maxX - pulse.frame.maxX)
            }
            check(model.presentation == .peek(.media), "\(tab): Esc under the pointer did not rest at the hovered wings")
            check(gaps.count > 8 && gaps.allSatisfy { $0 < 45 }, "\(tab): Esc close does not carry the pulse along the edge: \(gaps.map { Int($0) })")
            model.send(.pointerExited)
            try? await Task.sleep(for: .milliseconds(500))
        }
        try? await stream.stopCapture()
        let r: [String: Any] = ["checks": checks, "failures": failures]
        try! JSONSerialization.data(withJSONObject: r).write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
        print("\(checks) artwork continuity checks, \(failures.count) failures")
    }

    /// AppKit/WindowServer must deliver the input. Unlike the canvas-only
    /// test, this uses the production window controller, tracking areas and
    /// both media sublayers. Runs only when a separate window can be verified.
    private func verifyRoutedMotion() async {
        guard CGPreflightPostEventAccess(), CGPreflightScreenCaptureAccess(),
              let screen = NSScreen.screens.first,
              let origin = CGEvent(source: nil)?.location else { exit(78) }
        let fixture = MotionMediaSource()
        let env = AppEnvironment(mirror: CameraMirror(readAuthorization: { .denied }, requestAuthorization: { _ in
            preconditionFailure("Camera permission requested by the hover fixture")
        }), media: MediaController(testSource: fixture))
        env.preferences.hapticsEnabled = false
        env.preferences.hoverPreset = .normal
        env.system.privateEnabled = false
        // A synthetic top edge in clear desktop space avoids the installed
        // island and menubar. The production visual+sensor pair is unchanged.
        let frame = screen.frame.insetBy(dx: 65, dy: 175)
        let notch = CGRect(x: frame.midX - 93, y: frame.maxY - 33.5, width: 186, height: 33.5)
        let described = ScreenManager.describe(screen)
        let controller = NotchWindowController(screen: NotchScreen(id: described.id, name: "fixture",
            frame: frame, isBuiltIn: true, notchRect: notch, menuBarHeight: 33.5, backingScale: screen.backingScaleFactor), environment: env)
        let model = controller.model, canvas = controller.canvas
        let shape = canvas.subviews.compactMap { $0 as? ShapeView }.first!.shapeLayer
        env.media.onPlaybackChange = { [weak model] in model?.send(.mediaPlaybackChanged(isPlaying: $0)) }
        let inside = CGPoint(x: frame.midX, y: screen.frame.maxY - frame.maxY + 14)
        let outside = CGPoint(x: frame.midX, y: screen.frame.maxY - controller.panel.frame.minY + 45)
        var last = origin
        defer {
            if let current = CGEvent(source: nil)?.location, hypot(current.x-last.x, current.y-last.y) < 3,
               !CGEventSource.buttonState(.combinedSessionState, button: .left) {
                CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: origin, mouseButton: .left)?.post(tap: .cghidEventTap)
            }
            controller.close()
            env.shutdown()
        }
        func move(_ p: CGPoint, entering: Bool) -> Bool {
            let current = CGEvent(source: nil)?.location ?? .zero
            guard hypot(current.x-last.x, current.y-last.y) < 3,
                  CGSessionCopyCurrentDictionary().map({ ($0 as NSDictionary)["CGSSessionScreenIsLocked"] as? Bool != true }) == true,
                  !CGEventSource.buttonState(.combinedSessionState, button: .left),
                  !CGEventSource.buttonState(.combinedSessionState, button: .right) else {
                print("Test input cancelled:", current, last)
                return false
            }
            if entering {
                let global = CGPoint(x: p.x, y: screen.frame.maxY - p.y)
                let hit = NSWindow.windowNumber(at: global, belowWindowWithWindowNumber: 0)
                // WindowServer may report the owned visual even while it is
                // click-through. Actual hover must still be routed to the sensor.
                guard hit == controller.sensor.windowNumber || hit == controller.panel.windowNumber else {
                    print("Test input target unavailable:", hit, controller.sensor.windowNumber, controller.panel.windowNumber)
                    return false
                }
            }
            guard let move = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)
            else { return false }
            last = p
            move.post(tap: .cghidEventTap)
            return true
        }
        guard move(outside, entering: false), let (stream, recording) = try? await OutlineRecording.start(controller.panel, alphaOnly: true)
        else { check(false, "owned WindowServer recording/input unavailable"); return }
        fixture.publish()
        let compact = IslandLayoutEngine.layout(for: .compact(.media), metrics: model.metrics)
        func atCompactBounds() -> Bool {
            guard let bounds = shape.path?.boundingBoxOfPath else { return false }
            let outline = outlineSize(compact, style: model.metrics.style)
            return abs(bounds.width - outline.width) < 0.001 && abs(bounds.height - outline.height) < 0.001
        }
        _ = await wait(2200) { model.presentation == .compact(.media) && atCompactBounds()
            && shape.animation(forKey: NativeSurfaceMotion.animationKey) == nil }
        check(model.presentation == .compact(.media) && env.media.artwork != nil, "playing artwork fixture wasn't delivered")
        var referenceOpen: SpringSpec?
        var referenceClose: SpringSpec?
        for tab in [ExpandedTab.focus] + IslandLayoutEngine.leadingTabOrder + [.focus, .media, .nook] {
            model.send(.selectTab(tab)) // selection only; pointer events go through WindowServer
            let style = AppMotion.effectiveStyle(model.motionStyle)
            let openSpec = AppMotion.morph(from: .compact(.media), to: .expanded(tab), style: style)
            let closeSpec = AppMotion.morph(from: .expanded(tab), to: .compact(.media), style: style)
            if tab == .focus { referenceOpen = openSpec; referenceClose = closeSpec }
            check(openSpec == referenceOpen && closeSpec == referenceClose,
                  "\(tab): different spring than right-side Focus")
            let start = CACurrentMediaTime()
            guard move(inside, entering: true) else { check(false, "pointer moved externally or not over test sensor"); break }
            let didOpen = await wait(1100) { model.presentation == .expanded(tab)
                && shape.animation(forKey: NativeSurfaceMotion.animationKey) != nil }
            check(didOpen, "\(tab): real sensor hover did not open")
            if didOpen { _ = stallMainQueue() }
            let openingEnded = await wait(2200) { shape.animation(forKey: NativeSurfaceMotion.animationKey) == nil }
            check(openingEnded, "\(tab): open did not settle")
            let leave = CACurrentMediaTime()
            guard move(outside, entering: false) else { check(false, "pointer moved externally during open"); break }
            let didClose = await wait(1100) { model.presentation == .compact(.media)
                && shape.animation(forKey: NativeSurfaceMotion.animationKey) != nil }
            check(didClose, "\(tab): real panel exit did not close")
            let closed = await wait(2200) { shape.animation(forKey: NativeSurfaceMotion.animationKey) == nil
                && atCompactBounds() }
            check(closed, "\(tab): close did not settle")
            try? await Task.sleep(for: .milliseconds(50))
            let target = IslandLayoutEngine.layout(for: .expanded(tab), metrics: model.metrics).size.width
            func intermediate(_ r: ClosedRange<Double>) -> [Int] {
                recording.frames.withLock { $0.filter { r.contains($0.time) && Double($0.width) > compact.size.width + 5
                     && Double($0.width) < target - 12 }.map(\.width) }
            }
            let a = intermediate(start...leave), b = intermediate(leave...CACurrentMediaTime())
            print("Routed clock:", start, leave, CACurrentMediaTime())
            print("Routed \(tab): open \(a); close \(b)")
            check(zip(a, a.dropFirst()).contains { $1 > $0 + 2 }, "\(tab): no increasing rendered open frames")
            check(zip(b, b.dropFirst()).contains { $1 < $0 - 2 }, "\(tab): no decreasing rendered close frames")
        }
        try? await stream.stopCapture()
        print("Routed capture:", recording.frames.withLock { frames -> String in
            let list = Array(Set(frames.map(\.width))).sorted()
            return "count=\(frames.count) first=\(frames.first?.time ?? -1) last=\(frames.last?.time ?? -1) widths=\(list)"
        })
        let result = try! JSONSerialization.data(withJSONObject: ["checks": checks, "failures": failures], options: [.prettyPrinted, .sortedKeys])
        try! result.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
        print("\(checks) routed input/media checks, \(failures.count) failures")
    }

    private func verifyUniformMotion(model: IslandViewModel, canvas: IslandCanvasView, shape: CAShapeLayer) async {
        struct Curve {
            let from: CGRect
            let to: CGRect
            let outline: CAKeyframeAnimation
            let fade: CAKeyframeAnimation
            /// The no-music close stops at the wings before the notch; its progress is measured to that stop.
            var wings: CGSize?
            var reach: CGSize { wings ?? to.size }
        }

        func pathAnimation() -> CAKeyframeAnimation? {
            shape.animation(forKey: NativeSurfaceMotion.animationKey) as? CAKeyframeAnimation
        }
        func host(in view: NSView) -> ExpandedContentView? {
            if let expanded = view as? ExpandedContentView { return expanded }
            return view.subviews.lazy.compactMap { host(in: $0) }.first
        }
        func captureCurve(_ label: String, from: CGRect, to layout: IslandLayout, opening: Bool) -> Curve? {
            guard let outline = pathAnimation(), let expanded = host(in: canvas), let layer = expanded.layer,
                  let fade = layer.animation(forKey: ContentSlot.revealAnimationKey) as? CAKeyframeAnimation,
                  let paths = outline.values as? [CGPath], let first = paths.first?.boundingBoxOfPath,
                  let last = paths.last?.boundingBoxOfPath else {
                check(false, "\(label): missing native shell or opacity animation"); return nil
            }
            check(abs(shape.convertTime(outline.beginTime, to: nil) - layer.convertTime(fade.beginTime, to: nil)) < 0.000001,
                  "\(label): shell and content used different clocks")
            check(layer.filters?.isEmpty != false, "\(label): expensive reveal filter attached")
            // The analytic snapshot can settle within the solver's 1e-4
            // tolerance between the previous animation and first sample.
            let initial = [first.width - from.width, first.height - from.height,
                           first.midX - from.midX, first.minY - from.minY]
            let body = outlineSize(layout, style: model.metrics.style)
            let final = [last.width - body.width, last.height - body.height,
                         last.midX - canvas.bounds.midX, last.minY - layout.topInset]
            check((initial + final).allSatisfy { abs($0) < 0.001 },
                  "\(label): shell bounds/anchor differ: start \(initial); end \(final)")
            if opening {
                let panels = expanded.subviews.compactMap { $0 as? PanelContainer }
                check(panels.filter { !$0.isHidden }.count == 1
                      && panels.allSatisfy { $0.layer?.animation(forKey: "fade") == nil },
                      "\(label): a second panel crossfade was started on normal opening")
            }
            return Curve(from: first, to: last, outline: outline, fade: fade)
        }
        // Different panels have different pixel endpoints. Compare motion by
        // normalizing width and height to each panel's own original bounds.
        func compare(_ result: Curve?, with music: Curve?, label: String) {
            guard let result, let music else { check(false, "\(label): missing comparison or Music oracle"); return }
            check(result.fade.duration == music.fade.duration && result.fade.keyTimes == music.fade.keyTimes
                      && (result.fade.values as? [NSNumber]) == (music.fade.values as? [NSNumber]),
                  "\(label): content reveal differs from Music")
            guard let actual = result.outline.values as? [CGPath],
                  let expected = music.outline.values as? [CGPath] else {
                check(false, "\(label): unavailable path samples"); return
            }
            // Toward the wings the no-music close follows Music until the tuck starts (no dwell at the wings).
            let stop = AppMotion.panelClosing(AppMotion.effectiveStyle(model.motionStyle)).response * AppMotion.wingPassDelay - 1.0 / 240
            let end = result.wings == nil ? min(result.outline.duration, music.outline.duration) : stop
            check(actual.count > 20 && expected.count > 20, "\(label): no intermediate geometry")
            // Invisible tail samples are dropped, so the two curves are read at the same time, not at the same index.
            func size(_ curve: Curve, _ paths: [CGPath], at time: Double) -> CGRect {
                let times = curve.outline.keyTimes!.map { $0.doubleValue * curve.outline.duration }
                guard let i = times.firstIndex(where: { $0 >= time }), i > 0 else { return (time <= 0 ? paths.first! : paths.last!).boundingBoxOfPath }
                let a = paths[i - 1].boundingBoxOfPath, b = paths[i].boundingBoxOfPath, k = (time - times[i - 1]) / (times[i] - times[i - 1])
                return CGRect(x: 0, y: 0, width: a.width + (b.width - a.width) * k, height: a.height + (b.height - a.height) * k)
            }
            func fraction(_ bounds: CGRect, _ curve: Curve) -> CGPoint {
                CGPoint(x: (bounds.width - curve.from.width) / (curve.reach.width - curve.from.width),
                        y: (bounds.height - curve.from.height) / (curve.reach.height - curve.from.height))
            }
            check((0..<Int(end * 240)).allSatisfy { i in
                let time = Double(i) / 240
                let p = fraction(size(result, actual, at: time), result), q = fraction(size(music, expected, at: time), music)
                // 0.02 pt on the smallest travel; dropped samples can differ by at most 0.01 pt.
                return abs(p.x - q.x) * abs(result.reach.width - result.from.width) < 0.05
                    && abs(p.y - q.y) * abs(result.reach.height - result.from.height) < 0.05
            }, "\(label): intermediate outline progress differs from Music")
        }
        func exercise(_ tab: ExpandedTab, rest: IslandPresentation) async -> (Curve?, Curve?) {
            let label = "\(rest) → \(tab)"
            let park = shape.path!.boundingBoxOfPath
            model.send(.selectTab(tab))
            model.send(.pointerEntered)
            await nextMainTurn {
                self.check(model.presentation == .peek(rest == .idle ? nil : .media) && pathAnimation() == nil,
                           "\(label): hover preview introduced a separate bounce")
            }
            let opened = await wait(1700) { model.presentation == .expanded(tab) && pathAnimation() != nil }
            check(opened, "\(label): confirmed opening did not animate")
            let target = IslandLayoutEngine.layout(for: .expanded(tab), metrics: model.metrics)
            let open = captureCurve(label + " open", from: park, to: target, opening: true)
            check(canvas.compositorOnlyMotion, "\(label): open ran a duplicate canvas frame loop")
            let settled = await wait(2600) { pathAnimation() == nil }
            check(settled, "\(label): did not finish opening")
            try? await Task.sleep(for: .milliseconds(35))
            let expandedBounds = shape.path!.boundingBoxOfPath
            model.send(.pointerExited)
            await nextMainTurn {
                self.check(model.presentation == .expanded(tab) && pathAnimation() == nil,
                           "\(label): a separate shrink started during the pointer-exit grace")
            }
            _ = await wait(900) { pathAnimation() != nil }
            // Without music the island still closes to the wings first, then tucks into the notch.
            let passesWings = rest == .idle && AppMotion.effectiveStyle(model.motionStyle) != .reduced
            let closedLayout = IslandLayoutEngine.layout(for: rest, metrics: model.metrics)
            var close = captureCurve(label + " close", from: expandedBounds, to: closedLayout, opening: false)
            if passesWings {
                close?.wings = outlineSize(IslandLayoutEngine.layout(for: .compact(.media), metrics: model.metrics), style: model.metrics.style)
                check(model.presentation == .idle && model.machine.restingActivity == nil,
                      "\(label): the visual rest changed the island state")
            }
            let closed = await wait(2600) { pathAnimation() == nil && shape.path?.boundingBoxOfPath == park
                && host(in: canvas)?.isDormant == true }
            check(closed, "\(label): close did not return to the same resting bounds")
            return (open, close)
        }

        // Compare the exact layer trajectory used on close, not just the
        // outline. Music and Nook both have a live cover before closing.
        let m = model.metrics
        let musicPresentation = IslandPresentation.expanded(.media)
        let compact = IslandPresentation.compact(.media)
        let musicArt = IslandLayoutEngine.artworkSlot(for: musicPresentation, metrics: m)!
        let musicWave = IslandLayoutEngine.waveformSlot(for: musicPresentation, metrics: m)!
        let compactArt = IslandLayoutEngine.artworkSlot(for: compact, metrics: m)!
        let compactWave = IslandLayoutEngine.waveformSlot(for: compact, metrics: m)!
        let musicWidth = IslandLayoutEngine.layout(for: musicPresentation, metrics: m).size.width
        func path(from start: CGRect?, radius: CGFloat, departure: CGRect?, to target: CGRect,
                  targetRadius: CGFloat, style: MotionStyle) -> [(x: Double, y: Double, w: Double, h: Double, p: Double)] {
            var item = SlotItem()
            if let start {
                item.retarget(rect: start, radius: radius, spec: nil, style: style)
                _ = item.step(2)
            }
            item.retarget(rect: target, radius: targetRadius, spec: AppMotion.panelClosing(style), style: style,
                          departure: departure.map { ($0, radius) })
            return (0..<24).map { _ in
                let point = (item.x.value, item.y.value, item.w.value, item.h.value, item.progress.value)
                _ = item.step(1.0 / 60)
                return point
            }
        }
        for style in MotionStyle.allCases {
            let waveReference = path(from: musicWave, radius: 0, departure: nil, to: compactWave,
                                     targetRadius: 0, style: style)
            let artReference = path(from: musicArt.rect, radius: musicArt.cornerRadius, departure: nil,
                                    to: compactArt.rect, targetRadius: compactArt.cornerRadius, style: style)
            check(MediaCloseDeparture(from: musicPresentation, metrics: m) == nil,
                  "Music should retain its original live-layer close path")
            check(MediaCloseDeparture(from: .idle, metrics: m) == nil, "idle changes did not request the panel handoff")
            for tab in ExpandedTab.allCases where tab != .media {
                let presentation = IslandPresentation.expanded(tab)
                let seed = MediaCloseDeparture(from: presentation, metrics: m)!
                let originalArt = IslandLayoutEngine.artworkSlot(for: presentation, metrics: m)
                let widthDelta = IslandLayoutEngine.layout(for: presentation, metrics: m).size.width - musicWidth
                let wave = path(from: nil, radius: 0, departure: seed.waveform,
                                to: compactWave, targetRadius: 0, style: style)
                let art = path(from: originalArt?.rect, radius: originalArt?.cornerRadius ?? seed.artwork.cornerRadius,
                               departure: seed.artwork.rect, to: compactArt.rect, targetRadius: compactArt.cornerRadius, style: style)
                check(seed.waveform.minX == musicWave.minX + widthDelta,
                      "\(tab) / \(style): wave not anchored relative to the outgoing right edge")
                check(wave[0].p == 0 && wave[1].p > 0 && wave[1].y > compactWave.minY + 4,
                      "\(tab) / \(style): wave appeared directly at the compact endpoint")
                check(zip(wave, waveReference).allSatisfy { a, b in
                    abs(a.y-b.y)<0.001 && abs(a.w-b.w)<0.001 && abs(a.h-b.h)<0.001
                }, "\(tab) / \(style): wave vertical/size curve diverges from Music")
                check(zip(art, artReference).allSatisfy { a, b in
                    abs(a.x-b.x)<0.001 && abs(a.y-b.y)<0.001 && abs(a.w-b.w)<0.001 && abs(a.h-b.h)<0.001
                }, "\(tab) / \(style): cover curve diverges from Music")
                if tab == .nook {
                    check(art[0].p == artReference[0].p && art[0].p == 1,
                          "Nook's existing cover was replaced or faded before it could move")
                }
            }
        }

        for style in MotionStyle.allCases {
            for rest in [IslandPresentation.idle, .compact(.media)] {
                for tab in ExpandedTab.allCases {
                    check(AppMotion.morph(from: rest, to: .expanded(tab), style: style)
                        == AppMotion.morph(from: rest, to: .expanded(.media), style: style),
                          "\(tab) / \(style): Music open spring mismatch")
                    check(AppMotion.morph(from: .expanded(tab), to: rest, style: style)
                        == AppMotion.morph(from: .expanded(.media), to: rest, style: style),
                          "\(tab) / \(style): Music close spring mismatch")
                }
            }
        }
        model.configure(.init(hoverExpandDelay: 0.25))
        var playingClose: Curve?
        for rest in [IslandPresentation.compact(.media), .idle] {
            // Drive compact-media geometry only; no Apple Events, no player
            // launch, and no change to the user's playback or audio.
            model.send(rest == .idle ? .mediaSessionEnded : .mediaPlaybackChanged(isPlaying: true))
            let size = outlineSize(IslandLayoutEngine.layout(for: rest, metrics: model.metrics), style: model.metrics.style)
            // The path's box includes sub-point curve rounding, so sizes are compared within a point.
            let ready = await wait(2000) {
                let box = shape.path!.boundingBoxOfPath.size
                return pathAnimation() == nil && abs(box.width - size.width) < 1 && abs(box.height - size.height) < 1
            }
            check(ready, "\(rest): resting outline not reached: \(shape.path!.boundingBoxOfPath.size) / \(size)")
            let (musicOpen, musicClose) = await exercise(.media, rest: rest)
            if rest != .idle { playingClose = musicClose }
            // The no-music close follows the playing close itself, not only the Music tab's own idle close.
            let reference = AppMotion.effectiveStyle(model.motionStyle) == .reduced ? musicClose : playingClose
            if rest == .idle { compare(musicClose, with: reference, label: "no music / media close") }
            for tab in ExpandedTab.allCases where tab != .media {
                let (open, close) = await exercise(tab, rest: rest)
                compare(open, with: musicOpen, label: "\(rest) / \(tab) open")
                compare(close, with: reference, label: "\(rest) / \(tab) close")
            }
        }
        model.cancelPendingEffects()
        let result = try! JSONSerialization.data(withJSONObject: ["checks": checks, "failures": failures], options: [.prettyPrinted, .sortedKeys])
        try! result.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
        print("\(checks) Music-reference motion checks, \(failures.count) failures")
    }

    // No capture, logging, injected stall, or profiler while counting CPU.
    // Fixture timings and marker boundaries are identical for both builds.
    private func measureResources(model: IslandViewModel, shape: CAShapeLayer, park: CGRect) async {
        let root = URL(fileURLWithPath: CommandLine.arguments[1]).deletingLastPathComponent()
        func mark(_ name: String) {
            try! Data(String(CACurrentMediaTime()).utf8).write(to: root.appendingPathComponent(name), options: .atomic)
        }
        try? await Task.sleep(for: .seconds(7))
        mark("idle.begin")
        try? await Task.sleep(for: .seconds(25))
        mark("idle.end")
        mark("hover.begin")
        for i in 1...8 {
            model.send(.pointerEntered)
            try? await Task.sleep(for: .milliseconds(1250))
            check(model.presentation.isExpanded && shape.path?.boundingBoxOfPath.width ?? 0 > park.width,
                  "resource cycle \(i) did not expand")
            model.send(.pointerExited)
            try? await Task.sleep(for: .milliseconds(1250))
            check(!model.presentation.isExpanded && shape.path?.boundingBoxOfPath == park,
                  "resource cycle \(i) did not close")
        }
        mark("hover.end")
        let data = try! JSONSerialization.data(withJSONObject: ["checks": checks, "failures": failures])
        try! data.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
        try? await Task.sleep(for: .seconds(2)) // External process counter reader takes its last snapshot.
        model.cancelPendingEffects()
    }
}

@MainActor
private final class MotionMediaSource: MediaSource {
    let id = "openisland.fixture"
    let isSystemWide = false
    var onUpdate: ((NowPlayingInfo?) -> Void)?
    func start() {}
    func stop() {}
    func perform(_ command: MediaCommand) {}
    func seek(to time: TimeInterval) async -> Bool { false }
    func publish(solidFixture: Bool = false, playing: Bool = true) {
        let cover = NSImage(size: CGSize(width: 24, height: 24), flipped: false) { rect in
            (solidFixture ? NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1) : NSColor.systemBlue).setFill()
            rect.fill()
            return true
        }
        onUpdate?(NowPlayingInfo(title: "Motion test", artist: "Fixture", album: "", duration: 180, elapsed: 20,
                                 timestamp: .now, playbackRate: playing ? 1 : 0, isPlaying: playing,
                                 artworkData: cover.tiffRepresentation, bundleIdentifier: nil))
    }
}

private final class OutlineRecording: NSObject, SCStreamOutput, Sendable {
    struct Frame: Sendable { let time: Double; let width: Int; let coverWidth: Int; let coverX: Int }
    let frames = OSAllocatedUnfairLock(initialState: [Frame]())
    private let alphaOnly: Bool
    private let measuresCover: Bool

    init(alphaOnly: Bool, measuresCover: Bool) {
        self.alphaOnly = alphaOnly; self.measuresCover = measuresCover
    }

    @MainActor static func start(_ window: NSWindow, alphaOnly: Bool = false, measuresCover: Bool = false) async throws -> (SCStream, OutlineRecording) {
        guard CGPreflightScreenCaptureAccess() else { throw CocoaError(.userCancelled) }
        let catalog = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let target = catalog.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) })
        else { throw CocoaError(.fileNoSuchFile) }
        let configuration = SCStreamConfiguration()
        configuration.width = Int(window.frame.width)
        configuration.height = Int(window.frame.height)
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.minimumFrameInterval = measuresCover ? .zero : CMTime(value: 1, timescale: 120)
        let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: target), configuration: configuration, delegate: nil)
        let recording = OutlineRecording(alphaOnly: alphaOnly, measuresCover: measuresCover)
        try stream.addStreamOutput(recording, type: .screen, sampleHandlerQueue: DispatchQueue(label: "openisland.fixture.outline"))
        try await stream.startCapture()
        return (stream, recording)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let image = sampleBuffer.imageBuffer else { return }
        // No frames or user content are saved. Find the OUTER contour against
        // magenta; bright icons inside the contour must not cut the width.
        guard CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        let width = CVPixelBufferGetWidth(image), height = CVPixelBufferGetHeight(image)
        guard height > 16, let base = CVPixelBufferGetBaseAddress(image), width >= 200 else { return }
        let row = base.advanced(by: CVPixelBufferGetBytesPerRow(image) * 12).assumingMemoryBound(to: UInt8.self)
        func background(_ x: Int) -> Bool {
            let i = x * 4
            return alphaOnly ? row[i + 3] < 180 : row[i] > 150 && row[i + 1] < 90 && row[i + 2] > 150
        }
        guard background(0), background(width - 1) else { return }
        var left = 0, right = width - 1
        while left < width / 2 && background(left) { left += 1 }
        while right > width / 2 && background(right) { right -= 1 }
        let time = alphaOnly ? CACurrentMediaTime() : sampleBuffer.presentationTimeStamp.seconds
        guard time.isFinite else { return }
        var coverLeft = width, coverRight = -1
        if measuresCover {
            let stride = CVPixelBufferGetBytesPerRow(image)
            // Take the longest contiguous green row on the left half. A
            // tinted control or isolated pixel cannot bridge into the cover.
            for y in Swift.stride(from: 4, to: min(180, height), by: 2) {
                let bytes = base.advanced(by: y * stride).assumingMemoryBound(to: UInt8.self)
                var run = 0
                for x in left..<min(right, width / 2) {
                    let g = Int(bytes[4*x+1])
                    if g > 175 && g - Int(bytes[4*x]) > 80 && g - Int(bytes[4*x+2]) > 80 {
                        run += 1
                        if run > coverRight - coverLeft + 1 { coverRight = x; coverLeft = x - run + 1 }
                    } else { run = 0 }
                }
            }
        }
        let frame = Frame(time: time, width: right - left + 1,
                          coverWidth: max(0, coverRight - coverLeft + 1), coverX: (coverLeft + coverRight) / 2)
        frames.withLock { $0.append(frame) }
    }
}

/// 31 Aralık 2026: notch'ta üst köşe kulakları yok; çizilen yolun genişliği gövdedir (yerleşim − 2 × kulak payı).
func outlineSize(_ layout: IslandLayout, style: IslandStyle) -> CGSize {
    guard style == .notch else { return layout.size }
    let flare = max(min(layout.topCornerRadius, layout.size.width / 4), 0)
    return CGSize(width: layout.size.width - flare * 2, height: layout.size.height)
}
