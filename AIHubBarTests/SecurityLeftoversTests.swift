import Foundation
import Testing
@testable import AIHubBar

/// The items of docs/SECURITY-AUDIT.md «Left» closed before 1.0.
struct SecurityLeftoversTests {
    @Test func anHoursLimitPerDevice() {
        var limit = Mobile.HourlyLimit(most: 2)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let taken = [limit.take("a", now: start), limit.take("a", now: start + 10), limit.take("a", now: start + 20),
                     limit.take("b", now: start + 20), limit.take("a", now: start + 3601)]
        #expect(taken == [true, true, false, true, true])
    }

    @Test func oneDeviceCannotPileUpContinuations() {
        let later = Mobile.LaterContinues(file: FileManager.default.temporaryDirectory
            .appending(path: "later-\(UUID().uuidString)").appending(path: "later-continues.json"))
        func item(_ n: Int, from: String) -> Mobile.LaterContinue {
            Mobile.LaterContinue(id: "\(from)-\(n)", at: .now, session: "s", text: "t", ifOpen: nil, from: from)
        }
        for n in 0..<Mobile.LaterContinues.perDevice {
            let added = later.add(item(n, from: "iPhone"))
            #expect(added)
        }
        let over = later.add(item(99, from: "iPhone"))
        let other = later.add(item(0, from: "iPad"))
        #expect(!over && other)
    }

    @Test func keysAreCutAndOrdinaryTextStays() {
        let key = "sk-ant-api03-" + String(repeating: "a", count: 30)
        #expect(CompanionTalk.withoutKeys("<code>\(key)</code>") == "<code>‹key›</code>")
        let plain = "Коммит 6b120399d14d97c4350dc146027d1dea583e64d0 в AIHubBar/Services/TelegramBotController.swift"
        #expect(CompanionTalk.withoutKeys(plain) == plain)
    }

    @Test(arguments: PermissionProfile.allCases) func noProfileWritesGitsOwnFolder(_ profile: PermissionProfile) {
        #expect(BackgroundPermissions.rules(profile).deny.contains("Edit(**/.git/**)"))
    }
}
