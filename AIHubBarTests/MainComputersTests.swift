import Testing
@testable import AIHubBar

/// «Компьютеры» in variant D: which computer the main window's sidebar row opens.
struct MainComputersTests {
    @Test func pickFromSidebar() {
        #expect(ComputerPick(sidebar: "computer:self") == .thisMac)
        #expect(ComputerPick(sidebar: "computer:4F2B") == .machine("4F2B"))
        #expect(ComputerPick(sidebar: "phone:abc") == .phone("abc"))
        #expect(ComputerPick(sidebar: "computers") == nil)
        #expect(ComputerPick(sidebar: "sessions") == nil)
    }
}
