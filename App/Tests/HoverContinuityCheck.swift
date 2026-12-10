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
            await verifyUniformMotion(model: model, canvas: canvas, shape: shape, park: park)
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

    private func verifyUniformMotion(model: IslandViewModel, canvas: IslandCanvasView,
                                     shape: CAShapeLayer, park: CGRect) async {
        func pathAnimation() -> CAKeyframeAnimation? {
            shape.animation(forKey: NativeSurfaceMotion.animationKey) as? CAKeyframeAnimation
        }
        func layerAnimation<T: NSView>(for type: T.Type, in view: NSView) -> (CALayer, CAKeyframeAnimation)? {
            if view is T, let layer = view.layer,
               let animation = layer.animation(forKey: ContentSlot.revealAnimationKey) as? CAKeyframeAnimation {
                return (layer, animation)
            }
            return view.subviews.lazy.compactMap { layerAnimation(for: type, in: $0) }.first
        }
        func compareFade<T: NSView>(_ type: T.Type, _ label: String, to reference: CAKeyframeAnimation?) -> CAKeyframeAnimation? {
            guard let surface = pathAnimation(), let (layer, fade) = layerAnimation(for: type, in: canvas) else {
                check(false, "\(label): missing native shell or opacity animation"); return nil
            }
            check(abs(shape.convertTime(surface.beginTime, to: nil) - layer.convertTime(fade.beginTime, to: nil)) < 0.000001,
                  "\(label): shell and content used different clocks")
            check(layer.filters?.isEmpty != false, "\(label): expensive reveal filter attached")
            if let reference {
                check(reference.duration == fade.duration && reference.keyTimes == fade.keyTimes
                      && (reference.values as? [NSNumber]) == (fade.values as? [NSNumber]),
                      "\(label): reveal curve differs from the file target")
            }
            return fade
        }
        for style in MotionStyle.allCases {
            for tab in ExpandedTab.allCases {
                check(AppMotion.morph(from: .idle, to: .expanded(tab), style: style)
                    == AppMotion.morph(from: .idle, to: .dropTarget, style: style), "\(tab) / \(style): open spring mismatch")
                check(AppMotion.morph(from: .expanded(tab), to: .idle, style: style)
                    == AppMotion.morph(from: .dropTarget, to: .idle, style: style), "\(tab) / \(style): close spring mismatch")
            }
        }
        model.configure(.init(hoverExpandDelay: 0.25))
        model.send(.fileDragEntered)
        _ = await wait(800) { pathAnimation() != nil }
        let openReference = compareFade(DropZoneContentView.self, "file target open", to: nil)
        check(canvas.compositorOnlyMotion, "file target opened with an extra client frame loop")
        _ = await wait(2000) { pathAnimation() == nil }
        model.send(.fileDragEnded(dropped: false))
        _ = await wait(800) { pathAnimation() != nil }
        let closeReference = compareFade(DropZoneContentView.self, "file target close", to: nil)
        _ = await wait(2000) { pathAnimation() == nil }
        for tab in ExpandedTab.allCases {
            model.send(.selectTab(tab))
            model.send(.pointerEntered)
            await nextMainTurn {
                self.check(model.presentation == .peek(nil) && pathAnimation() == nil,
                           "\(tab): hover preview introduced a separate bounce")
            }
            _ = await wait(1700) { model.presentation == .expanded(tab) && pathAnimation() != nil }
            _ = compareFade(ExpandedContentView.self, "\(tab) open", to: openReference)
            check(canvas.compositorOnlyMotion, "\(tab): open ran a duplicate canvas frame loop")
            _ = await wait(2600) { pathAnimation() == nil }
            model.send(.pointerExited)
            await nextMainTurn {
                self.check(model.presentation == .expanded(tab) && pathAnimation() == nil,
                           "\(tab): a separate shrink started during the pointer-exit grace")
            }
            _ = await wait(800) { pathAnimation() != nil }
            _ = compareFade(ExpandedContentView.self, "\(tab) close", to: closeReference)
            let closed = await wait(2600) { pathAnimation() == nil && shape.path?.boundingBoxOfPath == park }
            check(closed, "\(tab): close did not settle at the notch")
        }
        model.cancelPendingEffects()
        let result = try! JSONSerialization.data(withJSONObject: ["checks": checks, "failures": failures], options: [.prettyPrinted, .sortedKeys])
        try! result.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
        print("\(checks) uniform-motion checks, \(failures.count) failures")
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
