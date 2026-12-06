import Foundation
import Intents
import Security

/// Whether a Focus is on in macOS, for `CompanionFocus`. macOS tells only that one is on, never which.
///
/// It tells that only to an app signed with the «Communication Notifications» capability (docs/RELEASE.md «Focus»), and
/// only after the person allows it. A build without the capability does not show the setting and never asks.
enum CompanionFocusReader {
    static let entitlement = "com.apple.developer.usernotifications.communication"

    /// The capability is in this build's signature.
    static let isAvailable: Bool = {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        return (SecTaskCopyValueForEntitlement(task, entitlement as CFString, nil) as? Bool) == true
    }()

    static var isAllowed: Bool {
        isAvailable && INFocusStatusCenter.default.authorizationStatus == .authorized
    }

    /// nil when not allowed or macOS says nothing.
    static var isFocused: Bool? {
        isAllowed ? INFocusStatusCenter.default.focusStatus.isFocused : nil
    }

    /// macOS asks the person once; later calls return what they chose.
    static func ask() async -> Bool {
        guard isAvailable else { return false }
        return await INFocusStatusCenter.default.requestAuthorization() == .authorized
    }
}
