import Testing
@testable import AIHubBar

struct ReadinessTests {
    func input(claude: String? = "2.1.0", others: [String] = [], hooks: HookStatus = .installed,
               notifications: Readiness.Notifications = .allowed, loginItem: LoginItemState = .enabled) -> Readiness.Input {
        Readiness.Input(claudeVersion: claude, otherServices: others, hooks: hooks, notifications: notifications, loginItem: loginItem)
    }

    func item(_ id: ReadinessItem.ID, _ input: Readiness.Input) -> ReadinessItem {
        Readiness.items(input).first { $0.id == id }!
    }

    @Test func everythingDone() {
        let items = Readiness.items(input())
        #expect(items.map(\.id) == [.service, .hooks, .notifications, .loginItem])
        #expect(items.allSatisfy { $0.state == .done && $0.action == nil })
        #expect(Readiness.isReady(items))
        #expect(items[0].detail.contains("Claude Code 2.1.0"))
    }

    @Test func service() {
        let none = item(.service, input(claude: nil))
        #expect(none.state == .todo && none.action == .chooseService)
        var signedOut = input()
        signedOut.claudeSignedOut = true
        #expect(item(.service, signedOut).state == .todo && item(.service, signedOut).action == .signInClaude)
        var signedOutWithoutClaude = input(claude: nil)
        signedOutWithoutClaude.claudeSignedOut = true
        #expect(item(.service, signedOutWithoutClaude).action == .chooseService, "no sign-in to ask for without Claude Code")
        #expect(UsageError.noCredentials.needsSignIn && UsageError.http(401).needsSignIn)
        #expect(!UsageError.http(500).needsSignIn && !UsageError.keychainDenied.needsSignIn)
        let other = item(.service, input(claude: nil, others: ["OpenAI"]))
        #expect(other.state == .done && other.detail.contains("OpenAI"), "another service is enough to start")
        #expect(!other.detail.contains("Claude"), "nothing says Claude Code is missing")
        #expect(item(.service, input(claude: "")).detail.contains("Claude Code."), "unknown version")
        #expect(AgentKind.claudeCode.version(fromOutput: "2.1.312 (Claude Code)\n") == "2.1.312", "the product name is not repeated")
        #expect(AgentKind.codex.version(fromOutput: "codex-cli 0.40.0") == "codex-cli 0.40.0")
        #expect(AgentKind.claudeCode.version(fromOutput: "  \n") == nil)
        var scanning = input(claude: nil)
        scanning.servicesChecked = false
        #expect(item(.service, scanning).state == .optional && item(.service, scanning).action == nil, "no verdict before the first scan")
    }

    @Test func hooksNeedClaudeCode() {
        #expect(item(.hooks, input(claude: nil, hooks: .notInstalled)).state == .optional)
        #expect(item(.hooks, input(hooks: .notInstalled)).action == .installHooks)
        #expect(item(.hooks, input(hooks: .outdated)).action == .updateHooks)
    }

    @Test func notificationsAndLoginItem() {
        #expect(item(.notifications, input(notifications: .notAsked)).action == .allowNotifications)
        #expect(item(.notifications, input(notifications: .denied)).action == .openNotificationSettings)
        let off = input(loginItem: .disabled)
        #expect(item(.loginItem, off).state == .optional && item(.loginItem, off).action == .enableLoginItem)
        #expect(Readiness.isReady(Readiness.items(off)), "an optional row is not something left to do")
        #expect(item(.loginItem, input(loginItem: .requiresApproval)).action == .openLoginItems)
        #expect(!Readiness.isReady(Readiness.items(input(notifications: .denied))))
    }
}
