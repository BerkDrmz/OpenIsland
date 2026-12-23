import Foundation

/// Kullanıcı verisini kaybetmeden okuma/yazma kuralları (not, başlatıcı, pano, odak geçmişi).
public enum SafeStorage {
    /// Diskteki dosyanın durumu. "Yok" ile "okunamadı" ayrıdır: ikincisinin üzerine yazmak veri kaybıdır.
    public enum Loaded<Value> {
        case missing
        case value(Value)
        case unreadable

        public var value: Value? { if case .value(let value) = self { value } else { nil } }
        public var isUnreadable: Bool { if case .unreadable = self { true } else { false } }
    }

    public static func loadText(at url: URL) -> Loaded<String> {
        guard exists(url) else { return .missing }
        if let text = try? String(contentsOf: url, encoding: .utf8) { return .value(text) }
        // Başka bir düzenleyici dosyayı BOM'lu UTF-16 olarak kaydetmiş olabilir; tahmine dayalı kodlama denenmez.
        guard let data = try? Data(contentsOf: url), data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]),
              let text = String(data: data, encoding: .utf16) else { return .unreadable }
        return .value(text)
    }

    public static func loadJSON<Value: Decodable>(_ type: Value.Type, at url: URL) -> Loaded<Value> {
        guard exists(url) else { return .missing }
        guard let data = try? Data(contentsOf: url), let value = try? JSONDecoder().decode(type, from: data) else { return .unreadable }
        return .value(value)
    }

    /// Okunamayan dosyayı aynı klasörde yeni bir adla kenara alır. `false` dönerse üzerine yazılmamalıdır.
    public static func setAside(_ url: URL) -> Bool {
        guard exists(url) else { return true }
        let folder = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        for index in 1...999 {
            let name = base + "-okunamayan" + (index == 1 ? "" : "-\(index)") + (ext.isEmpty ? "" : "." + ext)
            let target = folder.appendingPathComponent(name)
            if exists(target) { continue }
            return (try? FileManager.default.moveItem(at: url, to: target)) != nil
        }
        return false
    }

    /// Yalnız kullanıcının okuyabildiği (0600) dosyayı atomik yazar: içerik hiçbir anda geniş izinle görünmez.
    @discardableResult
    public static func writePrivate(_ data: Data, to url: URL) -> Bool {
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return false }
        guard rename(temporary.path, url.path) == 0 else {
            try? FileManager.default.removeItem(at: temporary)
            return false
        }
        return true
    }

    private static func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
}

/// Diske yazma işini ana iş parçacığından alır ve birleştirir: sırada bekleyen iş varken gelen yenisi onun yerine geçer.
/// Zamanlayıcı yoktur; iş gelmedikçe hiçbir şey çalışmaz.
public final class CoalescedWriter: @unchecked Sendable {
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var pending: (@Sendable () -> Void)?
    private var isScheduled = false

    public init(label: String) { queue = DispatchQueue(label: label, qos: .utility) }

    public func submit(_ work: @escaping @Sendable () -> Void) {
        lock.lock()
        pending = work
        let schedule = !isScheduled
        isScheduled = true
        lock.unlock()
        if schedule { queue.async { [self] in drain() } }
    }

    /// Bekleyen yazma biter bitmez döner (uygulama kapanırken).
    public func flush() { queue.sync { drain() } }

    private func drain() {
        lock.lock()
        let work = pending
        pending = nil
        isScheduled = false
        lock.unlock()
        work?()
    }
}
