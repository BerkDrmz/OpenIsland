import AppKit
import IslandCore

/// GitHub'daki son sürüme bakar. İndirme ve kurma yapmaz: yeni sürümün sayfasını açar.
///
/// Zamanlayıcı yoktur: açılışta ve uyanmada, son bakıştan bir gün geçtiyse tek istek gider (ayar açıksa) ya da kullanıcı
/// "Şimdi denetle"ye basınca. İstek yalnız herkese açık adrese gider; kimlik, çerez ya da kullanım bilgisi taşımaz.
@MainActor
@Observable
final class UpdateChecker {
    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(UpdateRules.Release)
        case failed
    }

    private(set) var state: State = .idle

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let fetch: @Sendable (URLRequest) async throws -> (Data, Int)
    @ObservationIgnored let currentVersion: String
    @ObservationIgnored private var task: Task<Void, Never>?
    private static let lastCheckKey = "lastUpdateCheck"

    init(defaults: UserDefaults = Preferences.runtimeDefaults,
         currentVersion: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0",
         fetch: @escaping @Sendable (URLRequest) async throws -> (Data, Int) = UpdateChecker.download) {
        self.defaults = defaults
        self.currentVersion = currentVersion
        self.fetch = fetch
    }

    func checkIfDue(enabled: Bool) {
        guard enabled, UpdateRules.isDue(last: defaults.object(forKey: Self.lastCheckKey) as? Date, now: Date()) else { return }
        checkNow()
    }

    func checkNow() {
        guard task == nil else { return }
        state = .checking
        var request = URLRequest(url: UpdateRules.endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("OpenIsland", forHTTPHeaderField: "User-Agent")
        task = Task { [weak self, fetch, request] in
            let result = try? await fetch(request)
            guard let self, !Task.isCancelled else { return }
            self.task = nil
            guard let (data, status) = result, status == 200 || status == 404 else { self.state = .failed; return }
            self.defaults.set(Date(), forKey: Self.lastCheckKey)
            // 404: henüz yayımlanmış sürüm yok.
            if status == 200, let release = UpdateRules.release(from: data), UpdateRules.isNewer(release.version, than: self.currentVersion) {
                self.state = .available(release)
            } else {
                self.state = .upToDate
            }
        }
    }

    func openRelease() {
        guard case .available(let release) = state else { return }
        AppHandoff.open(release.page)
    }

    func stop() {
        task?.cancel()
        task = nil
        if state == .checking { state = .idle }
    }

    private nonisolated static func download(_ request: URLRequest) async throws -> (Data, Int) {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
}
