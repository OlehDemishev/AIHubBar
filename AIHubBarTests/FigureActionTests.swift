import Foundation
import Testing
@testable import AIHubBar

/// The skeleton's actions (docs/specs/SPEC-companion-life.md §3, §4, §8).
struct FigureActionTests {
    private let rest = FigurePose(mood: .working, time: 1)

    @Test func eachStartsAndEndsOnTheMoodsPose() {
        for action in FigureAction.allCases {
            #expect(action.apply(to: rest, at: 0) == rest, "\(action) starts where the mood is")
            #expect(action.apply(to: rest, at: action.duration) == rest, "\(action) is over")
            #expect(action.apply(to: rest, at: -1) == rest)
            let moves = stride(from: 0.0, to: action.duration, by: 0.05).contains { action.apply(to: rest, at: $0) != rest }
            #expect(moves, "\(action) moves")
        }
    }

    @Test func aJumpCrouchesLeavesTheFloorAndLands() {
        let d = FigureAction.jump.duration
        #expect(FigureAction.jump.apply(to: rest, at: 0.1 * d).squash < 1, "a crouch first")
        let heights = stride(from: 0.0, to: d, by: 0.02).map { FigureAction.jump.apply(to: rest, at: $0).jump }
        #expect((heights.max() ?? 0) > 0.25)
        #expect(FigureAction.jump.apply(to: rest, at: 0.8 * d).jump == 0, "back on the floor")
    }

    @Test func aSomersaultTurnsOverOnceAroundItsMiddle() {
        let d = FigureAction.somersault.duration
        let leans = stride(from: 0.0, to: d, by: 0.01).map { FigureAction.somersault.apply(to: rest, at: $0).lean }
        #expect((leans.min() ?? 0) < -6, "a whole turn")
        let upsideDown = stride(from: 0.0, to: d, by: 0.01).map { FigureAction.somersault.apply(to: rest, at: $0) }
            .first { abs($0.lean + .pi) < 0.1 }
        #expect((upsideDown?.jump ?? 0) > 1, "upside down, its feet are where its head was")
    }

    @Test func itKnocksThreeTimes() {
        #expect(FigureAction.knocks.count == 3)
        #expect(FigureAction.knocks.allSatisfy { $0 < FigureAction.knock.duration })
        let onKnock = FigureAction.knock.apply(to: rest, at: FigureAction.knocks[1]).rightSwing
        let between = FigureAction.knock.apply(to: rest, at: FigureAction.knocks[1] + 0.15).rightSwing
        #expect(onKnock > between)
    }

    @Test func whatItDoesByItselfFitsTheMood() {
        for mood in [CompanionMood.sleeping, .listening, .speaking, .thinking, .eating, .happy] {
            #expect(FigureAction.idle(mood: mood, figure: .retro).isEmpty, "nothing by itself while \(mood)")
        }
        #expect(FigureAction.idle(mood: .bored, figure: .waiter).contains(.wipe))
        #expect(!FigureAction.idle(mood: .bored, figure: .pixel).contains(.wipe))
        #expect(FigureAction.idle(mood: .stuck, figure: .retro).contains(.staticNoise))
        #expect(!FigureAction.idle(mood: .stuck, figure: .pixel).contains(.staticNoise))
        #expect(FigureAction.idle(mood: .calling, figure: .pixel) == [.knock])
    }

    @Test func eachIsGladInItsOwnWay() {
        #expect(FigureAction.cheer(figure: .pixel) == .bitJump)
        #expect(FigureAction.cheer(figure: .pixel, chance: 0.9) == .somersault)
        #expect(FigureAction.cheer(figure: .waiter) == .bow)
        #expect(FigureAction.cheer(figure: .retro) == .jump)
    }

    @Test func theGestureFitsTheAnswer() {
        #expect(FigureAction.gesture(for: "Какой проект открыть? Есть два.") == .tiltHead)
        #expect(FigureAction.gesture(for: "Готово! Тесты зелёные.") == .handsUp)
        #expect(FigureAction.gesture(for: "Осталось:\n- тесты\n- STATUS\n- PR") == .countFingers)
        #expect(FigureAction.gesture(for: "1. Сборка\n2. Тесты") == .countFingers)
        #expect(FigureAction.gesture(for: String(repeating: "Длинный ответ без вопроса. ", count: 10)) == .sideStep)
        #expect(FigureAction.gesture(for: "Хорошо.") == .nod)
    }

    @MainActor @Test func thePoseFollowsTheActionAndThePointer() {
        let now: TimeInterval = 1000
        let started = Date(timeIntervalSinceReferenceDate: now - FigureAction.wave.duration / 2)
        let waving = Figure3D.pose(figure: .retro, mood: .working, time: now,
                                   action: FigureActionState(action: .wave, started: started), look: .zero)
        #expect(waving.rightRaise > 2)
        let state = FigureActionState(action: .wave, started: started)
        #expect(!state.isOver(at: Date(timeIntervalSinceReferenceDate: now)))
        #expect(state.isOver(at: Date(timeIntervalSinceReferenceDate: now + FigureAction.wave.duration)))

        let looking = Figure3D.pose(figure: .retro, mood: .working, time: now, action: nil, look: CGPoint(x: 1, y: 0))
        #expect(looking.headYaw > Figure3D.pose(figure: .retro, mood: .working, time: now, action: nil, look: .zero).headYaw)
        let asleep = Figure3D.pose(figure: .retro, mood: .sleeping, time: now, action: nil, look: CGPoint(x: 1, y: 0))
        #expect(asleep.headYaw == FigurePose(mood: .sleeping, time: now).headYaw, "asleep, it doesn't follow the pointer")
    }

    @MainActor @Test func listeningRaisesItsAntennasButNotTheTray() {
        #expect(Figure3D.pose(figure: .retro, mood: .listening, time: 5, action: nil, look: .zero).extra == 1)
        #expect(Figure3D.pose(figure: .pixel, mood: .listening, time: 5, action: nil, look: .zero).extra == 1)
        #expect(Figure3D.pose(figure: .waiter, mood: .listening, time: 5, action: nil, look: .zero).extra == 0)
    }
}
