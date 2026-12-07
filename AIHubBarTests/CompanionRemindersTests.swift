import Foundation
import Testing
@testable import AIHubBar

/// SPEC-companion-acts §2: «напомни через 20 минут…» — the person's words kept on this Mac and said back at the time;
/// «повтори», the voice's speed, the main window's sections.
@MainActor
struct CompanionRemindersTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func aReminderIsKeptInOrderAndWithinBounds() throws {
        var list: [CompanionReminder] = []
        let late = try #require(CompanionReminders.adding("Позвонить", inMinutes: 90, to: list, now: now))
        list = late.list
        let soon = try #require(CompanionReminders.adding("  Проверить деплой\nи логи  ", inMinutes: 20, to: list, now: now))
        list = soon.list
        #expect(list.map(\.text) == ["Проверить деплой и логи", "Позвонить"], "the nearest first, one line each")
        #expect(soon.added.at == now.addingTimeInterval(1200))
        // No text, no time, more than a week, a full list: nothing is kept.
        #expect(CompanionReminders.adding("  ", inMinutes: 5, to: list, now: now) == nil)
        #expect(CompanionReminders.adding("x", inMinutes: 0, to: list, now: now) == nil)
        #expect(CompanionReminders.adding("x", inMinutes: CompanionReminders.farthest + 1, to: list, now: now) == nil)
        let full = (0..<CompanionReminders.most).map { CompanionReminder(at: now.addingTimeInterval(Double($0) * 60), text: "n\($0)") }
        #expect(CompanionReminders.adding("x", inMinutes: 5, to: full, now: now) == nil)
        // A long text is cut, a key is taken out.
        #expect(CompanionReminders.clean(String(repeating: "я", count: 500))?.count == CompanionReminders.longest)
        #expect(CompanionReminders.clean("ключ sk-ant-abcdefghijklmnop")?.contains("sk-ant-") == false)
    }

    @Test func dueOnesAreSaidAndTheRestWait() {
        let list = [CompanionReminder(at: now.addingTimeInterval(-60), text: "раньше"), CompanionReminder(at: now, text: "сейчас"),
                    CompanionReminder(at: now.addingTimeInterval(60), text: "позже")]
        let (due, rest) = CompanionReminders.split(list, now: now)
        #expect(due.map(\.text) == ["раньше", "сейчас"] && rest.map(\.text) == ["позже"])
        #expect(CompanionReminders.said(list[0]) == "Напоминание: раньше")
        #expect(CompanionReminders.line(list[2], now: now).hasSuffix(" — позже"))
        #expect(CompanionReminders.set(list[2], now: now).hasPrefix("Напомню: ") && CompanionReminders.set(list[2], now: now).hasSuffix(" — позже."))
    }

    @Test func remindersAreKeptBetweenStarts() throws {
        let name = "reminders-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(CompanionReminders.load(from: defaults).isEmpty)
        let list = [CompanionReminder(at: now.addingTimeInterval(600), text: "b"), CompanionReminder(at: now, text: "a")]
        CompanionReminders.save(list, to: defaults)
        #expect(CompanionReminders.load(from: defaults).map(\.text) == ["a", "b"])
        CompanionReminders.save([], to: defaults)
        #expect(defaults.object(forKey: StorageKey.companionReminders) == nil)
    }

    @Test func theActionsAreNamedByThePersonsPhrase() {
        var known = CompanionActionTests.known
        func go(_ kind: String, _ target: String = "", _ task: String? = nil) -> Result<CompanionAction, CompanionAction.Problem>? {
            CompanionAction.resolve(kind: kind, target: target, task: task, known: known)
        }
        #expect(go("remind", "20", "Проверить деплой") == .success(.remind(minutes: 20, text: "Проверить деплой")))
        #expect(go("remind", "20", " ") == .failure(.noReminder) && go("remind", "soon", "x") == .failure(.noTime))
        #expect(go("remind", "0", "x") == .failure(.noTime) && go("remind", "20000", "x") == .failure(.noTime))
        // Set at once and said back; dropping them all waits for a «Да».
        #expect(!CompanionAction.remind(minutes: 20, text: "x").needsYes && CompanionAction.remind(minutes: 20, text: "secret").logName == "remind in 20 min")
        #expect(go("cancel_reminders") == .failure(.noReminders))
        known.reminders = 3
        #expect(go("cancel_reminders") == .success(.cancelReminders(count: 3)))
        #expect(CompanionAction.cancelReminders(count: 3).needsYes && CompanionAction.cancelReminders(count: 3).question == "Убираю все напоминания (3). Да?")
        #expect(go("repeat") == .success(.repeatLast) && !CompanionAction.repeatLast.needsYes)
        #expect(go("voice", "Faster") == .success(.voice(faster: true)) && go("voice", "slower") == .success(.voice(faster: false)))
        #expect(go("voice", "louder") == .failure(.unknown))
        // The main window's sections open like the other windows.
        #expect(go("open", "journal") == .success(.open(.journal)) && go("open", "skills") == .success(.open(.skills)) && go("open", "sessions") == .success(.open(.sessions)))
        for place in [CompanionAction.Place.sessions, .skills, .journal] { #expect(MainSection(rawValue: place.rawValue) != nil, "\(place)") }
        let prompt = CompanionTalk.prompt(question: "q", history: [], work: nil, name: "Lumen", language: "ru", nonce: "n", acts: known, time: "понедельник 18:20")
        #expect(prompt.user.contains("The time now: понедельник 18:20.") && prompt.system.contains(#""remind""#) && prompt.system.contains("sessions, skills, journal"))
    }

    @Test func whatIsLeftNamesTheReminders() {
        var left = CompanionLeft()
        #expect(left.isEmpty)
        left.reminders = ["18:40 — проверить деплой"]
        #expect(!left.isEmpty && left.story.contains("Напоминания") && left.story.contains("проверить деплой"))
    }
}
