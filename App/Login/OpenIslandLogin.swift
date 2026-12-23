import AppKit
import os

// Oturum başına tek istek. Ana uygulamayı launchd'nin ömrüne bağlama:
// kullanıcı erken başlatmayı kapattığında ada çalışmaya devam etmeli.
@main
enum OpenIslandLogin {
    static func owner(of executable: URL, identifier: String) -> URL? {
        let app = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard app.pathExtension == "app",
              executable.path == app.appendingPathComponent("Contents/Helpers/OpenIslandLogin").path,
              let bundle = Bundle(url: app), bundle.bundleIdentifier == identifier,
              let target = bundle.executableURL,
              target.path == app.appendingPathComponent("Contents/MacOS/OpenIsland").path,
              FileManager.default.isExecutableFile(atPath: target.path) else { return nil }
        return app
    }

    @MainActor static func main() async {
        let logger = Logger(subsystem: "io.github.openisland", category: "lifecycle")
        #if LOGIN_FIXTURE
        let id = "io.github.openisland.validation.login-fixture"
        #else
        let id = "io.github.openisland.OpenIsland"
        #endif
        var count: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &count)
        var buffer = [CChar](repeating: 0, count: Int(count))
        guard _NSGetExecutablePath(&buffer, &count) == 0 else { exit(1) }
        let path = buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        guard let app = owner(of: URL(fileURLWithPath: path).resolvingSymlinksInPath(), identifier: id)
        else { exit(1) }

        // Kayıt anında da çağrılır. Açık uygulamaya reopen göndermek Ayarlar'ı açardı.
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: { !$0.isTerminated })
        else { return }
        let options = NSWorkspace.OpenConfiguration()
        options.activates = false
        options.promptsUserIfNeeded = false
        options.addsToRecentItems = false
        options.createsNewApplicationInstance = false
        options.arguments = ["--openisland-early-login"]
        logger.notice("early-login: oturum başlatıcısı uygulamayı istedi")
        do {
            _ = try await NSWorkspace.shared.openApplication(at: app, configuration: options)
        } catch {
            logger.error("early-login: başlatılamadı, kod=\((error as NSError).code)")
            exit(1)
        }
    }
}
