import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

/// The phones paired with this Mac, in «Компьютеры» (SPEC-1.0, the mobile app). Hidden while `MobileFeature` is off.
struct PhonesSection: View {
    @Environment(MobilePhones.self) private var phones
    @State private var unpairing: Mobile.PairingRecord?

    var body: some View {
        if MobileFeature.isOn, !phones.phones.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Телефоны").font(.headline)
                ForEach(phones.phones, id: \.pairing) { phone in
                    HStack(spacing: 10) {
                        Image(systemName: phone.phone.platform == "android" ? "candybarphone" : "iphone")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                            .frame(width: 22)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: phone.phone.name).fontWeight(.medium)
                            Text("Привязан \(Date(timeIntervalSince1970: TimeInterval(phone.paired)).formatted(date: .abbreviated, time: .shortened))")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            if phones.relayTaken.contains(phone.pairing) {
                                Text(PhoneRelayNote.taken).font(.callout).foregroundStyle(.orange)
                            }
                        }
                        Spacer()
                        Button("Отвязать…") { unpairing = phone }
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.04)))
            .confirmationDialog(
                unpairing.map { String(localized: "Отвязать «\($0.phone.name)»?") } ?? "",
                isPresented: Binding(get: { unpairing != nil }, set: { if !$0 { unpairing = nil } })
            ) {
                Button("Отвязать", role: .destructive) {
                    if let unpairing { phones.unpair(unpairing.pairing) }
                    unpairing = nil
                }
                Button("Отмена", role: .cancel) { unpairing = nil }
            } message: {
                Text("Телефон перестанет видеть этот Mac. Чтобы вернуть его, привяжите телефон снова.")
            }
        }
    }
}

/// What the relay said about a pairing, for the phone's row.
enum PhoneRelayNote {
    static var taken: String {
        String(localized: "Ретранслятор занят другой привязкой: вне этой сети телефон не достучится до Mac. Привяжите телефон заново.")
    }
}

/// «Привязать телефон»: the QR code, then the six digits to compare, then «Привязать» (protocol README «The six
/// digits»: nothing is paired without that press).
struct PhonePairingSheet: View {
    @Environment(MobilePhones.self) private var phones
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            Text("Привязать телефон").font(.title2.weight(.semibold))
            content
                .frame(maxWidth: .infinity, minHeight: 300)
        }
        .padding(24)
        .frame(width: 440)
        .onAppear { phones.pairPhone() }
        .onDisappear { phones.cancel() }
    }

    @ViewBuilder private var content: some View {
        switch phones.step {
        case .idle, .starting:
            VStack(spacing: 12) {
                ProgressView()
                Text("Готовлю код…").foregroundStyle(.secondary)
                closeButton
            }
        case let .showing(url, expires):
            VStack(spacing: 12) {
                if let image = QRCode.image(url) {
                    Image(nsImage: image)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 220, height: 220)
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 8).fill(.white))
                        .accessibilityLabel(String(localized: "QR-код для телефона"))
                }
                Text(phones.usesRelay
                     ? String(localized: "Откройте AI Hub Bar на телефоне: «Компьютеры» → «Привязать компьютер» — и наведите камеру на код. Телефон найдёт Mac в той же сети или через ретранслятор.")
                     : String(localized: "Откройте AI Hub Bar на телефоне: «Компьютеры» → «Привязать компьютер» — и наведите камеру на код. Телефон и Mac должны быть в одной сети."))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Код действует до \(expires.formatted(date: .omitted, time: .shortened)).")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Скопировать код") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(url, forType: .string)
                    }
                    Spacer()
                    closeButton
                }
            }
        case let .waiting(request):
            VStack(spacing: 14) {
                Text("Привязать «\(request.name)»?").font(.headline)
                Text(verbatim: "\(request.digits.prefix(3)) \(request.digits.suffix(3))")
                    .font(.system(size: 44, weight: .semibold, design: .monospaced))
                    .textSelection(.enabled)
                Text("Сверьте шесть цифр с телефоном. Привязывайте, только если они совпадают.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Отклонить") { phones.decide(false) }
                    Spacer()
                    Button("Привязать") { phones.decide(true) }
                        .keyboardShortcut(.defaultAction)
                }
            }
        case .expired:
            again(String(localized: "Код истёк."))
        case .conflict:
            again(String(localized: "Кто-то ещё пытается привязаться — сделайте новый код."))
        case let .paired(name):
            VStack(spacing: 12) {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 44)).foregroundStyle(.green)
                Text("Телефон «\(name)» привязан.")
                Button("Готово") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        case let .failed(text):
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 36)).foregroundStyle(.orange)
                Text(verbatim: text).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Ещё раз") { phones.pairPhone() }
                    Spacer()
                    closeButton
                }
            }
        }
    }

    private func again(_ text: String) -> some View {
        VStack(spacing: 12) {
            Text(verbatim: text).multilineTextAlignment(.center)
            HStack {
                Button("Новый код") { phones.pairPhone() }.keyboardShortcut(.defaultAction)
                Spacer()
                closeButton
            }
        }
    }

    private var closeButton: some View {
        Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
    }
}

enum QRCode {
    /// A QR code of `text`, one pixel per module (scaled up without smoothing by the view).
    static func image(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage,
              let cgImage = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: output.extent.width, height: output.extent.height))
    }
}
