import SwiftUI

/// What a request that «Разрешить» alone can't answer asks for: a question's options, a plan to approve, or a note that
/// it is answered where the session is open. Its heading belongs to the place that shows it.
struct AskCard: View {
    let request: ApprovalRequest
    /// The panel's narrow row.
    var compact = false
    @Environment(SessionStore.self) private var sessions

    var body: some View {
        if request.thereOnly {
            VStack(alignment: .leading, spacing: 6) {
                if !request.summary.isEmpty {
                    Text(verbatim: request.summary)
                        .scaledFont(size: compact ? 12.5 : 13.5, weight: .medium)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                Text("Ответьте там, где открыта сессия: здесь это не показать целиком.")
                    .scaledFont(size: compact ? 11 : 12)
                    .foregroundStyle(Design.Base.secondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if let plan = request.plan {
            PlanCard(plan: plan, compact: compact) { sessions.answerPlan(requestID: request.id, change: $0) }
        } else {
            QuestionCard(request: request,
                         onAnswer: { sessions.answer(requestID: request.id, answers: $0) },
                         onDecline: { sessions.decide(requestID: request.id, allow: false) },
                         compact: compact)
        }
    }
}

/// A plan to approve, whole: «Утвердить», or «Вернуть» with what to change.
struct PlanCard: View {
    let plan: String
    var compact = false
    /// nil — approved; a text (may be empty) — returned with it.
    var onAnswer: (String?) -> Void
    @State private var change = ""

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 12) {
            ScrollView {
                Text(MarkdownText.attributed(plan))
                    .scaledFont(size: compact ? 12 : 13)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .frame(maxHeight: compact ? 220 : 260)
            .fixedSize(horizontal: false, vertical: true)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
            TextField("Что изменить в плане", text: $change, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...4)
                .scaledFont(size: compact ? 12 : 13)
            HStack(spacing: 6) {
                Spacer()
                Button("Вернуть план") { onAnswer(change) }
                    .help("Агент останется в режиме плана и получит то, что вы написали")
                Button("Утвердить") { onAnswer(nil) }
                    .buttonStyle(.borderedProminent)
                    // What is written would be lost: with a change the plan is returned.
                    .disabled(!change.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .controlSize(compact ? .small : .regular)
        }
    }
}
