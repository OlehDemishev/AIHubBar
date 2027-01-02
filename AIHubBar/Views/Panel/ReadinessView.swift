import AppKit
import SwiftUI

/// The readiness rows: a status icon, what it is, and one button when something is left to do.
struct ReadinessList: View {
    var items: [ReadinessItem]
    var perform: (ReadinessItem.Action) -> Void

    var body: some View {
        // Design D: one card with a hairline edge, a row per thing to check, as a group of Settings.
        let shape = RoundedRectangle(cornerRadius: Design.Radius.large, style: .continuous)
        VStack(spacing: 0) {
            ForEach(items) { item in
                HStack(alignment: .top, spacing: 12) {
                    icon(item.state).scaledFont(size: 15).frame(width: 20).padding(.top, 1)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title).foregroundStyle(Design.Base.text.color)
                        Text(item.detail)
                            .scaledFont(size: 12)
                            .foregroundStyle(Design.Base.secondary.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if let action = item.action {
                        Button(action.title) { perform(action) }
                            .buttonStyle(QuietButtonStyle())
                            // Its name whole: the text beside it wraps instead.
                            .fixedSize()
                    }
                }
                .designRowFrame()
            }
        }
        .padding(.top, -1)
        .clipShape(shape)
        .background(shape.fill(Design.Base.text.color.opacity(0.03)))
        .overlay(shape.strokeBorder(Design.Base.text.color.opacity(0.07)))
        .overlay(shape.strokeBorder(LinearGradient(colors: [Design.Base.text.color.opacity(0.05), .clear], startPoint: .top, endPoint: .center)))
    }

    private func icon(_ state: ReadinessItem.State) -> some View {
        let (name, color): (String, Color) = switch state {
        case .done: ("checkmark.circle.fill", .success)
        case .todo: ("exclamationmark.circle.fill", .attention)
        case .optional: ("circle.dashed", Design.Base.secondary.color)
        }
        return Image(systemName: name).foregroundStyle(color)
    }
}

/// The readiness rows for this Mac, live: re-checked on appear, when AI Hub Bar comes back to the front
/// (after System Settings) and with «Проверить снова».
struct ReadinessSection: View {
    @Environment(AIServiceStore.self) private var services
    @Environment(HookController.self) private var hooks
    @Environment(UsageStore.self) private var usage
    @Environment(NotificationPermission.self) private var notifications
    @Environment(LoginItemController.self) private var loginItem
    @Environment(AppSettings.self) private var settings
    @Environment(\.openSettingsPage) private var openSettings
    /// In «Помощь» a Mac with nothing left to do gets one line instead of four rows.
    var collapsesWhenReady = false
    @State private var expanded = false

    var body: some View {
        let items = Readiness.items(input)
        VStack(alignment: .leading, spacing: 8) {
            if collapsesWhenReady, Readiness.isReady(items), !expanded {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.success)
                    Text("Всё готово").foregroundStyle(Design.Base.text.color)
                    Button("Подробнее") { expanded = true }
                        .buttonStyle(QuietButtonStyle())
                }
            } else {
                ReadinessList(items: items, perform: perform)
                if hooks.isError, let message = hooks.message {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .scaledFont(size: 12)
                        .foregroundStyle(.attention)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button("Проверить снова", action: refresh)
                    .buttonStyle(QuietButtonStyle())
                    .disabled(services.isScanning)
            }
        }
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }

    private var input: Readiness.Input {
        let permission: Readiness.Notifications = switch notifications.state {
        case .allowed: .allowed
        case .denied: .denied
        case .notAsked, .unknown: .notAsked
        }
        return Readiness.Input(
            claudeVersion: services.agents[.claudeCode].map { $0.version ?? "" },
            claudeSignedOut: usage.signedOut,
            otherServices: AgentKind.allCases.filter { $0 != .claudeCode && services.agents[$0] != nil }.map(\.title)
                + APIProvider.allCases.filter { services.hasKey.contains($0) }.map(\.title),
            servicesChecked: services.hasScanned,
            hooks: hooks.status,
            notifications: permission,
            loginItem: loginItem.state
        )
    }

    private func refresh() {
        hooks.refresh()
        notifications.refresh()
        loginItem.refresh()
        Task { await services.scan() }
        if usage.signedOut { Task { await usage.refresh() } }
    }

    private func perform(_ action: ReadinessItem.Action) {
        switch action {
        case .chooseService: openSettings(.service(.claude))
        case .signInClaude: ClaudeSignIn.start(usage: usage, claudePath: settings.claudePath)
        case .installHooks, .updateHooks: hooks.install()
        case .allowNotifications: notifications.request()
        case .openNotificationSettings: NotificationPermission.openSystemSettings()
        case .enableLoginItem: loginItem.setEnabled(true)
        case .openLoginItems: loginItem.openSystemSettings()
        }
    }
}
