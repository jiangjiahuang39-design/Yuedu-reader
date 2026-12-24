import Foundation
import Testing
@testable import yuedu_app

@Suite("Online cover search (disabled)")
struct OnlineCoverSearchServiceTests {
    @Test("external web cover search returns no results")
    func disabledReturnsEmpty() async {
        let covers = await OnlineCoverSearchService.searchCovers(name: "三體", author: "劉慈欣")
        #expect(covers.isEmpty)
    }
}
