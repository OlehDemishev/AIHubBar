import Foundation

/// Lumen's voice from OpenAI's speech model (SPEC-companion §5.2): the words it would say go to OpenAI with the person's
/// own OpenAI key and come back as audio. Nothing is sent before the person picks «OpenAI» as the voice; without the
/// key or the network the voice of macOS speaks instead.
enum CompanionCloudSpeech {
    /// OpenAI's text-to-speech model that follows instructions on how to speak.
    static let model = "gpt-4o-mini-tts"
    /// The model's voices; marin and cedar first, OpenAI's most natural ones.
    static let voices = ["marin", "cedar", "alloy", "ash", "ballad", "coral", "echo", "fable", "nova", "onyx", "sage", "shimmer", "verse"]
    static let defaultVoice = "marin"
    /// How to speak; the language follows the text.
    static let instructions = "You are a small friendly companion on the person's desk. Speak naturally and warmly, "
        + "at a calm conversational pace, like a helpful colleague — not theatrical, not like an announcer."

    /// The voice to send: an unknown one (a newer version's, a typo) is the default.
    static func voice(_ name: String) -> String { voices.contains(name) ? name : defaultVoice }

    /// `POST /audio/speech` for one piece of text; nil for an unusable base address.
    static func request(text: String, voice: String, baseURL: String, key: String) -> URLRequest? {
        let base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: base + "/audio/speech"), url.scheme == "https" else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: String] = ["model": model, "voice": self.voice(voice), "input": text,
                                      "instructions": instructions, "response_format": "mp3"]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }

    /// What went wrong, for the log: OpenAI's own message when it sent one; never the key.
    static func failure(status: Int, body: Data) -> String {
        let message = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])
            .flatMap { $0["error"] as? [String: Any] }
            .flatMap { $0["message"] as? String }
        return "HTTP \(status)" + (message.map { ": \($0.prefix(200))" } ?? "")
    }
}
