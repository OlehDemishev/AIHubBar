import SwiftUI
import Testing
@testable import AIHubBar

/// «Масштаб интерфейса»: the steps, how they read, and the text sizes they start from.
struct InterfaceScaleTests {
    @Test func steps() {
        #expect(PanelTextSize.allCases.map(\.scale) == [0.9, 1, 1.15, 1.3])
        #expect(PanelTextSize.allCases.map(\.title) == ["90 %", "100 %", "115 %", "130 %"])
    }

    /// The smallest text is 11 pt at 100 % (macOS draws captions at 10, smaller than the 1.0 mock-ups).
    @Test func baseSizes() {
        #expect(ScaledFont.baseSize(.caption) == 11)
        #expect(ScaledFont.baseSize(.body) == 13)
        #expect(ScaledFont.baseSize(.title2) == 17)
    }
}
