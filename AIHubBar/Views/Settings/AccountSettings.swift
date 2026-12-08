import SwiftUI

/// «Аккаунт»: signing in with Apple or Google (e-mail is marked «скоро») and the account's devices (docs/specs/SPEC-accounts.md). The account is
/// a list of the person's devices on the relay, so they find each other with no QR code; the six digits and the press
/// on this Mac stay.
struct AccountSettings: View {
    @Environment(MobileAccount.self) private var account

    var body: some View {
        SettingsPage {
            if let saved = account.saved {
                signedIn(saved)
            } else {
                signedOut
            }
        }
    }

    private var busy: Bool { account.activity != .none }

    @ViewBuilder private var problem: some View {
        if let text = account.problem {
            Label { Text(verbatim: text) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                .foregroundStyle(.attention)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Signed out

    private var signedOut: some View {
        Section {
            way("Apple", symbol: "apple.logo") {
                HStack(spacing: 8) {
                    if account.activity == .signingIn(.apple) { ProgressView().controlSize(.small) }
                    Button("Войти с Apple") { account.signIn(.apple) }.disabled(busy)
                }
            }
            way("Google", symbol: "globe") {
                HStack(spacing: 8) {
                    if account.activity == .signingIn(.google) { ProgressView().controlSize(.small) }
                    Button("Войти через Google") { account.signIn(.google) }.disabled(busy)
                }
            }
            IconRow("По почте", systemImage: "envelope") {
                Text("скоро").foregroundStyle(Design.Base.secondary.color)
            }
            problem
        } footer: {
            Footnote(text: Availability.phoneApp
                     ? String(localized: "Войдите на своих устройствах под одним аккаунтом — и они найдут друг друга без QR-кода. На телефоне выберите этот Mac, здесь сверьте шесть цифр и нажмите «Привязать». Сервер хранит только список устройств: ключи и содержимое сессий остаются на устройствах. Привязка по QR-коду работает и без аккаунта.")
                     : String(localized: "Войдите на своих компьютерах под одним аккаунтом — и они найдут друг друга без кода. На другом компьютере выберите этот Mac, здесь сверьте шесть цифр и нажмите «Привязать». Сервер хранит только список устройств: ключи и содержимое сессий остаются на устройствах. Привязка по коду работает и без аккаунта."))
        }
    }

    /// A provider's row: its name is the same in every language.
    private func way(_ name: String, symbol: String, @ViewBuilder content: () -> some View) -> some View {
        LabeledContent(content: content) {
            Label { Text(verbatim: name) } icon: { Image(systemName: symbol) }
        }
    }

    // MARK: Signed in

    @ViewBuilder private func signedIn(_ saved: MobileAccount.Saved) -> some View {
        Section {
            if let email = saved.email {
                IconRow("Вы вошли как", systemImage: "person.crop.circle", value: email)
            }
            if let ways = account.view?.signIns, !ways.isEmpty {
                IconRow("Способ входа", systemImage: "key", value: ways.map(Self.title).formatted(.list(type: .and)))
            }
            HStack {
                Button("Выйти на этом Mac") { account.signOut() }.disabled(busy)
                if account.activity == .working { ProgressView().controlSize(.small) }
            }
            problem
        } footer: {
            Footnote(text: Availability.phoneApp
                     ? String(localized: "Устройства аккаунта привязываются без QR-кода: выберите этот Mac на телефоне или другом компьютере, сверьте шесть цифр и нажмите «Привязать» здесь.")
                     : String(localized: "Устройства аккаунта привязываются без кода: выберите этот Mac на другом компьютере, сверьте шесть цифр и нажмите «Привязать» здесь."))
        }

        Section("Ваши устройства") {
            if let devices = account.view?.devices {
                ForEach(devices) { device in
                    row(device)
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task { await account.refresh() }

        Section {
            ConfirmedButton(
                title: "Удалить аккаунт?",
                message: String(localized: "Список устройств и способы входа удалятся с сервера сразу. Привязки между устройствами останутся."),
                action: { account.deleteAccount() }
            ) {
                Text("Удалить аккаунт…")
            }
            .disabled(busy)
        }
    }

    private func row(_ device: Mobile.AccountDevice) -> some View {
        LabeledContent {
            if device.isSelf {
                Text("этот Mac").foregroundStyle(Design.Base.secondary.color)
            } else {
                HStack(spacing: 10) {
                    Text("Был в сети: \(device.seen.formatted(.relative(presentation: .named)))")
                        .foregroundStyle(Design.Base.secondary.color)
                    ConfirmedButton(
                        title: "Убрать устройство из аккаунта?",
                        message: String(localized: "«\(device.name)» выйдет из аккаунта. Его привязки останутся: если устройство потеряно, отвяжите его в «Компьютерах»."),
                        confirm: "Убрать",
                        action: { account.remove(device) }
                    ) {
                        Text("Убрать")
                    }
                    .disabled(busy)
                }
            }
        } label: {
            Label { Text(verbatim: device.name) } icon: { Image(systemName: Self.symbol(device.platform)) }
        }
    }

    private static func symbol(_ platform: String) -> String {
        switch platform {
        case "ios": "iphone"
        case "android": "smartphone"
        case "macos": "desktopcomputer"
        case "windows", "linux": "pc"
        default: "questionmark.circle"
        }
    }

    private static func title(_ way: Mobile.AccountSignIn) -> String {
        switch way.provider {
        case "apple": "Apple"
        case "google": "Google"
        case "email": way.email ?? String(localized: "По почте")
        default: way.provider
        }
    }
}
