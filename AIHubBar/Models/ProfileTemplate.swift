import Foundation

/// A built-in template (SPEC-modes §4): a ready mode as JSON in the app's resources (`template-*.json`), so its texts
/// change without touching code; a mode made from it is the person's own and is edited in Settings → «Режимы».
struct ProfileTemplate: Decodable, Identifiable, Sendable {
    var id: String
    var title: String
    var description: String
    /// What the folder the person picks should hold.
    var folderHint: String
    var order: Int
    /// `ru` (the original, docs/TEMPLATES.md) or a translation: `template-<id>.<language>.json`.
    var language: String?
    var mode: Profile

    /// One template per id, in the content language when there is a translation, else the Russian original.
    static func loadAll(bundle: Bundle = .main, language: ContentLanguage = .current) -> [ProfileTemplate] {
        let urls = (bundle.urls(forResourcesWithExtension: "json", subdirectory: nil) ?? [])
            + (bundle.urls(forResourcesWithExtension: "json", subdirectory: "Templates") ?? [])
        let all = urls.filter { $0.lastPathComponent.hasPrefix("template-") }
            .compactMap { (try? Data(contentsOf: $0)).flatMap { try? JSONDecoder().decode(ProfileTemplate.self, from: $0) } }
        let byID = Dictionary(grouping: all, by: \.id)
        return byID.values.compactMap { versions in
            versions.first { $0.language == language.rawValue } ?? versions.first { ($0.language ?? "ru") == "ru" } ?? versions.first
        }
        .sorted { $0.order < $1.order }
    }

    /// Offered in «Профили» and the assistant: «Утилиты Mac» is made of the Mac's utilities and goes with them
    /// (`Availability.macTools`).
    func isOffered(macTools: Bool = Availability.macTools) -> Bool { id != "utilities" || macTools }

    /// The template's mode for this person: a fresh id and the folder they chose.
    func makeMode(folder: String, name: String? = nil) -> Profile {
        var mode = self.mode
        mode.id = UUID().uuidString.lowercased()
        if let name { mode.name = name }
        let path = PathText.tilde(folder)
        switch mode.source {
        case .gitBuiltin: mode.source = .gitBuiltin(projects: path)
        case .folders: mode.source = .folders(path)
        case .inbox: mode.source = .inbox(path)
        case .none: break
        }
        return mode
    }
}
