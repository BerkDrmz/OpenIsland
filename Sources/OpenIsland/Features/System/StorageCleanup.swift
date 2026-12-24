import Darwin
import Foundation

enum StorageCleanup {
    static let target: Int64 = 100_000_000_000
    private static let minimumAge: TimeInterval = 2 * 24 * 60 * 60

    struct Report: Sendable {
        let available: Int64?
        let caches: [Cache]
        let largeFiles: [Item]
    }

    struct Cache: Identifiable, Sendable {
        let name: String
        let bundleID: String?
        let bytes: Int64
        fileprivate let files: [Item]
        var id: String { name }

        fileprivate init(name: String, bundleID: String?, files: [Item]) {
            self.name = name
            self.bundleID = bundleID
            self.files = files
            bytes = files.reduce(0) { $0 + $1.bytes }
        }
    }

    /// Yalnız yolu tutar: önbelleklerde on binlerce dosya olabilir ve her `URL` kendi dosya bilgisi önbelleğini taşır.
    struct Item: Identifiable, Sendable {
        fileprivate let path: String
        let bytes: Int64
        fileprivate let identity: Identity
        var id: String { path }
        var url: URL { URL(fileURLWithPath: path, isDirectory: false) }
    }

    struct Result: Sendable {
        let removed: Int
        let skipped: Int
        let available: Int64?
    }

    enum ArchiveError: LocalizedError {
        case destination, changed, verification

        var errorDescription: String? {
            switch self {
            case .destination: "Harici bir diskte klasör seç."
            case .changed: "Dosya değişti veya artık kullanılamıyor. Listeyi yenile."
            case .verification: "Kopya doğrulanamadı. Kaynak dosya yerinde."
            }
        }
    }

    fileprivate struct Identity: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let size: Int64
        let seconds: Int
        let nanoseconds: Int
        let changeSeconds: Int
        let changeNanoseconds: Int

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            seconds = info.st_mtimespec.tv_sec
            nanoseconds = info.st_mtimespec.tv_nsec
            changeSeconds = info.st_ctimespec.tv_sec
            changeNanoseconds = info.st_ctimespec.tv_nsec
        }
    }

    private struct Source {
        let name: String
        let path: String
        var bundleID: String? = nil
    }

    private static let sources = [
        Source(name: "Chrome önbelleği", path: "Library/Caches/Google/Chrome/Default/Cache/Cache_Data",
               bundleID: "com.google.Chrome"),
        Source(name: "VS Code eklenti paketleri", path: "Library/Application Support/Code/CachedExtensionVSIXs",
               bundleID: "com.microsoft.VSCode"),
        Source(name: "npm indirme önbelleği", path: ".npm/_cacache/content-v2"),
        Source(name: "pip indirme önbelleği", path: "Library/Caches/pip/http-v2"),
        Source(name: "pip önbelleği (~/.cache)", path: ".cache/pip/http-v2"),
    ]

    static func availableBytes(at root: URL = FileManager.default.homeDirectoryForCurrentUser) -> Int64? {
        let attributes = try? FileManager.default.attributesOfFileSystem(forPath: root.path)
        return (attributes?[.systemFreeSize] as? NSNumber)?.int64Value
    }

    static func scan(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                     temporary: URL = FileManager.default.temporaryDirectory,
                     now: Date = .now) -> Report {
        let home = home.resolvingSymlinksInPath()
        var homeInfo = stat()
        guard lstat(home.path, &homeInfo) == 0 else {
            return Report(available: nil, caches: [], largeFiles: [])
        }
        let device = homeInfo.st_dev
        let oldest = now.timeIntervalSince1970 - minimumAge
        let caches = sources.compactMap { source -> Cache? in
            let directory = home.appendingPathComponent(source.path, isDirectory: true).standardizedFileURL
            guard directory.resolvingSymlinksInPath().path == directory.path,
                  let entries = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [], options: [])
            else { return nil }
            var files: [Item] = []
            // Havuz her dosyada boşalır; yoksa bütün geçici nesneler tarama bitene kadar birikir.
            while !Task.isCancelled, autoreleasepool(invoking: {
                guard let url = entries.nextObject() as? URL else { return false }
                let path = url.path
                var info = stat()
                guard lstat(path, &info) == 0 else { return true }
                if info.st_mode & S_IFMT == S_IFDIR {
                    if info.st_dev != device { entries.skipDescendants() }
                } else if !url.lastPathComponent.hasPrefix("index"), let item = inspect(path, device: device),
                          Double(item.identity.seconds) < oldest {
                    files.append(item)
                }
                return true
            }) {}
            return files.isEmpty ? nil : Cache(name: source.name, bundleID: source.bundleID, files: files)
        }.sorted { $0.bytes > $1.bytes }

        let temporaryDirectory = temporary.resolvingSymlinksInPath()
        let reviewDirectories = ["Downloads", "Desktop", "Documents"].map {
            home.appendingPathComponent($0, isDirectory: true)
        } + [temporaryDirectory]
        let largeFiles = reviewDirectories.flatMap { directory in
            guard directory.resolvingSymlinksInPath().path == directory.path else { return [Item]() }
            return (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                options: .skipsHiddenFiles))?.compactMap { url -> Item? in
                if directory == temporaryDirectory, url.pathExtension != "ktrace" { return nil }
                guard let item = inspect(url.path, device: device), item.bytes >= 250_000_000 else { return nil }
                return item
            } ?? []
        }.sorted { $0.bytes > $1.bytes }

        return Report(available: availableBytes(at: home), caches: caches, largeFiles: Array(largeFiles.prefix(8)))
    }

    static func clean(_ caches: [Cache], target: Int64 = StorageCleanup.target,
                      home: URL = FileManager.default.homeDirectoryForCurrentUser,
                      runningBundleIDs: @escaping @Sendable () -> Set<String>) -> Result {
        var removed = 0
        var skipped = 0
        for cache in caches {
            if let bundleID = cache.bundleID, runningBundleIDs().contains(bundleID) {
                skipped += cache.files.count
                continue
            }
            for file in cache.files.sorted(by: { $0.bytes > $1.bytes }) {
                guard let available = availableBytes(at: home), available < target else {
                    return Result(removed: removed, skipped: skipped, available: availableBytes(at: home))
                }
                if remove(file) { removed += 1 } else { skipped += 1 }
            }
        }
        return Result(removed: removed, skipped: skipped, available: availableBytes(at: home))
    }

    static func archive(_ file: Item, to directory: URL) throws {
        let fm = FileManager.default
        let directory = directory.resolvingSymlinksInPath()
        let volume = try directory.resourceValues(forKeys: [.volumeIsLocalKey, .volumeIsInternalKey])
        var directoryInfo = stat()
        guard volume.volumeIsLocal == true, volume.volumeIsInternal == false,
              lstat(directory.path, &directoryInfo) == 0, directoryInfo.st_dev != file.identity.device else {
            throw ArchiveError.destination
        }
        guard inspect(file.path, device: file.identity.device)?.identity == file.identity else {
            throw ArchiveError.changed
        }

        let staging = directory.appendingPathComponent(".OpenIsland-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        let copy = staging.appendingPathComponent(file.url.lastPathComponent)
        let destination = directory.appendingPathComponent(file.url.lastPathComponent)
        try fm.copyItem(at: file.url, to: copy)
        guard fm.contentsEqual(atPath: file.url.path, andPath: copy.path) else { throw ArchiveError.verification }
        try fm.moveItem(at: copy, to: destination)
        guard remove(file) else { throw ArchiveError.changed }
    }

    private static func inspect(_ path: String, device: dev_t) -> Item? {
        var info = stat()
        guard lstat(path, &info) == 0, eligible(info), info.st_dev == device, info.st_blocks > 0 else { return nil }
        return Item(path: path, bytes: info.st_blocks * 512, identity: Identity(info))
    }

    private static func eligible(_ info: stat) -> Bool {
        (info.st_mode & S_IFMT) == S_IFREG && info.st_nlink == 1 && info.st_uid == getuid()
    }

    private static func remove(_ file: Item) -> Bool {
        let parts = file.url.pathComponents.dropFirst()
        guard let name = parts.last else { return false }
        let directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        var parent = open("/", directoryFlags)
        guard parent >= 0 else { return false }
        defer { close(parent) }
        for part in parts.dropLast() {
            let next = openat(parent, part, directoryFlags)
            guard next >= 0 else { return false }
            close(parent)
            parent = next
        }
        var info = stat()
        guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0, eligible(info),
              Identity(info) == file.identity else { return false }
        return unlinkat(parent, name, 0) == 0
    }
}
