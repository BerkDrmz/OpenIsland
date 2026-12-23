import AppKit
import IslandCore

@MainActor enum AppPaths { static let support = FileManager.default.temporaryDirectory }
// Keep both the pasteboard and application-name lookup controlled. The production
// source still performs the real changeCount check and attribution logic.
final class NSRunningApplication: @unchecked Sendable {
    let name: String?
    let bundleIdentifier: String?
    var nameQueries = 0
    init(_ name: String?, bundleIdentifier: String? = nil) { self.name = name; self.bundleIdentifier = bundleIdentifier }
    var localizedName: String? { nameQueries += 1; return name }
}
@MainActor final class NSWorkspace {
    static let shared = NSWorkspace()
    nonisolated static let didActivateApplicationNotification = Notification.Name("ClipboardCheck.didActivate")
    nonisolated static let applicationUserInfoKey = "application"
    let notificationCenter = NotificationCenter()
    var frontmostApplication: NSRunningApplication? = NSRunningApplication("Synthetic source")
}
func AXIsProcessTrusted() -> Bool { false }
// Clipboard contents are controlled: this test never reads/writes the user's pasteboard.
@MainActor final class NSPasteboard {
    typealias PasteboardType = AppKit.NSPasteboard.PasteboardType
    typealias Name = AppKit.NSPasteboard.Name
    static let general = NSPasteboard()
    private(set) var releases = 0
    init() {}
    init(name: Name) {}
    func releaseGlobally() { releases += 1 }
    var changeCount = 0
    enum AccessBehavior { case `default`, ask, alwaysAllow, alwaysDeny }
    var accessBehavior: AccessBehavior = .alwaysAllow
    var types: [PasteboardType]? = [.string]
    var value: String?
    var blobs: [PasteboardType: Data] = [:]
    private(set) var contentReads = 0
    func clearContents() { value = nil; blobs = [:]; changeCount += 1 }
    func setString(_ value: String, forType: PasteboardType) { self.value = value; changeCount += 1 }
    func setData(_ data: Data, forType type: PasteboardType) { blobs[type] = data; changeCount += 1 }
    func writeObjects(_ objects: [NSURL]) { changeCount += 1 }
    func readObjects(forClasses: [AnyClass], options: [AppKit.NSPasteboard.ReadingOptionKey: Any]) -> [Any]? { nil }
    func string(forType: PasteboardType) -> String? { contentReads += 1; return value }
    func data(forType type: PasteboardType) -> Data? { contentReads += 1; return blobs[type] }
}

@main struct ClipboardCheck {
    @MainActor static func main() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let injected = NSPasteboard(name: .init("ClipboardCheck.private-fixture"))
        var injectedHistory: ClipboardHistory? = ClipboardHistory(storeURL: folder.appendingPathComponent("injected.json"), pasteboard: injected)
        weak let releasedHistory = injectedHistory
        injectedHistory = nil
        precondition(releasedHistory == nil && injected.releases == 0,
                     "ClipboardHistory must not release an injected/caller-owned pasteboard")
        checkRefreshQueries(in: folder)
        let store = folder.appendingPathComponent("clipboard.json")
        let history = ClipboardHistory(storeURL: store)
        let first = ClipItem(content: .text("first synthetic entry"), date: Date(), sourceApp: "test")
        let second = ClipItem(content: .text("second synthetic entry"), date: Date(), sourceApp: "test")
        history.copy(first)
        let initial = history.items
        history.flush()
        let saved = try Data(contentsOf: store)
        let sentinelDate = Date(timeIntervalSince1970: 1000)
        try FileManager.default.setAttributes([.modificationDate: sentinelDate], ofItemAtPath: store.path)
        for _ in 0..<1000 { history.copy(history.items[0]) }
        precondition(history.items == initial && NSPasteboard.general.value == "first synthetic entry")
        history.flush()
        let afterRecopies = try Data(contentsOf: store)
        precondition(afterRecopies == saved)
        let modification = try FileManager.default.attributesOfItem(atPath: store.path)[.modificationDate] as! Date
        precondition(modification == sentinelDate, "Repeated head copy rewrote disk")
        history.copy(second)
        precondition(history.items.count == 2)
        history.copy(first)
        precondition(history.items.map(\.id) == [first.id, second.id], "Promotion rebuilt existing row identity")
        precondition(history.items[0].date >= first.date && history.items[0].sourceApp == "test")
        history.flush()
        let mode = try FileManager.default.attributesOfItem(atPath: store.path)[.posixPermissions] as! Int
        precondition(mode == 0o600, "Clipboard history must be readable by the user only")
        let reloaded = ClipboardHistory(storeURL: store)
        precondition(reloaded.items == history.items, "Persistence no longer preserves ordering/contents")
        history.limit = 2
        history.copy(ClipItem(content: .text("third synthetic entry"), date: Date(), sourceApp: "test"))
        precondition(history.items.count == 2 && history.items[1].id == first.id)
        history.limit = 1
        history.copy(history.items[0])
        precondition(history.items.count == 1, "Reduced limit was ignored by deduplication")
        history.copy(first)
        history.remove(history.items[0])
        precondition(history.items.isEmpty)
        history.copy(second)
        history.clear()
        precondition(history.items.isEmpty)
        checkPinsAndExclusions(in: folder)
        checkFullSizeImages(in: folder)
        print("PASS Clipboard: 1000 head recopies / 0 history changes / 0 disk writes; actual copy still updates pasteboard; promotion keeps row identity, order and limit; persistence/remove/clear preserved")
    }

    @MainActor private static func checkPinsAndExclusions(in folder: URL) {
        let store = folder.appendingPathComponent("rules.json"), board = NSPasteboard()
        let history = ClipboardHistory(storeURL: store, pasteboard: board)
        history.limit = 2
        let pinned = ClipItem(content: .text("pinned"), date: Date(), sourceApp: nil)
        history.copy(pinned)
        history.togglePin(history.items[0])
        for index in 0..<10 { history.copy(ClipItem(content: .text("loose \(index)"), date: Date(), sourceApp: nil)) }
        precondition(history.items.count == 3 && history.items[0].id == pinned.id, "Pinned entry was evicted by the limit")
        history.clear()
        precondition(history.items.map(\.id) == [pinned.id], "Clearing removed the pinned entry")
        history.flush()
        precondition(ClipboardHistory(storeURL: store).items.first?.isPinned == true, "Pin was not persisted")

        let vault = NSRunningApplication("Vault", bundleIdentifier: "test.vault")
        NSWorkspace.shared.frontmostApplication = vault
        history.excludedBundleIDs = ["test.vault"]
        history.start()
        defer { history.stop(); NSWorkspace.shared.frontmostApplication = NSRunningApplication("Synthetic source") }
        let reads = board.contentReads
        board.setString("secret", forType: .string)
        history.refresh()
        precondition(board.contentReads == reads && history.items.count == 1, "Content of an excluded app was read")

        // An unreadable history is set aside, never overwritten.
        let broken = folder.appendingPathComponent("broken.json")
        try! Data("{not json".utf8).write(to: broken)
        let recovered = ClipboardHistory(storeURL: broken)
        recovered.copy(pinned)
        recovered.flush()
        precondition((try? String(contentsOf: folder.appendingPathComponent("broken-okunamayan.json"), encoding: .utf8)) == "{not json",
                     "Unreadable history was lost")
        print("PASS Clipboard rules: pin survives limit, clear and relaunch; excluded app content is never read; unreadable file is kept")
    }

    /// 3000 × 2000 pixels: the copy put back must be byte-identical to the original PNG.
    @MainActor private static func checkFullSizeImages(in folder: URL) {
        let store = folder.appendingPathComponent("pictures.json"), board = NSPasteboard()
        func png(_ width: Int, _ height: Int, _ red: CGFloat) -> Data {
            let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                          hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            bitmap.setColor(NSColor(srgbRed: red, green: 0.5, blue: 0.2, alpha: 1), atX: 1, y: 1)
            return bitmap.representation(using: .png, properties: [:])!
        }
        func wait(_ condition: () -> Bool) {
            for _ in 0..<500 where !condition() { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
            precondition(condition(), "Timed out")
        }
        let original = png(3000, 2000, 0.9)
        let history = ClipboardHistory(storeURL: store, pasteboard: board)
        history.start()
        defer { history.stop() }
        board.types = [.png]
        board.clearContents()
        board.setData(original, forType: .png)
        history.refresh()
        wait { history.items.count == 1 }
        guard case .image(let image) = history.items[0].content else { preconditionFailure("Image was not captured") }
        precondition(image.width == 3000 && image.height == 2000 && history.thumbnail(for: image) != nil)
        board.clearContents()
        precondition(history.copy(history.items[0]) && board.blobs[.png] == original, "Copied-back image is not the original")
        // The source's TIFF is stored losslessly at full size.
        let tiff = NSBitmapImageRep(data: png(2560, 1440, 0.1))!.tiffRepresentation!
        board.types = [.tiff]
        board.clearContents()
        board.setData(tiff, forType: .tiff)
        history.refresh()
        wait { history.items.count == 2 }
        guard case .image(let second) = history.items[0].content else { preconditionFailure() }
        precondition(second.width == 2560 && second.height == 1440)
        history.flush()
        let reloaded = ClipboardHistory(storeURL: store, pasteboard: board)
        precondition(reloaded.items == history.items && reloaded.copy(reloaded.items[1]) && board.blobs[.png] == original,
                     "Images did not survive a relaunch at full size")
        history.clear()
        history.flush()
        let left = (try? FileManager.default.contentsOfDirectory(atPath: history.images.folder.path)) ?? []
        precondition(left.isEmpty, "Cleared images stayed on disk: \(left)")
        print("PASS Clipboard images: 3000×2000 PNG returns byte-identical, also after relaunch; TIFF kept at full size; clearing removes the files")
    }

    @MainActor private static func checkRefreshQueries(in folder: URL) {
        let application = NSWorkspace.shared.frontmostApplication!
        let history = ClipboardHistory(storeURL: folder.appendingPathComponent("refresh.json"))
        history.start()
        defer { history.stop() }
        application.nameQueries = 0
        for _ in 0..<1000 { history.refresh() }
        precondition(application.nameQueries == 0 && history.items.isEmpty,
                     "Unchanged clipboard refresh must not query the frontmost application's name")
        NSPasteboard.general.setString("new synthetic clipboard", forType: .string)
        history.refresh()
        precondition(application.nameQueries == 1 && history.items[0].sourceApp == "Synthetic source",
                     "A real change must still resolve and preserve the source application")
        for _ in 0..<1000 { history.refresh() }
        precondition(application.nameQueries == 1 && history.items.count == 1)

        let next = NSRunningApplication("Next synthetic app")
        NSPasteboard.general.setString("copied before switching", forType: .string)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didActivateApplicationNotification,
                                                   object: nil, userInfo: [NSWorkspace.applicationUserInfoKey: next])
        precondition(history.items[0].sourceApp == "Synthetic source" && application.nameQueries == 1,
                     "Activation must preserve the previous app attribution without a fresh lookup")
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didActivateApplicationNotification,
                                                   object: nil)
        NSPasteboard.general.setString("unknown previous source", forType: .string)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didActivateApplicationNotification,
                                                   object: nil, userInfo: [NSWorkspace.applicationUserInfoKey: next])
        precondition(history.items[0].sourceApp == nil && application.nameQueries == 1,
                     "Explicit nil previous source must remain nil, not fall back to the current app")
        history.stop()
        NSPasteboard.general.setString("after stop", forType: .string)
        let stoppedItems = history.items
        history.refresh()
        precondition(history.items == stoppedItems && application.nameQueries == 1)
        print("PASS Clipboard refresh: 2000 unchanged checks / 0 extra app-name queries; changed content resolves once; activation and nil attribution preserved; stopped history stays inactive")
    }
}
