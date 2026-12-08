import SwiftUI

/// «Добавить устройство»: the one way in for everything that joins this Mac — a phone or a tablet (the QR code is
/// on screen at once), or another computer (over SSH, or through the relay in either direction). Each way is the
/// sheet it was before; this only gathers them, so nobody has to know which button is for which kind of device.
/// Until the phone app ships (`Availability.phoneApp`) it offers the computer ways only.
struct AddDeviceSheet: View {
    enum Kind: Hashable {
        case phone, computer
    }

    private enum Way {
        case ssh, link, code
        /// A computer of the person's account: linked through it, with no code to copy.
        case account(Mobile.AccountDevice)
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(MobileAccount.self) private var account
    @State private var kind: Kind
    @State private var way: Way?

    init(kind: Kind = .phone) {
        _kind = State(initialValue: kind)
    }

    /// The kind on screen: a computer while phones can't be added.
    private var shownKind: Kind { MobileFeature.isOn && Availability.phoneApp ? kind : .computer }

    var body: some View {
        switch way {
        case .ssh?:
            SSHWizard()
        case .link?:
            LinkSheet()
        case .code?:
            PhonePairingSheet(forComputer: true)
        case .account(let device)?:
            LinkSheet(knocking: device)
        case nil:
            chooser
        }
    }

    private var chooser: some View {
        VStack(spacing: 16) {
            Text("Добавить устройство").scaledFont(.title2, weight: .semibold)
            if MobileFeature.isOn, Availability.phoneApp {
                Picker("Что добавить", selection: $kind) {
                    Text("Телефон или планшет").tag(Kind.phone)
                    Text("Компьютер").tag(Kind.computer)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            switch shownKind {
            case .phone:
                PhonePairingSheet(embedded: true)
            case .computer:
                computer.frame(maxWidth: .infinity, minHeight: 300, alignment: .top)
            }
        }
        .padding(24)
        .frame(width: 460)
    }

    private var computer: some View {
        VStack(spacing: 8) {
            row("network", String(localized: "В этой сети или по адресу"),
                String(localized: "Другой Mac, сервер или Linux, куда этот Mac входит по SSH. Мастер найдёт компьютеры в сети и проведёт по шагам.")) { way = .ssh }
            if MobileFeature.isOn {
                ForEach(account.otherComputers) { device in
                    row("person.crop.circle", device.name,
                        String(localized: "Из вашего аккаунта: видеть этот компьютер из любой сети, без кода.")) { way = .account(device) }
                }
                row("globe", String(localized: "Из любой сети: видеть другой компьютер"),
                    String(localized: "На том компьютере тоже стоит AI Hub Bar. Вставьте сюда код, который он покажет.")) { way = .link }
                row("qrcode", String(localized: "Из любой сети: показать этот Mac"),
                    String(localized: "Код для другого компьютера с AI Hub Bar: он будет видеть сессии этого Mac.")) { way = .code }
            }
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
    }

    private func row(_ symbol: String, _ title: String, _ detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .scaledFont(size: 18)
                    .foregroundStyle(Design.Base.secondary.color)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title).scaledFont(.headline)
                    Text(verbatim: detail)
                        .scaledFont(.callout)
                        .foregroundStyle(Design.Base.secondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").foregroundStyle(Design.Base.secondary.color)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Design.Base.text.color.opacity(0.05)))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }
}

/// The SSH wizard for a new computer: it takes the settings and the connections where it is shown.
private struct SSHWizard: View {
    @Environment(AppSettings.self) private var settings
    @Environment(RemoteMachines.self) private var remote

    var body: some View {
        RemoteSetupSheet(model: RemoteSetupModel(settings: settings, remote: remote, editing: nil))
    }
}
