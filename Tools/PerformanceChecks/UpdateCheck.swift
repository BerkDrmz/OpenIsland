import AppKit
import IslandCore

enum AppPaths { static let isRunningAsBundle = false }
enum LifecycleLog { static func note(_ message: String) {} }
@MainActor enum AppHandoff {
    static var opened: [URL] = []
    static func open(_ url: URL?, fallbackBundleID: String? = nil) { if let url { opened.append(url) } }
}

private actor Server {
    private(set) var requests: [URLRequest] = []
    var reply: (Data, Int)?
    func set(_ reply: (Data, Int)?) { self.reply = reply }
    func answer(_ request: URLRequest) throws -> (Data, Int) {
        requests.append(request)
        guard let reply else { throw URLError(.notConnectedToInternet) }
        return reply
    }
}

/// No network: the service gets its answers from an in-process server.
@main struct UpdateCheck {
    @MainActor static func main() async {
        let suite = "OpenIsland.UpdateCheck.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let server = Server()
        let updates = UpdateChecker(defaults: defaults, currentVersion: "1.0.0", fetch: { try await server.answer($0) })
        func settle() async {
            for _ in 0..<500 where updates.state == .checking { try? await Task.sleep(for: .milliseconds(5)) }
            precondition(updates.state != .checking)
        }
        updates.checkIfDue(enabled: false)
        precondition(updates.state == .idle, "A disabled check must not touch the network")
        updates.checkIfDue(enabled: true)
        await settle()
        precondition(updates.state == .failed)
        let page = "https://github.com/BerkDrmz/OpenIsland/releases/tag/v1.1"
        await server.set((Data("{\"tag_name\":\"v1.1\",\"html_url\":\"\(page)\"}".utf8), 200))
        updates.checkIfDue(enabled: true) // a failed check does not use up the day
        await settle()
        precondition(updates.state == .available(UpdateRules.release(from: Data("{\"tag_name\":\"v1.1\",\"html_url\":\"\(page)\"}".utf8))!))
        updates.openRelease()
        precondition(AppHandoff.opened.map(\.absoluteString) == [page])
        for _ in 0..<1000 { updates.checkIfDue(enabled: true) }
        let count = await server.requests.count
        precondition(count == 2, "More than one check in a day")
        await server.set((Data(), 404))
        for _ in 0..<50 { updates.checkNow() }
        await settle()
        let requests = await server.requests
        precondition(updates.state == .upToDate && requests.count == 3, "Pressing repeatedly must send one request")
        precondition(requests.allSatisfy { $0.url == UpdateRules.endpoint && $0.httpBody == nil
            && Set(($0.allHTTPHeaderFields ?? [:]).keys) == ["Accept", "User-Agent"] }, "The request carries more than it needs")
        print("PASS Updates: off means no request; at most one automatic check a day; failures retry; only the release page is opened; no identifying headers")
    }
}
