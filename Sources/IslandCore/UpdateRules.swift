import Foundation

/// Güncelleme denetiminin saf kuralları: sürüm karşılaştırma, GitHub yanıtını okuma, ne zaman bakılacağı.
public enum UpdateRules {
    public struct Release: Equatable, Sendable {
        public let version: String
        public let page: URL
    }

    public static let interval: TimeInterval = 24 * 3600
    public static let endpoint = URL(string: "https://api.github.com/repos/BerkDrmz/OpenIsland/releases/latest")!
    private static let pagePrefix = "/BerkDrmz/OpenIsland/releases/"

    /// "v1.2.0" → [1, 2, 0]; sayı olmayan bir parça varsa `nil` (ön sürümler yükseltme sayılmaz).
    public static func components(_ version: String) -> [Int]? {
        let text = version.trimmingCharacters(in: .whitespaces)
        let parts = (text.first == "v" || text.first == "V" ? String(text.dropFirst()) : text).split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count) else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard part.count <= 6, part.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(part) else { return nil }
            numbers.append(number)
        }
        return numbers
    }

    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        guard var a = components(candidate), var b = components(current) else { return false }
        while a.count < b.count { a.append(0) }
        while b.count < a.count { b.append(0) }
        return b.lexicographicallyPrecedes(a)
    }

    /// Yalnız bu projenin GitHub sayfasını gösteren, taslak ya da ön sürüm olmayan yayın kabul edilir.
    public static func release(from data: Data) -> Release? {
        struct Payload: Decodable {
            let tag_name: String
            let html_url: String
            let draft: Bool?
            let prerelease: Bool?
        }
        guard data.count < 1 << 20, let payload = try? JSONDecoder().decode(Payload.self, from: data),
              payload.draft != true, payload.prerelease != true, let numbers = components(payload.tag_name),
              let page = URL(string: payload.html_url), page.scheme == "https", page.host == "github.com",
              page.path.lowercased().hasPrefix(pagePrefix.lowercased()) else { return nil }
        return Release(version: numbers.map(String.init).joined(separator: "."), page: page)
    }

    /// Son denetimden bir gün geçtiyse. Saat geri alınmışsa (gelecekteki kayıt) yeniden bakılır.
    public static func isDue(last: Date?, now: Date) -> Bool {
        guard let last else { return true }
        return last > now || now.timeIntervalSince(last) >= interval
    }
}
