import SwiftUI

/// A question with options the agent asks (`AskUserQuestion` in a session AI Hub Bar runs): an option per question,
/// several where the question allows it, or the person's own words — then «Ответить». «Отклонить» tells the agent the
/// person chose not to answer. Shown in the panel, the main window and the conversation.
struct QuestionCard: View {
    let request: ApprovalRequest
    var onAnswer: ([String]) -> Void
    var onDecline: () -> Void
    /// The panel's narrow row: smaller texts, no field until «Свой ответ» is pressed.
    var compact = false

    @State private var chosen: [Int: Set<Int>] = [:]
    @State private var own: [Int: String] = [:]
    @State private var writing: Set<Int> = []

    private var questions: [ApprovalQuestion] { request.questions ?? [] }

    /// One text per question, or nil while one of them has no answer yet.
    private var answers: [String]? {
        let list = questions.indices.map { index in
            let picked = chosen[index, default: []]
            let labels = questions[index].options.indices.filter(picked.contains).map { questions[index].options[$0].label }
            return ApprovalQuestion.answer(choices: labels, own: own[index] ?? "")
        }
        return list.contains(nil) ? nil : list.compactMap { $0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 14) {
            ForEach(questions.indices, id: \.self) { index in
                question(index)
            }
            HStack(spacing: 6) {
                Spacer()
                Button("Отклонить", action: onDecline)
                    .help("Не отвечать: агент продолжит без ответа или спросит текстом")
                Button("Ответить") { if let answers { onAnswer(answers) } }
                    .buttonStyle(.borderedProminent)
                    .disabled(answers == nil)
            }
            .controlSize(compact ? .small : .regular)
        }
    }

    @ViewBuilder private func question(_ index: Int) -> some View {
        let question = questions[index]
        VStack(alignment: .leading, spacing: compact ? 4 : 6) {
            if let header = question.header {
                Text(verbatim: header.uppercased())
                    .scaledFont(size: compact ? 10 : 11, weight: .semibold)
                    .foregroundStyle(Design.Base.secondary.color)
            }
            Text(verbatim: question.question)
                .scaledFont(size: compact ? 12.5 : 13.5, weight: .medium)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if question.multi {
                Text("Можно выбрать несколько")
                    .scaledFont(size: compact ? 10.5 : 11.5)
                    .foregroundStyle(Design.Base.secondary.color)
            }
            ForEach(question.options.indices, id: \.self) { option in
                optionRow(index, option)
            }
            if !compact || writing.contains(index) {
                TextField("Свой ответ", text: Binding(get: { own[index] ?? "" }, set: { own[index] = $0 }), axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...4)
                    .scaledFont(size: compact ? 12 : 13)
            } else {
                Button("Свой ответ…") { writing.insert(index) }
                    .buttonStyle(.link)
                    .scaledFont(size: 11.5)
            }
        }
    }

    private func optionRow(_ index: Int, _ option: Int) -> some View {
        let question = questions[index]
        let item = question.options[option]
        let isOn = chosen[index, default: []].contains(option)
        let typed = !(own[index] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return Button {
            var picked = chosen[index, default: []]
            if question.multi {
                if picked.contains(option) { picked.remove(option) } else { picked.insert(option) }
            } else {
                picked = picked.contains(option) ? [] : [option]
            }
            chosen[index] = picked
            own[index] = nil
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: question.multi ? (isOn ? "checkmark.square.fill" : "square") : (isOn ? "largecircle.fill.circle" : "circle"))
                    .foregroundStyle(isOn ? Color.accentColor : Design.Base.secondary.color)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: item.label)
                        .scaledFont(size: compact ? 12.5 : 13.5)
                    if let description = item.description {
                        Text(verbatim: description)
                            .scaledFont(size: compact ? 11 : 12)
                            .foregroundStyle(Design.Base.secondary.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, compact ? 3 : 5)
            .padding(.horizontal, 8)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isOn ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.05)))
            .contentShape(Rectangle())
            .opacity(typed ? 0.5 : 1)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
