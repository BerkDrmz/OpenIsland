import Foundation

/// Pano geçmişinin saklama süresi. Varsayılan sınırsızdır: kullanıcı seçmeden hiçbir kayıt süreyle silinmez.
public enum ClipboardRetention: String, CaseIterable, Sendable {
    case unlimited, day, week, month

    public var seconds: TimeInterval? {
        switch self {
        case .unlimited: nil
        case .day: 86_400
        case .week: 7 * 86_400
        case .month: 30 * 86_400
        }
    }

    public var title: String {
        switch self {
        case .unlimited: "Sınırsız"
        case .day: "1 gün"
        case .week: "1 hafta"
        case .month: "30 gün"
        }
    }
}

/// Pano geçmişinin saf kuralları: sıralama, sınırlar, süre, arama ve "metin mi görsel mi" kararı.
public enum ClipboardRules {
    public struct Entry: Equatable, Sendable {
        public let id: UUID
        public let date: Date
        public let isPinned: Bool
        /// Diskte yer kaplayan görselin boyutu (metin ve dosyada 0).
        public let imageBytes: Int

        public init(id: UUID, date: Date, isPinned: Bool, imageBytes: Int = 0) {
            self.id = id; self.date = date; self.isPinned = isPinned; self.imageBytes = imageBytes
        }
    }

    /// Tek görselin (kodlanmış) ve tüm görsellerin üst sınırı.
    public static let maxImageBytes = 64 << 20
    public static let maxTotalImageBytes = 256 << 20

    /// Sabitlenenler üstte; her grupta en yeni önce.
    public static func ordered(_ entries: [Entry]) -> [UUID] {
        entries.sorted { $0.isPinned != $1.isPinned ? $0.isPinned : $0.date > $1.date }.map(\.id)
    }

    /// Silinecek kayıtlar: süresi dolan, sayı sınırını aşan ve görsel bütçesini aşanlar. Sabitlenen kayıt asla silinmez.
    public static func evicted(_ entries: [Entry], limit: Int, retention: ClipboardRetention, now: Date,
                               imageBudget: Int = maxTotalImageBytes) -> Set<UUID> {
        var removed = Set<UUID>()
        let loose = entries.filter { !$0.isPinned }.sorted { $0.date > $1.date }
        var kept = 0
        var bytes = entries.filter(\.isPinned).reduce(0) { $0 + $1.imageBytes }
        for (index, entry) in loose.enumerated() {
            let expired = retention.seconds.map { now.timeIntervalSince(entry.date) >= $0 } ?? false
            // En yeni görsel her zaman kalır: az önce kopyalanan resim bütçe yüzünden kaybolmaz.
            let overBudget = entry.imageBytes > 0 && index > 0 && bytes + entry.imageBytes > imageBudget
            if expired || kept >= limit || overBudget { removed.insert(entry.id); continue }
            kept += 1
            bytes += entry.imageBytes
        }
        return removed
    }

    /// Bir sonraki süre dolumu (tek seferlik görev için); süre sınırı yoksa `nil`.
    public static func nextExpiry(_ entries: [Entry], retention: ClipboardRetention) -> Date? {
        guard let seconds = retention.seconds else { return nil }
        return entries.lazy.filter { !$0.isPinned }.map(\.date).min().map { $0.addingTimeInterval(seconds) }
    }

    /// Büyük/küçük harf, aksan ve ı/i ayrımı olmadan arar; boşlukla ayrılan her sözcük geçmelidir.
    public static func matches(query: String, in text: String) -> Bool {
        let words = normalized(query).split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return true }
        let haystack = normalized(String(text.prefix(searchPrefix)))
        return words.allSatisfy { haystack.contains($0) }
    }

    /// Çok uzun metinde yalnız baş kısım aranır (tuş başına iş sınırlı kalsın).
    public static let searchPrefix = 20_000

    public static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US"))
            .replacingOccurrences(of: "ı", with: "i")
    }

    /// Panoda hem metin hem görsel varsa hangisi saklanır? Tarayıcının "Görseli Kopyala"sı görselin adresini de metin
    /// olarak ekler: tek bir bağlantı görseldir. Tablo/belge uygulamaları metnin yanına önizleme resmi koyar: metin kazanır.
    public static func prefersImage(over text: String?) -> Bool {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return true }
        guard !trimmed.contains(where: \.isWhitespace) else { return false }
        return ["http://", "https://", "data:image/", "blob:", "file://"].contains { trimmed.lowercased().hasPrefix($0) }
    }

    /// Kaynak uygulamanın dosyayla birlikte görsel verisi de sunduğu ve dosyanın geçici bir yerde olduğu durum
    /// (ekran görüntüsü araçları): dosya birazdan silineceği için görselin kendisi saklanır.
    public static func isTemporaryLocation(_ path: String) -> Bool {
        let path = path.hasPrefix("/private/") ? String(path.dropFirst("/private".count)) : path
        return path.hasPrefix("/var/folders/") || path.hasPrefix("/tmp/") || path.contains("/Library/Caches/")
            || (path.contains("/Library/Containers/") && path.contains("/tmp/"))
    }

    public enum TextKind: Equatable, Sendable { case link, code, plain }

    /// Satır simgesi için kaba tür: tek parça web adresi, kod parçası ya da düz metin. Yalnız baş kısma bakılır.
    public static func kind(of text: String) -> TextKind {
        let head = String(text.prefix(600)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !head.isEmpty else { return .plain }
        let lower = head.lowercased()
        if !head.contains(where: \.isWhitespace), lower.hasPrefix("http://") || lower.hasPrefix("https://") { return .link }
        let openers = ["let ", "var ", "func ", "import ", "const ", "class ", "struct ", "def ", "return ", "public ", "private ",
                       "#include", "#!/", "select ", "<div", "<html", "<?xml", "git ", "sudo ", "npm ", "cd ", "$ "]
        let marks = ["{", "}", "();", ");", "()", "=>", "->", "==", " = ", "</", "/>", "::", "&&", "||", "[\""]
        let score = marks.reduce(0) { $0 + (head.contains($1) ? 1 : 0) } + (openers.contains { lower.hasPrefix($0) } ? 1 : 0)
        return score >= 2 ? .code : .plain
    }

    /// "şimdi", "4 dk", "3 sa", "2 gün".
    public static func age(of date: Date, now: Date) -> String {
        let seconds = max(now.timeIntervalSince(date), 0)
        switch seconds {
        case ..<60: return "şimdi"
        case ..<3600: return "\(Int(seconds / 60)) dk"
        case ..<86_400: return "\(Int(seconds / 3600)) sa"
        default: return "\(Int(seconds / 86_400)) gün"
        }
    }
}
