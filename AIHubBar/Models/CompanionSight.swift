import CoreGraphics
import Foundation

// Seeing the screen when asked (docs/specs/SPEC-companion-acts.md §7, stage 6): which window a picture is taken of,
// which is never taken, and what is said when there is none. Plain values, tested; the picture itself is taken in
// `CompanionEye`.
enum CompanionSight {
    /// A window on the screen, as the window server lists it.
    struct Window: Equatable, Sendable {
        var id: UInt32
        var pid: Int32
        var app: String
        var bundle: String?
        var title: String?
        var layer: Int
        /// `kCGWindowSharingState`: 0 — the app keeps this window out of pictures.
        var sharing: Int
        var size: CGSize
    }

    /// One picture, taken for one question and dropped after the answer.
    struct Picture: Equatable, Sendable {
        var jpeg: Data
        /// The app whose window it is; nil — the whole screen.
        var app: String?
        /// Where on the screens what was taken is, in the window list's coordinates (the top left corner is the
        /// origin): Lumen turns to it while the answer is on its way.
        var area: CGRect?
    }

    /// Why no picture was taken.
    enum Problem: Error, Equatable, Sendable {
        /// «Смотреть на экран, когда прошу» is off.
        case off
        /// macOS's Screen Recording permission is not given; it has just been asked for.
        case noPermission
        case locked
        case call
        /// No window to look at.
        case nothing
        /// A password manager's window.
        case secret(String)
        /// A private browser window, or one its app keeps out of pictures.
        case privateWindow(String)
        /// The service that answers takes no pictures.
        case noPictures
        case failed

        var note: String {
            switch self {
            case .off: String(localized: "Смотреть на экран выключено: «Смотреть на экран, когда прошу» в настройках компаньона.")
            case .noPermission: String(localized: "Чтобы посмотреть, мне нужно разрешение «Запись экрана и системного звука» для AI Hub Bar в Системных настройках → Конфиденциальность и безопасность. Дайте его и попросите ещё раз.")
            case .locked: String(localized: "Экран заблокирован: не смотрю.")
            case .call: String(localized: "Идёт звонок: на экран сейчас не смотрю.")
            case .nothing: String(localized: "Не нашёл окна, на которое посмотреть.")
            case .secret(let app): String(localized: "На окно «\(app)» я не смотрю: там пароли.")
            case .privateWindow(let app): String(localized: "Это частное окно «\(app)»: на такие я не смотрю.")
            case .noPictures: String(localized: "Сервис AI, который отвечает, не принимает картинки. Посмотреть на экран могут Claude Code и Anthropic API.")
            case .failed: String(localized: "Не получилось сделать снимок окна.")
            }
        }

        /// For the log, in English.
        var logName: String {
            switch self {
            case .off: "switched off"
            case .noPermission: "no Screen Recording permission"
            case .locked: "the screen is locked"
            case .call: "a call"
            case .nothing: "no window"
            case .secret: "a password manager's window"
            case .privateWindow: "a private window"
            case .noPictures: "the service takes no pictures"
            case .failed: "the capture failed"
            }
        }
    }

    /// The longest side of what goes to the model, in pixels.
    static let longest: CGFloat = 1568
    /// A window smaller than this on a side is a strip or a badge, not what the person means.
    static let smallest: CGFloat = 120

    /// The frontmost ordinary window that is not the app's own: `windows` front to back, as the window server gives them.
    static func front(_ windows: [Window], own: Int32) -> Window? {
        windows.first { $0.layer == 0 && $0.pid != own && $0.size.width >= smallest && $0.size.height >= smallest }
    }

    /// Password managers, by bundle id's start and by name.
    static let secretBundles = ["com.1password.", "com.agilebits.", "com.bitwarden.", "org.keepassxc.", "com.lastpass.", "com.dashlane.",
                                "in.sinew.enpass", "com.apple.passwords", "com.apple.keychainaccess", "com.markmcguill.strongbox",
                                "com.callpod.keeper", "proton.pass", "me.proton.pass", "com.nordpass.", "com.roboform."]
    static let secretNames = ["1password", "bitwarden", "keepass", "lastpass", "dashlane", "enpass", "strongbox", "keeper",
                              "proton pass", "nordpass", "roboform", "keychain access", "связка ключей", "passwords", "пароли"]
    /// What a private browser window's title carries, in the languages the browsers speak.
    static let privateMarks = ["private browsing", "(private)", "— private", "- private", "inprivate", "incognito", "частный доступ",
                               "приватный просмотр", "приватное окно", "инкогнито", "privater modus", "navigation privée", "navegación privada",
                               // The app's other languages, as Safari, Chrome and Firefox name such a window there.
                               "приватний перегляд", "анонімний режим", "інкогніто", "privates surfen", "inkognito", "incógnito",
                               "navigazione privata", "navigazione anonima", "navegação privada", "navegação privativa", "anônima",
                               "przeglądanie prywatne", "tryb prywatny", "プライベートブラウズ", "プライベートブラウジング", "シークレット",
                               "개인정보 보호 브라우징", "사생활 보호 모드", "시크릿", "التصفح الخاص", "التصفح المتخفي",
                               "penelusuran pribadi", "penjelajahan pribadi", "mode samaran"]

    /// Why this window is never taken: a password manager's, a private one. nil — it may be.
    static func refused(_ window: Window) -> Problem? {
        let bundle = (window.bundle ?? "").lowercased()
        let name = window.app.lowercased()
        if secretBundles.contains(where: { bundle.hasPrefix($0) }) || secretNames.contains(where: { name == $0 || name.hasPrefix($0 + " ") }) {
            return .secret(window.app)
        }
        let title = (window.title ?? "").lowercased()
        if window.sharing == 0 || privateMarks.contains(where: { title.contains($0) }) { return .privateWindow(window.app) }
        return nil
    }

    /// The windows left out of a picture of the whole screen: the app's own and every one that is never taken.
    static func hidden(_ windows: [Window], own: Int32) -> [UInt32] {
        windows.filter { $0.pid == own || refused($0) != nil }.map(\.id)
    }

    /// The picture's size for the model: the longest side at most `longest`, never enlarged.
    static func fit(_ size: CGSize, longest: CGFloat = longest) -> CGSize {
        let side = max(size.width, size.height)
        guard side > longest, side > 0 else { return CGSize(width: size.width.rounded(), height: size.height.rounded()) }
        let k = longest / side
        return CGSize(width: max(1, (size.width * k).rounded()), height: max(1, (size.height * k).rounded()))
    }

    /// Which way Lumen looks while it has the picture: from its own middle to the middle of what was taken, -1…1 each
    /// way, as the head follows the pointer. `area` has the top left origin, `middle` and the result the bottom left.
    static func gaze(from middle: CGPoint, to area: CGRect, screenHeight: CGFloat, reach: CGFloat = 500) -> CGPoint {
        let target = CGPoint(x: area.midX, y: screenHeight - area.midY)
        func part(_ value: CGFloat) -> CGFloat { min(max(value / reach, -1), 1) }
        return CGPoint(x: part(target.x - middle.x), y: part(target.y - middle.y))
    }

    /// «Смотрю на окно Safari…», shown in the bubble while the picture is on its way.
    static func looking(at app: String?) -> String {
        app.map { String(localized: "Смотрю на окно «\($0)»…") } ?? String(localized: "Смотрю на экран…")
    }
}
