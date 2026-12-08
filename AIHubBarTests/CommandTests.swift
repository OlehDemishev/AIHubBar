import Foundation
import Testing
@testable import AIHubBar

struct DiskTextTests {
    @Test func freeSpaceIsWrittenAsFinderDoes() {
        let text = DiskSpace.text(15_700_000_000)
        #expect(text.contains("15,7") || text.contains("15.7"))
    }
}
