import Foundation
import IOKit.ps

/// What the Mac runs on, as the system names it: «Battery Power» on its battery (`CompanionEnergy.battery`). Needs no
/// permission; a Mac without a battery always says the mains.
enum CompanionPower {
    static func source() -> String? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return nil }
        return IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?
    }
}
