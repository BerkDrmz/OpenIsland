import ServiceManagement

@main @MainActor
enum EarlyLoginCheck {
    enum Failure: Error { case denied }
    final class Stub {
        var status: SMAppService.Status
        var approval = false, fail = false
        var writes = 0
        init(_ status: SMAppService.Status) { self.status = status }
        var route: EarlyLogin.Route {
            EarlyLogin.Route(read: { self.status }, set: { enabled in
                self.writes += 1
                if self.fail { throw Failure.denied }
                self.status = enabled ? (self.approval ? .requiresApproval : .enabled) : .notRegistered
            })
        }
    }

    static func main() throws {
        precondition(EarlyLogin.bundled == nil)
        let main = Stub(.enabled), helper = Stub(.notRegistered)
        let login = EarlyLogin(standard: main.route, early: helper.route)
        for _ in 0..<100 { precondition(login.status == .enabled); try login.setEnabled(true) }
        precondition(main.writes == 0 && helper.writes == 0)
        helper.fail = true
        do { try login.select(early: true); fatalError() } catch Failure.denied {}
        precondition(main.status == .enabled && helper.status == .notRegistered)
        helper.fail = false
        main.fail = true
        do { try login.select(early: true); fatalError() } catch Failure.denied {}
        precondition(main.status == .enabled && helper.status == .notRegistered)
        main.fail = false
        helper.approval = true
        try login.select(early: true)
        precondition(main.status == .enabled && login.status == .requiresApproval)
        try login.select(early: false)
        precondition(main.status == .enabled && helper.status == .notRegistered)
        try login.select(early: true)
        helper.status = .enabled
        try login.select(early: true)
        precondition(main.status == .notRegistered && helper.status == .enabled)
        helper.approval = false
        try login.select(early: false)
        precondition(main.status == .enabled && helper.status == .notRegistered)
        try login.select(early: true)
        precondition(main.status == .notRegistered && helper.status == .enabled)
        try login.setEnabled(false)
        precondition(!main.route.registered && !helper.route.registered)
        try login.select(early: true)
        precondition(!main.route.registered && !helper.route.registered)
        try login.setEnabled(true)
        precondition(main.status == .enabled && helper.status == .notRegistered)
        print("PASS: no-op reads, failure rollback, approval, cancellation, standard↔early, off/on; fake registrations only")
    }
}
