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

    private func verifyUniformMotion(model: IslandViewModel, canvas: IslandCanvasView, shape: CAShapeLayer) async {
        struct Curve {
            let from: CGRect
            let to: CGRect
            let outline: CAKeyframeAnimation
            let fade: CAKeyframeAnimation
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
            let final = [last.width - layout.size.width, last.height - layout.size.height,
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
            let count = min(actual.count, expected.count)
            check(count > 20, "\(label): no intermediate geometry")
            func fraction(_ bounds: CGRect, _ curve: Curve) -> CGPoint {
                CGPoint(x: (bounds.width - curve.from.width) / (curve.to.width - curve.from.width),
                        y: (bounds.height - curve.from.height) / (curve.to.height - curve.from.height))
            }
            check(zip(actual.prefix(count), expected.prefix(count)).allSatisfy { a, b in
                let p = fraction(a.boundingBoxOfPath, result), q = fraction(b.boundingBoxOfPath, music)
                return abs(p.x - q.x) < 0.00001 && abs(p.y - q.y) < 0.00001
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
            let closedLayout = IslandLayoutEngine.layout(for: rest, metrics: model.metrics)
            let close = captureCurve(label + " close", from: expandedBounds, to: closedLayout, opening: false)
            let closed = await wait(2600) { pathAnimation() == nil && shape.path?.boundingBoxOfPath == park
                && host(in: canvas)?.isDormant == true }
            check(closed, "\(label): close did not return to the same resting bounds")
            return (open, close)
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
        for rest in [IslandPresentation.idle, .compact(.media)] {
            // Drive compact-media geometry only; no Apple Events, no player
            // launch, and no change to the user's playback or audio.
            if rest == .compact(.media) {
                model.send(.mediaPlaybackChanged(isPlaying: true))
                let compact = IslandLayoutEngine.layout(for: rest, metrics: model.metrics)
                _ = await wait(2000) { pathAnimation() == nil && shape.path!.boundingBoxOfPath.size == compact.size }
            }
            let (musicOpen, musicClose) = await exercise(.media, rest: rest)
            for tab in ExpandedTab.allCases where tab != .media {
                let (open, close) = await exercise(tab, rest: rest)
                compare(open, with: musicOpen, label: "\(rest) / \(tab) open")
                compare(close, with: musicClose, label: "\(rest) / \(tab) close")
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

private final class OutlineRecording: NSObject, SCStreamOutput, Sendable {
    struct Frame: Sendable { let time: Double; let width: Int }
    let frames = OSAllocatedUnfairLock(initialState: [Frame]())

    @MainActor static func start(_ window: NSWindow) async throws -> (SCStream, OutlineRecording) {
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
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 120)
        let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: target), configuration: configuration, delegate: nil)
        let recording = OutlineRecording()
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
        func background(_ x: Int) -> Bool { let i = x * 4; return row[i] > 150 && row[i + 1] < 90 && row[i + 2] > 150 }
        guard background(0), background(width - 1) else { return }
        var left = 0, right = width - 1
        while left < width / 2 && background(left) { left += 1 }
        while right > width / 2 && background(right) { right -= 1 }
        let time = sampleBuffer.presentationTimeStamp.seconds
        guard time.isFinite else { return }
        let frame = Frame(time: time, width: right - left + 1)
        frames.withLock { $0.append(frame) }
    }
}
