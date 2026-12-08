import Testing
@testable import AIHubBar

/// Features built but not released yet (`Availability`): hidden for everyone, shown to beta testers.
@MainActor
struct AvailabilityTests {
    @Test func releasedOrBeta() {
        #expect(!Availability.shows(released: false, beta: false), "not released: hidden")
        #expect(Availability.shows(released: false, beta: true), "beta testers see it")
        #expect(Availability.shows(released: true, beta: false), "released: everyone sees it")
        #expect(Availability.shows(released: true, beta: true))
    }

    @Test func followsBetaUpdates() {
        // A switch of its own, so the app's shared one (and other tests) is left alone.
        let beta = Availability.Beta()
        #expect(!beta.isOn, "«Бета-версии» is off until the app says otherwise")
        #expect(!beta.shows(false))
        #expect(beta.shows(true))
        beta.isOn = true
        #expect(beta.shows(false))
        #expect(beta.shows(true))
    }

    @Test func flagsReadTheSharedSwitch() {
        let shared = Availability.Beta.shared
        #expect(Availability.phoneApp == shared.shows(Availability.Released.phoneApp))
        #expect(Availability.pro == shared.shows(Availability.Released.pro))
        #expect(Availability.windowsApp == shared.shows(Availability.Released.windowsApp))
    }
}
