import Foundation

/// A question with options on the wire (AIHubBar-mobile protocol, «A question with options»): `questions` in a row of
/// `requests`, written by the hub and read back from a linked computer's state.
extension Mobile {
    static func questions(_ questions: [ApprovalQuestion]) -> JSONOut {
        .array(questions.map { question in
            var fields: [(String, JSONOut)] = [("question", .string(question.question))]
            if let header = question.header { fields.append(("header", .string(header))) }
            fields.append(("multi", .bool(question.multi)))
            fields.append(("options", .array(question.options.map { option in
                var fields: [(String, JSONOut)] = [("label", .string(option.label))]
                if let description = option.description { fields.append(("description", .string(description))) }
                return .object(fields)
            })))
            return .object(fields)
        })
    }

    /// A linked computer's `questions`, cut as this Mac would cut its own; nil when absent or not a question.
    static func questions(from json: JSON?) -> [ApprovalQuestion]? {
        guard let list = json?.array else { return nil }
        var questions: [ApprovalQuestion] = []
        for item in list {
            guard let object = item.object, let question = object["question"]?.string,
                  let options = object["options"]?.array else { return nil }
            questions.append(ApprovalQuestion(
                question: question, header: object["header"]?.string, multi: object["multi"]?.bool ?? false,
                options: options.compactMap { option in
                    option.object.flatMap { o in o["label"]?.string.map { ApprovalQuestion.Option(label: $0, description: o["description"]?.string) } }
                }))
        }
        return ApprovalQuestion.fitted(questions)
    }
}
