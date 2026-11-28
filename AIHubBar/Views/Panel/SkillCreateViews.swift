import SwiftUI

/// «Создать скилл»: what the skill should do, in the person's words; their model writes it and its card opens, where
/// it is read, checked and installed like any other skill.
struct SkillCreateView: View {
    @Environment(SkillStore.self) private var skills
    @Binding var request: String
    /// Opens the new draft's card.
    var openSkill: (Int) -> Void
    var close: () -> Void
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Создать скилл").scaledFont(.caption, weight: .semibold).foregroundStyle(.secondary).textCase(.uppercase)
                Spacer(minLength: 4)
                Button("Отмена", action: close).buttonStyle(.borderless).scaledFont(.caption).disabled(skills.creating)
            }
            Text("Опишите своими словами, что агент должен знать или делать. Например: «перед коммитом проверяй, что в CHANGELOG есть запись о каждом изменении».")
                .scaledFont(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $request)
                .scaledFont(.callout)
                .frame(minHeight: 70, maxHeight: 140)
                .scrollContentBackground(.hidden)
                .padding(4)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
                .disabled(skills.creating)
            HStack(spacing: 8) {
                if skills.creating {
                    ProgressView().controlSize(.small)
                    Text("Модель пишет скилл…").scaledFont(.caption2).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button {
                    Task { await create() }
                } label: {
                    Label("Написать скилл", systemImage: "sparkles")
                }
                .controlSize(.small)
                .disabled(skills.creating || request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let failure { Text(verbatim: failure).scaledFont(.caption2).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            Text("Запрос уйдёт в вашу модель: Claude Code по подписке или Anthropic API с вашим ключом. Скилл появится в каталоге черновиком, только с инструкциями, без скриптов, и пройдёт ту же проверку. Прочитайте его в карточке и установите оттуда.")
                .scaledFont(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.04)))
    }

    private func create() async {
        failure = nil
        switch await skills.createSkill(request) {
        case .success(.skill(let id)):
            request = ""
            openSkill(id)
        case .success(.refused(let reason)):
            failure = String(localized: "Модель не стала писать этот скилл: \(reason)")
        case .failure(let refusal):
            if refusal != .state { failure = SkillAskText.failure(refusal) }
        }
    }
}
