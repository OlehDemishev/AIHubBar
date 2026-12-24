import SwiftUI

// What «Компаньон» costs, said at the moment a person switches it on (Oleh, 2026-12-24; short on his word the same
// day). What it says is the code's: answers go to Claude Code (`CompanionTalk.route`) or to a service by its API key;
// the voice is chosen apart from who answers, so OpenAI's and Gemini's are billed under Claude Code too; an API's web
// search is billed, Claude Code's is within the subscription; moods and events ask no service. Change one — change
// the words.

/// The notice itself: «Включить» or «Отмена».
struct CompanionCostNotice: View {
    let answer: (Bool) -> Void

    @Environment(\.panelTextScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: ModuleKind.companion.symbol)
                    .scaledFont(size: 16, weight: .semibold)
                    .foregroundStyle(Design.Base.secondary.color)
                    .accessibilityHidden(true)
                Text("Включить компаньона?").scaledFont(size: 17, weight: .semibold)
                BetaBadge()
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Text("Ответы компаньона тратят лимиты подписки Claude. Если отвечает или говорит сервис по вашему ключу API, он берёт оплату по своему тарифу, в том числе за поиск. Настроение и события бесплатны.")
                .scaledFont(size: 13)
                .foregroundStyle(Design.Base.secondary.color)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("Отмена") { answer(false) }
                    .buttonStyle(QuietButtonStyle())
                    .keyboardShortcut(.cancelAction)
                PrimaryBarButton(title: "Включить", keys: ["↩"]) { answer(true) }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 4)
        }
        .padding(22)
        .frame(width: 420 * scale)
        .foregroundStyle(Design.Base.text.color)
        .background(Design.Base.background.color)
    }
}

extension View {
    /// The notice as a sheet while `asked`; closed any other way, it is a «no». `closed`: the sheet is off the window.
    func companionCostNotice(_ asked: Bool, answer: @escaping (Bool) -> Void, closed: @escaping () -> Void = {}) -> some View {
        sheet(isPresented: Binding(get: { asked }, set: { if !$0 { answer(false) } }), onDismiss: closed) {
            CompanionCostNotice(answer: answer)
        }
    }
}
