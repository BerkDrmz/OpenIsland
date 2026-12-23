import AppKit
import CryptoKit
import ImageIO
import IslandCore
import UniformTypeIdentifiers

/// Pano görselinin kaydı. Özgün (tam boyutlu) görsel diskte durur, bellekte tutulmaz.
struct ClipImage: Equatable, Codable, Sendable {
    /// İçeriğin SHA-256 özetinden türeyen dosya adı: aynı görsel iki kez saklanmaz.
    let file: String
    let width: Int
    let height: Int
    let bytes: Int

    var title: String { "Görsel · \(width) × \(height)" }
    var thumbnailFile: String { (file as NSString).deletingPathExtension + ".thumb.png" }
}

struct ClipItem: Identifiable, Equatable, Codable {
    enum Content: Equatable, Codable {
        case text(String)
        case image(ClipImage)
        case files([URL])
    }

    var id = UUID()
    let content: Content
    var date: Date
    let sourceApp: String?
    var sourceBundleID: String?
    var isPinned = false

    init(id: UUID = UUID(), content: Content, date: Date, sourceApp: String?, sourceBundleID: String? = nil, isPinned: Bool = false) {
        self.id = id
        self.content = content
        self.date = date
        self.sourceApp = sourceApp
        self.sourceBundleID = sourceBundleID
        self.isPinned = isPinned
    }

    /// Önceki sürümün kayıtlarında `sourceBundleID` ve `isPinned` yoktur.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        content = try values.decode(Content.self, forKey: .content)
        date = try values.decode(Date.self, forKey: .date)
        sourceApp = try values.decodeIfPresent(String.self, forKey: .sourceApp)
        sourceBundleID = try values.decodeIfPresent(String.self, forKey: .sourceBundleID)
        isPinned = try values.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
    }

    var isImage: Bool { if case .image = content { true } else { false } }

    var rule: ClipboardRules.Entry {
        let bytes = if case .image(let image) = content { image.bytes } else { 0 }
        return .init(id: id, date: date, isPinned: isPinned, imageBytes: bytes)
    }

    /// Aramada bakılan metin: içerik, dosya adları ve kaynak uygulama.
    func matches(_ query: String) -> Bool {
        let body: String = switch content {
        case .text(let text): String(text.prefix(ClipboardRules.searchPrefix))
        case .image: "görsel resim fotoğraf"
        case .files(let urls): urls.prefix(200).map(\.lastPathComponent).joined(separator: " ") + " dosya"
        }
        return ClipboardRules.matches(query: query, in: (sourceApp ?? "") + " " + body)
    }
}

/// Pano görsellerinin diskteki deposu (`Clipboard/`, yalnız kullanıcı okuyabilir, yedeklemeye girmez). Kodlama, özet ve
/// yazma arka planda, tek sırada yapılır.
final class ClipImageStore: @unchecked Sendable {
    let folder: URL
    private let queue = DispatchQueue(label: "OpenIsland.clipboard.images", qos: .utility)

    init(folder: URL) { self.folder = folder }

    func url(for image: ClipImage) -> URL { folder.appendingPathComponent(image.file) }
    func thumbnailURL(for image: ClipImage) -> URL { folder.appendingPathComponent(image.thumbnailFile) }

    func ingest(_ data: Data, isPNG: Bool, completion: @escaping @MainActor @Sendable (ClipImage?) -> Void) {
        queue.async { [self] in
            let image = autoreleasepool { store(data, isPNG: isPNG) }
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(image) } }
        }
    }

    func delete(_ images: [ClipImage]) {
        guard !images.isEmpty else { return }
        queue.async { [self] in
            for image in images {
                try? FileManager.default.removeItem(at: url(for: image))
                try? FileManager.default.removeItem(at: thumbnailURL(for: image))
            }
        }
    }

    /// Açılışta bir kez: hiçbir kaydın göstermediği (yarım kalmış) görseller silinir.
    func removeOrphans(keeping images: [ClipImage]) {
        let known = Set(images.flatMap { [$0.file, $0.thumbnailFile] })
        queue.async { [self] in
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where !known.contains(name) {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
            }
        }
    }

    func flush() { queue.sync {} }

    /// Özgün piksel, renk profili ve çözünürlük korunur; PNG dışındaki biçim kayıpsız PNG'ye çevrilir.
    private func store(_ data: Data, isPNG: Bool) -> ClipImage? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0 else { return nil }
        let encoded: Data
        if isPNG {
            encoded = data
        } else {
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImageFromSource(destination, source, 0, nil)
            guard CGImageDestinationFinalize(destination) else { return nil }
            encoded = output as Data
        }
        guard encoded.count <= ClipboardRules.maxImageBytes else { return nil }
        let digest = SHA256.hash(data: encoded).map { String(format: "%02x", $0) }.joined()
        let image = ClipImage(file: digest + ".png", width: width, height: height, bytes: encoded.count)
        prepareFolder()
        guard FileManager.default.fileExists(atPath: url(for: image).path) || SafeStorage.writePrivate(encoded, to: url(for: image)) else { return nil }
        if !FileManager.default.fileExists(atPath: thumbnailURL(for: image).path), let thumbnail = Self.thumbnail(of: source) {
            SafeStorage.writePrivate(thumbnail, to: thumbnailURL(for: image))
        }
        return image
    }

    private func prepareFolder() {
        guard !FileManager.default.fileExists(atPath: folder.path) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var folder = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
    }

    /// Satırdaki 30 × 20 pt önizleme için küçük kopya; tam görüntü belleğe açılmaz.
    private static func thumbnail(of source: CGImageSource) -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 128,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
}

/// Pano geçmişi — **yoklamasız, olay güdümlü**.
///
/// NSPasteboard'un public bir değişiklik bildirimi yok. Sürekli `changeCount` yoklamak yerine
/// yalnızca panonun değişmiş olabileceği anlarda tek seferlik kontrol yapılır:
/// 1. Kullanıcı başka bir uygulamaya geçtiğinde (`NSWorkspace.didActivateApplicationNotification`).
/// 2. ⌘C / ⌘X basıldığında (Erişilebilirlik izni varsa). Her tuş vuruşunu dinlememek için yalnızca
///    `flagsChanged` izlenir; ⌘ basılıyken geçici bir `keyDown` izleyicisi kurulur, ⌘ bırakılınca kalkar.
/// 3. Ada genişlediğinde (kullanıcı geçmişe bakmak üzere).
/// Ödünleşim: menüden fareyle "Kopyala" yapılıp aynı uygulamada kalınırsa öğe, bir sonraki uygulama
/// geçişinde veya ada açıldığında yakalanır.
///
/// Gizlilik:
/// - `org.nspasteboard.ConcealedType/TransientType` işaretli içerik (parola yöneticileri) kaydedilmez.
/// - macOS 15.4+ `NSPasteboard.accessBehavior`: kullanıcı panoya erişimi "Asla" yaptıysa izleme durur.
///   Apple'ın pano gizlilik modelinde `changeCount` okumak uyarı tetiklemez, içerik okumak tetikler
///   (kullanıcı "Her zaman izin ver" diyene kadar). macOS 27.2+ "Sor" durumunda içerik arka planda okunmaz
///   (`PasteAccess`): yeni kopya bekletilir, kullanıcı panelden tek seferlik eklemeyi başlatır.
/// - Kullanıcının hariç tuttuğu uygulamalardan kopyalanan içerik hiç okunmaz.
/// - Kayıtlar diskte yalnız kullanıcı tarafından okunabilir (0600); şifrelenmez.
@MainActor
@Observable
final class ClipboardHistory {
    private(set) var items: [ClipItem] = []
    private(set) var isBlockedBySystem = false
    /// macOS 27.2+ "Sor": yeni kopya var ama okumak sistem uyarısı açar; panel kullanıcıya ekleme düğmesi gösterir.
    private(set) var needsPasteAccess = false
    private(set) var isRunning = false
    /// Sabitlenmemiş kayıt sayısı.
    var limit = 40
    /// Bu süreden eski, sabitlenmemiş kayıtlar silinir.
    @ObservationIgnored var retention: ClipboardRetention = .unlimited { didSet { if retention != oldValue { enforceLimits() } } }
    @ObservationIgnored var excludedBundleIDs: Set<String> = []

    struct Source: Equatable {
        var name: String?
        var bundleID: String?

        init(_ application: NSRunningApplication?) {
            name = application?.localizedName
            bundleID = application?.bundleIdentifier
        }
    }

    @ObservationIgnored private var lastChangeCount: Int
    @ObservationIgnored private let pasteboard: NSPasteboard
    @ObservationIgnored private let ownedTestPasteboard: NSPasteboard?
    @ObservationIgnored private var activationObserver: NSObjectProtocol?
    @ObservationIgnored private var modifierMonitor: Any?
    @ObservationIgnored private var shortcutMonitor: Any?
    @ObservationIgnored private var pendingCheck: Task<Void, Never>?
    /// Uygulama geçişinde kopyalama önceki uygulamada yapılmıştır; kaynağı doğru atamak için tutulur.
    @ObservationIgnored private var previousFrontmost = Source(NSWorkspace.shared.frontmostApplication)
    @ObservationIgnored private let storeURL: URL
    /// Görsel kayıtları ayrı dosyadadır: önceki sürüm `clipboard.json`ı okumaya devam edebilir.
    @ObservationIgnored private let imagesURL: URL
    @ObservationIgnored let images: ClipImageStore
    @ObservationIgnored private let writer = CoalescedWriter(label: "OpenIsland.clipboard.save")
    @ObservationIgnored private var pendingSource: Source?
    @ObservationIgnored private var expiryTask: Task<Void, Never>?
    /// İşlenmekte olan görseller; bu sırada silinen dosyalar, aynı görsel yeniden eklenmiş olabileceği için bekletilir.
    @ObservationIgnored private var imagesInFlight = 0
    @ObservationIgnored private var deferredDeletes: [ClipImage] = []
    /// Geçmiş temizlenince işlenmekte olan görsel eklenmez.
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private let thumbnails = NSCache<NSString, NSImage>()

    private static let ignoredTypes: Set<NSPasteboard.PasteboardType> = [
        .init("org.nspasteboard.ConcealedType"),
        .init("org.nspasteboard.TransientType"),
        .init("org.nspasteboard.AutoGeneratedType"),
        .init("com.agilebits.onepassword"),
    ]

    init(storeURL: URL = AppPaths.support.appendingPathComponent("clipboard.json"), pasteboard: NSPasteboard? = nil) {
        let values = ProcessInfo.processInfo.environment
        let resolved: NSPasteboard
        if let pasteboard {
            resolved = pasteboard
            ownedTestPasteboard = nil
        } else if values["OPENISLAND_DIAGNOSTICS"] != nil,
                  values["OPENISLAND_TEST_SUPPORT"] != nil,
                  let suite = values["OPENISLAND_TEST_DEFAULTS"],
                  Bundle.main.bundleIdentifier?.hasPrefix("io.github.openisland.validation.") == true {
            resolved = NSPasteboard(name: .init("OpenIsland.Validation." + suite))
            ownedTestPasteboard = resolved
        } else {
            resolved = .general
            ownedTestPasteboard = nil
        }
        self.pasteboard = resolved
        lastChangeCount = resolved.changeCount
        self.storeURL = storeURL
        let folder = storeURL.deletingLastPathComponent(), base = storeURL.deletingPathExtension().lastPathComponent
        imagesURL = folder.appendingPathComponent(base + "-images.json")
        images = ClipImageStore(folder: folder.appendingPathComponent(base + "-images", isDirectory: true))
        thumbnails.countLimit = 64
        load()
    }

    deinit {
        MainActor.assumeIsolated { ownedTestPasteboard?.releaseGlobally() }
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        lastChangeCount = pasteboard.changeCount
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let activated = Source(note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
            MainActor.assumeIsolated {
                guard let self else { return }
                self.checkNow(source: self.previousFrontmost)
                self.previousFrontmost = activated
            }
        }
        setShortcutMonitoring(AXIsProcessTrusted())
        enforceLimits()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        activationObserver = nil
        setShortcutMonitoring(false)
        pendingCheck?.cancel()
    }

    /// Ada açıldığında veya pano sekmesi gösterildiğinde çağrılır.
    func refresh() {
        guard isRunning else { return }
        checkNow()
    }

    /// Erişilebilirlik izni verildiğinde/geri alındığında koordinatör tarafından çağrılır.
    func setShortcutMonitoring(_ enabled: Bool) {
        if enabled, isRunning, modifierMonitor == nil {
            modifierMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                let commandDown = event.modifierFlags.contains(.command)
                MainActor.assumeIsolated { self?.commandKeyChanged(isDown: commandDown) }
            }
        } else if !enabled {
            if let modifierMonitor { NSEvent.removeMonitor(modifierMonitor) }
            modifierMonitor = nil
            commandKeyChanged(isDown: false)
        }
    }

    private func commandKeyChanged(isDown: Bool) {
        if isDown, shortcutMonitor == nil {
            shortcutMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let key = event.charactersIgnoringModifiers?.lowercased()
                guard key == "c" || key == "x" else { return }
                MainActor.assumeIsolated { self?.scheduleCheckAfterCopy() }
            }
        } else if !isDown, let shortcutMonitor {
            NSEvent.removeMonitor(shortcutMonitor)
            self.shortcutMonitor = nil
        }
    }

    /// Uygulama panoya kısayoldan hemen sonra yazar; kısa, tek seferlik iki kontrol yeterlidir.
    private func scheduleCheckAfterCopy() {
        pendingCheck?.cancel()
        pendingCheck = Task { [weak self] in
            for delay in [0.15, 0.6] {
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                if self?.checkNow() == true { return }
            }
        }
    }

    /// Öğeyi panoya geri koyar; görsel özgün boyutuyla döner. Görsel dosyası silinmişse kayıt kaldırılır, pano değişmez.
    @discardableResult
    func copy(_ item: ClipItem) -> Bool {
        switch item.content {
        case .text(let text):
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
        case .image(let image):
            guard let data = try? Data(contentsOf: images.url(for: image), options: .mappedIfSafe) else {
                remove(item)
                return false
            }
            pasteboard.clearContents()
            pasteboard.setData(data, forType: .png)
        case .files(let urls):
            pasteboard.clearContents()
            pasteboard.writeObjects(urls.map { $0 as NSURL })
        }
        lastChangeCount = pasteboard.changeCount // kendi yazdığımızı yeni öğe sayma
        promote(item)
        return true
    }

    func remove(_ item: ClipItem) { replaceItems(items.filter { $0.id != item.id }) }

    /// Sabitlenenler kalır.
    func clear() {
        generation &+= 1
        replaceItems(items.filter(\.isPinned))
    }

    var hasUnpinned: Bool { items.contains { !$0.isPinned } }

    /// Sabitlenen kayıt üstte durur; sayı ve süre sınırına girmez.
    func togglePin(_ item: ClipItem) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        var updated = items
        updated[index].isPinned.toggle()
        replaceItems(updated)
    }

    /// Satır önizlemesi (küçük kopya); ilk gösterimde diskten okunur.
    func thumbnail(for image: ClipImage) -> NSImage? {
        let key = image.file as NSString
        if let cached = thumbnails.object(forKey: key) { return cached }
        guard let loaded = NSImage(contentsOf: images.thumbnailURL(for: image)) else { return nil }
        thumbnails.setObject(loaded, forKey: key)
        return loaded
    }

    /// Bekleyen kayıt diske iner (uygulama kapanırken).
    func flush() {
        images.flush()
        writer.flush()
    }

    // MARK: - Private

    /// `true` dönerse yeni bir değişiklik bulundu.
    @discardableResult
    private func checkNow(source: @autoclosure () -> Source = Source(NSWorkspace.shared.frontmostApplication)) -> Bool {
        guard pasteboard.changeCount != lastChangeCount else { return false }
        lastChangeCount = pasteboard.changeCount
        // Opening an unchanged history must not fetch LaunchServices application metadata.
        capture(from: pasteboard, source: source())
        return true
    }

    /// Bekleyen kopyayı kullanıcı isteğiyle okur; macOS 27.2+ "Sor" durumunda sistem uyarısını bu okuma açar.
    func addPendingCopy() {
        guard needsPasteAccess else { return }
        lastChangeCount = pasteboard.changeCount
        capture(from: pasteboard, source: pendingSource, userInitiated: true)
    }

    /// Pano izni değiştiğinde (ör. Ayarlar'da "Her zaman izin ver") bekleyen kopya sessizce alınır.
    func accessChanged() {
        guard needsPasteAccess, PasteAccess.behavior(of: pasteboard) != .ask else { return }
        addPendingCopy()
    }

    /// Kayıpsız adaylar, tercih sırasıyla: özgün PNG, sonra kaynağın sıkıştırılmış biçimi, en son TIFF.
    private static let imageTypes: [NSPasteboard.PasteboardType] = [.png, .init("public.jpeg"), .init("public.heic"), .tiff]
    private static let maxRawImageBytes = 512 << 20

    private func capture(from pasteboard: NSPasteboard, source: Source?, userInitiated: Bool = false) {
        // Hariç tutulan uygulamanın içeriği okunmaz, bekletilmez.
        if let bundleID = source?.bundleID, excludedBundleIDs.contains(bundleID) {
            needsPasteAccess = false
            pendingSource = nil
            return
        }
        let access = PasteAccess.behavior(of: pasteboard)
        isBlockedBySystem = access == .denied
        needsPasteAccess = access == .ask && !userInitiated
        pendingSource = needsPasteAccess ? source : nil
        if isBlockedBySystem || needsPasteAccess { return }
        guard let types = pasteboard.types, Self.ignoredTypes.isDisjoint(with: types) else { return }

        let imageType = Self.imageTypes.first(where: types.contains)
        let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !files.isEmpty, !(imageType != nil && files.count == 1 && ClipboardRules.isTemporaryLocation(files[0].path)) {
            promote(ClipItem(content: .files(files), date: Date(), sourceApp: source?.name, sourceBundleID: source?.bundleID))
            return
        }
        let text = pasteboard.string(forType: .string)
        if let imageType, ClipboardRules.prefersImage(over: text), let data = pasteboard.data(forType: imageType),
           data.count <= Self.maxRawImageBytes {
            captureImage(data, isPNG: imageType == .png, source: source)
        } else if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            promote(ClipItem(content: .text(text), date: Date(), sourceApp: source?.name, sourceBundleID: source?.bundleID))
        }
    }

    /// Görsel arka planda saklanır; sırası kopyalandığı ana göredir (bu arada kopyalanan metin üstte kalır).
    private func captureImage(_ data: Data, isPNG: Bool, source: Source?) {
        let date = Date(), token = generation
        imagesInFlight += 1
        images.ingest(data, isPNG: isPNG) { [weak self] image in
            guard let self else { return }
            self.imagesInFlight -= 1
            if let image {
                if token == self.generation {
                    self.promote(ClipItem(content: .image(image), date: date, sourceApp: source?.name, sourceBundleID: source?.bundleID),
                                 at: date)
                } else {
                    self.deferredDeletes.append(image)
                }
            }
            self.deleteUnreferenced([])
        }
    }

    private func promote(_ item: ClipItem, at date: Date = Date()) {
        // Recopying the current entry changes neither ordering nor visible content. Keep the
        // existing row (and its copy confirmation) instead of rebuilding it and rewriting disk.
        let existing = items.first { $0.content == item.content }
        if let existing, existing.sourceApp == item.sourceApp, items.count <= limit,
           !items.contains(where: { $0.date > existing.date }) { return }
        var updated = items.filter { $0.content != item.content }
        updated.insert(ClipItem(id: existing?.id ?? item.id, content: item.content, date: date, sourceApp: item.sourceApp,
                                sourceBundleID: item.sourceBundleID, isPinned: existing?.isPinned ?? item.isPinned), at: 0)
        replaceItems(updated)
    }

    /// Süre dolumu, sayı sınırı ve görsel bütçesi. Yoklama yok: bir sonraki dolum için tek seferlik görev kurulur.
    private func enforceLimits() { replaceItems(items) }

    private func replaceItems(_ candidate: [ClipItem]) {
        let rules = candidate.map(\.rule)
        let evicted = ClipboardRules.evicted(rules, limit: limit, retention: retention, now: Date())
        let byID = Dictionary(uniqueKeysWithValues: candidate.map { ($0.id, $0) })
        let updated = ClipboardRules.ordered(rules).filter { !evicted.contains($0) }.compactMap { byID[$0] }
        let previous = items
        if updated != previous {
            items = updated
            save()
            deleteUnreferenced(Self.images(in: previous))
        }
        scheduleExpiry()
    }

    private func scheduleExpiry() {
        expiryTask?.cancel()
        expiryTask = nil
        guard let next = ClipboardRules.nextExpiry(items.map(\.rule), retention: retention) else { return }
        let delay = max(next.timeIntervalSinceNow, 1)
        expiryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay), tolerance: .seconds(min(delay * 0.1, 60)))
            guard !Task.isCancelled else { return }
            self?.enforceLimits()
        }
    }

    private static func images(in items: [ClipItem]) -> [ClipImage] {
        items.compactMap { if case .image(let image) = $0.content { image } else { nil } }
    }

    private func deleteUnreferenced(_ candidates: [ClipImage]) {
        deferredDeletes += candidates
        guard imagesInFlight == 0, !deferredDeletes.isEmpty else { return }
        let used = Set(Self.images(in: items).map(\.file))
        let removed = deferredDeletes.filter { !used.contains($0.file) }
        deferredDeletes = []
        removed.forEach { thumbnails.removeObject(forKey: $0.file as NSString) }
        images.delete(removed)
    }

    /// Kodlama ve yazma arka planda, birleştirilerek yapılır.
    private func save() {
        let texts = items.filter { !$0.isImage }, pictures = items.filter(\.isImage)
        let storeURL = storeURL, imagesURL = imagesURL
        writer.submit {
            if let data = try? JSONEncoder().encode(texts) { SafeStorage.writePrivate(data, to: storeURL) }
            if pictures.isEmpty {
                try? FileManager.default.removeItem(at: imagesURL)
            } else if let data = try? JSONEncoder().encode(pictures) {
                SafeStorage.writePrivate(data, to: imagesURL)
            }
        }
    }

    private func load() {
        let texts = SafeStorage.loadJSON([ClipItem].self, at: storeURL)
        let pictures = SafeStorage.loadJSON([ClipItem].self, at: imagesURL)
        if texts.isUnreadable { _ = SafeStorage.setAside(storeURL) }
        if pictures.isUnreadable { _ = SafeStorage.setAside(imagesURL) }
        let saved = (texts.value ?? []) + (pictures.value ?? [])
        let byID = Dictionary(saved.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        items = ClipboardRules.ordered(byID.values.map(\.rule)).compactMap { byID[$0] }
        // Önceki sürüm dosyayı herkesin okuyabileceği izinle yazıyordu.
        if texts.value != nil { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: storeURL.path) }
        if !pictures.isUnreadable { images.removeOrphans(keeping: Self.images(in: items)) }
    }
}
