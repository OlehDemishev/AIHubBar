import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

/// The phones paired with this Mac, in «Компьютеры» (SPEC-1.0, the mobile app). Hidden while `MobileFeature` is off;
/// the phones themselves while `Availability.phoneApp` is off.
struct PhonesSection: View {
    @Environment(MobilePhones.self) private var phones
    @State private var unpairing: Mobile.PairingRecord?

    var body: some View {
        if MobileFeature.isOn, !phones.listed.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                list(String(localized: "Телефоны"), phones.listed.filter { !$0.isComputer })
                list(String(localized: "Видят этот Mac"), phones.listed.filter(\.isComputer))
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
                Text(unpairing?.isComputer == true
                     ? String(localized: "Тот компьютер перестанет видеть этот Mac. Чтобы вернуть, свяжите их снова.")
                     : String(localized: "Телефон перестанет видеть этот Mac. Чтобы вернуть его, привяжите телефон снова."))
            }
        }
    }

    @ViewBuilder private func list(_ title: String, _ records: [Mobile.PairingRecord]) -> some View {
        if !records.isEmpty {
                Text(verbatim: title).scaledFont(.headline)
                ForEach(records, id: \.pairing) { phone in
                    HStack(spacing: 10) {
                        Image(systemName: phone.isComputer ? "desktopcomputer" : phone.phone.platform == "android" ? "candybarphone" : "iphone")
                            .scaledFont(.title3)
                            .foregroundStyle(Design.Base.secondary.color)
                            .frame(width: 22)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: phone.phone.name).fontWeight(.medium)
                            Text("Привязан \(Date(timeIntervalSince1970: TimeInterval(phone.paired)).formatted(date: .abbreviated, time: .shortened))")
                                .scaledFont(.callout)
                                .foregroundStyle(Design.Base.secondary.color)
                            if let note = phones.relayNote(for: phone.pairing) {
                                Text(verbatim: note).scaledFont(.callout).foregroundStyle(.attention)
                            }
                        }
                        Spacer()
                        Button("Отвязать…") { unpairing = phone }
                    }
                }
        }
    }
}

/// «Привязать телефон»: the QR code, then the six digits to compare, then «Привязать» (protocol README «The six
/// digits»: nothing is paired without that press).
struct PhonePairingSheet: View {
    @Environment(MobilePhones.self) private var phones
    @Environment(\.dismiss) private var dismiss
    /// «И этот Mac будет видеть …» for a computer that offers to be seen back; on by default.
    @State private var seeBack = true
    /// «Привязать компьютер»: the same code, copied to another computer's «Связать через интернет…» (SPEC-computers-relay).
    var forComputer = false
    /// Inside «Добавить устройство»: that sheet has the title and the edges.
    var embedded = false
    /// The window that opens by itself when a device of the person's account asked to be linked: no code is made
    /// here, the request is already waiting.
    var passive = false

    var body: some View {
        VStack(spacing: 16) {
            if !embedded, !passive {
                Text(forComputer ? String(localized: "Привязать компьютер") : String(localized: "Привязать телефон"))
                    .scaledFont(.title2, weight: .semibold)
            }
            content
                .frame(maxWidth: .infinity, minHeight: passive ? 200 : 300)
        }
        .padding(embedded ? 0 : 24)
        .frame(width: embedded ? nil : 440)
        .onAppear { if !passive { phones.pairPhone() } }
        .onDisappear { phones.cancel() }
        .background { if passive { WindowReader(onWindow: Self.keepOnTop) } }
    }

    /// The window that opened by itself must be seen: the person is at another device or in another app, and
    /// macOS does not let a background app come forward. Over every app, on whichever Space is current.
    @MainActor private static func keepOnTop(_ window: NSWindow?) {
        guard let window, window.level != .floating else { return }
        window.level = .floating
        window.collectionBehavior.formUnion([.moveToActiveSpace, .fullScreenAuxiliary])
        window.orderFrontRegardless()
    }

    @ViewBuilder private var content: some View {
        switch phones.step {
        case .idle where passive, .starting where passive, .showing where passive && phones.knockedOverLAN == nil,
             .expired where passive:
            VStack(spacing: 12) {
                Text("Запросов на привязку нет.").foregroundStyle(Design.Base.secondary.color)
                Button("Закрыть") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        case .idle, .starting:
            VStack(spacing: 12) {
                ProgressView()
                Text("Готовлю код…").foregroundStyle(Design.Base.secondary.color)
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
                if let knocked = phones.knockedOverLAN {
                    Text("«\(knocked)» в этой сети просит код, чтобы видеть этот Mac. Нажмите «Скопировать код»: тот Mac возьмёт его из общего буфера обмена. Не знаете этот компьютер — нажмите «Отмена».")
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(forComputer
                         ? String(localized: "Скопируйте код и вставьте его на другом компьютере: «Компьютеры» → «Связать через интернет…». Тот компьютер будет видеть сессии этого Mac из любой сети.")
                         : phones.usesRelay
                         ? String(localized: "Откройте AI Hub Bar на телефоне: «Компьютеры» → «Привязать компьютер» — и наведите камеру на код. Телефон найдёт Mac в той же сети или через ретранслятор.")
                         : String(localized: "Откройте AI Hub Bar на телефоне: «Компьютеры» → «Привязать компьютер» — и наведите камеру на код. Телефон и Mac должны быть в одной сети."))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("Код действует до \(expires.formatted(date: .omitted, time: .shortened)).")
                    .scaledFont(.callout)
                    .foregroundStyle(Design.Base.secondary.color)
                HStack {
                    Button("Скопировать код") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(url, forType: .string)
                        // The code pairs a device: clipboard managers are asked not to keep it.
                        NSPasteboard.general.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
                    }
                    Spacer()
                    closeButton
                }
            }
        case let .waiting(request):
            VStack(spacing: 14) {
                Text("Привязать «\(request.name)»?").scaledFont(.headline)
                Text(verbatim: "\(request.digits.prefix(3)) \(request.digits.suffix(3))")
                    .scaledFont(size: 44, weight: .semibold, design: .monospaced)
                    .textSelection(.enabled)
                Text(request.platform.isComputer
                     ? String(localized: "Сверьте шесть цифр с тем компьютером. Привязывайте, только если они совпадают.")
                     : String(localized: "Сверьте шесть цифр с телефоном. Привязывайте, только если они совпадают."))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Design.Base.secondary.color)
                    .fixedSize(horizontal: false, vertical: true)
                if request.reverse {
                    Toggle(isOn: $seeBack) { Text("И этот Mac будет видеть «\(request.name)»") }
                }
                HStack {
                    Button("Отклонить") { phones.decide(false) }
                    Spacer()
                    Button("Привязать") { phones.decide(true, reverse: seeBack) }
                        .keyboardShortcut(.defaultAction)
                }
            }
        case .expired:
            again(String(localized: "Код истёк."))
        case .conflict:
            again(String(localized: "Кто-то ещё пытается привязаться — сделайте новый код."))
        case let .paired(name):
            VStack(spacing: 12) {
                Image(systemName: "checkmark.circle.fill").scaledFont(size: 44).foregroundStyle(.success)
                Text(forComputer ? String(localized: "«\(name)» видит этот Mac.") : String(localized: "Телефон «\(name)» привязан."))
                Button("Готово") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        case let .failed(text):
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill").scaledFont(size: 36).foregroundStyle(.attention)
                Text(verbatim: text).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                HStack {
                    if !passive { Button("Ещё раз") { phones.pairPhone() } }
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
