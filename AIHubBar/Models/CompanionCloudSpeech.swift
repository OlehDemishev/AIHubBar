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

/// Lumen's voice from Google's Gemini speech model (SPEC-companion §5.2): the words it would say go to Google with the
/// person's own Gemini key and come back as audio. Nothing is sent before the person picks «Gemini» as the voice; without
/// the key or the network the voice of macOS speaks instead.
enum CompanionGeminiSpeech {
    /// When Google's voice may be asked again after a refusal: a used-up daily quota (a `quotaId` with «PerDay») resets at
    /// midnight Pacific time; otherwise after the `retryDelay` it names («34s»); nil when it names neither.
    static func retryAt(body: Data, now: Date = .now) -> Date? {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let details = (json["error"] as? [String: Any])?["details"] as? [[String: Any]] else { return nil }
        let daily = details.contains { detail in
            ((detail["violations"] as? [[String: Any]]) ?? []).contains { ($0["quotaId"] as? String)?.contains("PerDay") == true }
        }
        if daily {
            var pacific = Calendar(identifier: .gregorian)
            pacific.timeZone = TimeZone(identifier: "America/Los_Angeles") ?? .gmt
            return pacific.nextDate(after: now, matching: DateComponents(hour: 0, minute: 0), matchingPolicy: .nextTime)
        }
        for detail in details {
            if let delay = detail["retryDelay"] as? String, delay.hasSuffix("s"), let seconds = Double(delay.dropLast()) {
                return now + seconds
            }
        }
        return nil
    }

    /// Gemini's speech model for read-aloud and voice agents: the cheaper of the two current ones, Russian among its
    /// languages (the language follows the text).
    static let model = "gemini-3.8-flash-lite-tts"
    static let baseURL = "https://generativelanguage.googleapis.com/v1beta"
    /// The model's ready voices; the warm and friendly ones first.
    static let voices = ["Sulafat", "Achird", "Vindemiatrix", "Achernar", "Despina", "Algieba", "Callirrhoe", "Umbriel",
                         "Aoede", "Leda", "Kore", "Zephyr", "Puck", "Charon", "Fenrir", "Orus", "Autonoe", "Enceladus",
                         "Iapetus", "Erinome", "Algenib", "Rasalgethi", "Laomedeia", "Alnilam", "Schedar", "Gacrux",
                         "Pulcherrima", "Zubenelgenubi", "Sadachbia", "Sadaltager"]
    static let defaultVoice = "Sulafat"
    /// How to speak: Gemini takes the manner apart from the words, which it reads as they are.
    static let style = "warm, calm and conversational, like a friendly colleague; not theatrical"

    /// The voice to send: an unknown one (a newer version's, a typo) is the default.
    static func voice(_ name: String) -> String { voices.contains(name) ? name : defaultVoice }

    /// `POST …/models/<model>:generateContent` for one piece of text.
    static func request(text: String, voice: String, key: String) -> URLRequest? {
        guard let url = URL(string: "\(baseURL)/models/\(model):generateContent") else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "contents": [["role": "user", "parts": [["text": text, "speech_metadata": ["style": style]]]]],
            "generationConfig": [
                "responseModalities": ["AUDIO"],
                "speechConfig": ["voiceConfig": ["prebuiltVoiceConfig": ["voiceName": self.voice(voice)]]],
            ],
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }

    /// The audio of an answer as a WAV file: Gemini sends a whole WAV, or bare 16-bit PCM (its streamed form and its
    /// older models) that gets the header here. Nil when the answer holds no audio.
    static func audio(from body: Data) -> Data? {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let candidates = json["candidates"] as? [[String: Any]],
              let parts = (candidates.first?["content"] as? [String: Any])?["parts"] as? [[String: Any]],
              let inline = parts.lazy.compactMap({ $0["inlineData"] as? [String: Any] }).first,
              let base64 = inline["data"] as? String, let audio = Data(base64Encoded: base64), !audio.isEmpty else {
            return nil
        }
        if audio.prefix(4) == Data("RIFF".utf8) { return audio }
        return wav(pcm: audio, sampleRate: sampleRate(inline["mimeType"] as? String))
    }

    /// `audio/L16;codec=pcm;rate=24000` → 24000; Gemini's 24 kHz when the type says nothing.
    static func sampleRate(_ mimeType: String?) -> Int {
        let rate = mimeType?.split(separator: ";").lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.hasPrefix("rate=") }
            .flatMap { Int($0.dropFirst(5)) }
        return rate.map { (8000...48000).contains($0) ? $0 : 24000 } ?? 24000
    }

    /// A RIFF header around mono 16-bit little-endian PCM, so `AVAudioPlayer` plays it.
    static func wav(pcm: Data, sampleRate: Int) -> Data {
        func le32(_ value: Int) -> Data { withUnsafeBytes(of: UInt32(value).littleEndian) { Data($0) } }
        func le16(_ value: Int) -> Data { withUnsafeBytes(of: UInt16(value).littleEndian) { Data($0) } }
        var data = Data("RIFF".utf8) + le32(36 + pcm.count) + Data("WAVEfmt ".utf8)
        data += le32(16) + le16(1) + le16(1) + le32(sampleRate) + le32(sampleRate * 2) + le16(2) + le16(16)
        data += Data("data".utf8) + le32(pcm.count) + pcm
        return data
    }
}
