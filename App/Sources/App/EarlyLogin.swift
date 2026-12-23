import Foundation
import ServiceManagement

/// Oturum açılışında tek bir yol seçilir. Durum macOS'tan okunur, ikinci bir
/// kalıcı tercih yoktur. Ayar okunurken/kendiliğinden hiçbir kayıt değiştirilmez.
@MainActor
struct EarlyLogin {
    typealias Status = SMAppService.Status
    struct Route {
        let read: () -> Status
        let set: (Bool) throws -> Void
        static func system(_ service: SMAppService) -> Route {
            Route(read: { service.status }, set: {
                if $0 { try service.register() } else { try service.unregister() }
            })
        }
        var registered: Bool {
            let status = read()
            return status == .enabled || status == .requiresApproval
        }
    }

    let standard: Route
    let early: Route
    static let bundled: EarlyLogin? = {
        let file = "io.github.openisland.OpenIsland.EarlyLogin.plist"
        let bundle = Bundle.main
        guard bundle.bundleIdentifier == "io.github.openisland.OpenIsland",
              bundle.bundleURL.pathExtension == "app",
              FileManager.default.isExecutableFile(atPath: bundle.bundleURL.appendingPathComponent("Contents/Helpers/OpenIslandLogin").path),
              FileManager.default.fileExists(atPath: bundle.bundleURL.appendingPathComponent("Contents/Library/LaunchAgents/" + file).path)
        else { return nil }
        return EarlyLogin(standard: .system(.mainApp), early: .system(.agent(plistName: file)))
    }()

    var status: Status {
        let second = early.read()
        if second == .enabled || second == .requiresApproval { return second }
        return standard.read()
    }

    func setEnabled(_ enabled: Bool) throws {
        if enabled {
            if !early.registered && !standard.registered { try standard.set(true) }
        } else {
            if early.registered { try early.set(false) }
            if standard.registered { try standard.set(false) }
        }
    }

    enum ChangeError: Error { case unavailable, rollbackFailed }

    // Önce yeni yolu doğrula. Onay bekliyorsa geçerli başlatmayı kaybetme.
    // Kullanıcı onayladıktan sonra ayarlardan geçişi tamamlayabilir.
    func select(early useEarly: Bool) throws {
        let (target, old) = useEarly ? (early, standard) : (standard, early)
        guard old.registered else { return }
        let added = !target.registered
        if added { try target.set(true) }
        do {
            switch target.read() {
            case .enabled: try old.set(false)
            case .requiresApproval: return
            default: throw ChangeError.unavailable
            }
        } catch {
            if added && target.registered {
                do { try target.set(false) } catch { throw ChangeError.rollbackFailed }
            }
            throw error
        }
    }
}
