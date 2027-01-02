import Foundation

// What a paired phone did here, as lines of «Журнал» (Settings → General → «Журнал», `AppLog`): the phone named as
// the source, in the words the log uses for the same action from the Mac or Telegram (SPEC-mobile: every action is
// «logged in «Журнал» as «с iPhone Олега»»). English like the rest of the log; no task texts, commands or tokens.

extension Mobile {
    enum Journal {
        /// Which side removed a pairing.
        enum Side: Sendable {
            /// «Отвязать» in Settings.
            case mac
            /// The phone sent `unpair`.
            case phone
        }

        /// The phone's name as the log shows it: one line, at most 64 characters, in «» (it is the phone's own text).
        static func phone(_ name: String) -> String {
            let line = cut(name.trimmingCharacters(in: .whitespacesAndNewlines), 64)
            return "«\(line.isEmpty ? "?" : line)»"
        }

        /// A name the log quotes as is: a project, a computer, a branch — one line, short.
        private static func plain(_ text: String) -> String {
            let line = cut(text, 80)
            return line.isEmpty ? "?" : line
        }

        // MARK: Commands

        static func approval(allow: Bool, tool: String, project: String?, from name: String) -> String {
            let what = [plain(tool), project.map { "in \(plain($0))" }].compactMap { $0 }.joined(separator: " ")
            return "Mobile: permission \(allow ? "allowed" : "denied") from \(phone(name)): \(what)"
        }

        /// A question with options answered (never the answers themselves).
        static func answered(tool: String, project: String?, from name: String) -> String {
            let what = [plain(tool), project.map { "in \(plain($0))" }].compactMap { $0 }.joined(separator: " ")
            return "Mobile: question answered from \(phone(name)): \(what)"
        }

        static func runStopped(_ id: String, project: String, computer: String? = nil, from name: String) -> String {
            let place = computer.map { ", \(plain($0))" } ?? ""
            return "Mobile: background run \(plain(id)) (\(plain(project))\(place)) stopped from \(phone(name))"
        }

        static func runsStopped(_ count: Int, from name: String) -> String {
            "Mobile: \(count) background run\(count == 1 ? "" : "s") stopped from \(phone(name))"
        }

        /// What became of `task.start` on this Mac.
        enum TaskOutcome: Equatable, Sendable {
            case started(run: String?)
            /// The launcher asked first (`limit`, `busy_folder`); the phone answers by sending the task again.
            case asked(String)
            case failed
        }

        static func task(_ outcome: TaskOutcome, project: String, computer: String? = nil, from name: String) -> String {
            let place = plain(project) + (computer.map { " on \(plain($0))" } ?? "")
            return switch outcome {
            case let .started(run?): "Mobile: task started in \(place) from \(phone(name)), run \(plain(run))"
            case .started(nil): "Mobile: task sent to \(place) from \(phone(name))"
            case let .asked(kind): "Mobile: task for \(place) from \(phone(name)) waits for an answer (\(plain(kind)))"
            case .failed: "Mobile: task for \(place) from \(phone(name)) did not start"
            }
        }

        /// A message typed (or «Стоп») into a session of this Mac: who and which session, never the text.
        static func intoSession(_ id: String, project: String, interrupt: Bool, from name: String) -> String {
            "Mobile: \(interrupt ? "answer stopped in" : "message sent into") session \(plain(id)) (\(plain(project))) from \(phone(name))"
        }

        /// `session.rename` / `end` / `hide` / `pin` / `restore` / `delete` (never the title itself).
        static func managed(_ what: String, _ id: String, project: String, from name: String) -> String {
            "Mobile: session \(plain(id)) (\(plain(project))) \(what) from \(phone(name))"
        }

        /// The same for the person's «Журнал», in their language.
        static func managedWords(_ what: String) -> String {
            switch what {
            case "renamed": String(localized: "Сессия переименована с другого устройства")
            case "hidden": String(localized: "Сессия скрыта с другого устройства")
            case "pinned": String(localized: "Сессия закреплена с другого устройства")
            case "unpinned": String(localized: "Сессия откреплена с другого устройства")
            case "restored": String(localized: "Скрытая сессия возвращена с другого устройства")
            case "deleted": String(localized: "Переписка сессии удалена в Корзину с другого устройства")
            case "asked to stop after the step": String(localized: "Ответ в сессии остановлен с другого устройства")
            default: String(localized: "Сессия завершена с другого устройства")
            }
        }

        /// `files.write`: which file of which session (never the text).
        static func fileWritten(_ path: String, session id: String, project: String, from name: String) -> String {
            "Mobile: file \(cut(path, 200)) written in session \(plain(id)) (\(plain(project))) from \(phone(name))"
        }

        static func sessionStarted(_ id: String, project: String, from name: String) -> String {
            "Mobile: session \(plain(id)) started in \(plain(project)) from \(phone(name))"
        }

        static func sessionResumed(_ id: String, project: String, from name: String) -> String {
            "Mobile: session \(plain(id)) resumed in \(plain(project)) from \(phone(name))"
        }

        /// «Забрать ветку» from a computer that sees this one: the run's branch pushed to the project's remote for it.
        static func branchPushed(_ id: String, project: String, pushed: Bool, from name: String) -> String {
            "Mobile: branch of run \(plain(id)) in \(plain(project)) \(pushed ? "pushed" : "not pushed") for \(phone(name))"
        }

        static func branch(_ id: String, project: String, computer: String, fetched: Bool?, from name: String) -> String {
            let what = "branch of run \(plain(id)) from \(plain(computer)) into \(plain(project))"
            return switch fetched {
            case true?: "Mobile: \(what) fetched from \(phone(name))"
            case false?: "Mobile: \(what) not fetched (asked from \(phone(name)))"
            case nil: "Mobile: \(what) asked from \(phone(name)), still fetching"
            }
        }

        // MARK: Pairing

        static func paired(_ name: String, platform: String, relay: Bool) -> String {
            "Mobile: paired with \(phone(name)) (\(plain(platform)))\(relay ? " through the relay" : "")"
        }

        static func unpaired(_ name: String, by side: Side) -> String {
            switch side {
            case .mac: "Mobile: \(phone(name)) unpaired on this Mac"
            case .phone: "Mobile: \(phone(name)) unpaired itself"
            }
        }

        /// A pairing pressed «Привязать» for but not finished (the relay didn't take it): it is dropped again.
        static func pairingDropped(_ name: String) -> String {
            "Mobile: the pairing with \(phone(name)) was not finished and is dropped"
        }
    }
}
