import XCTest
@testable import Musik

final class MusicServiceTests: XCTestCase {
    func testMorningPlanPreservesSourceIDsAndWeekdays() throws {
        let payload = """
        {"enabled":true,"days":[1,2,3,4,5],"time":"07:05","limits":{"wave":20,"8":10}}
        """
        let plan = try JSONDecoder().decode(MorningPlan.self, from: Data(payload.utf8))
        XCTAssertEqual(plan.summary, "По будням · 07:05")
        XCTAssertEqual(plan.total, 30)
        let encoded = try JSONSerialization.data(withJSONObject: plan.payload)
        XCTAssertEqual(try JSONDecoder().decode(MorningPlan.self, from: encoded), plan)
    }

    func testLibrarySeparatesMissingTracksFromHistoryAndCountsDistinctFavorites() throws {
        let payload = """
        {
          "linked":true,"daily":false,"revision":"test","has_source":false,"can_upload":true,
          "tracks":[
            {"id":"1","artist":"A","title":"B","track_id":42,"pending":false,"failed":false},
            {"id":"2","artist":"A","title":"B","track_id":42,"pending":false,"failed":false},
            {"id":"00000000-0000-0000-0000-000000000001","artist":"","title":"C","track_id":null,"pending":true,"failed":false}
          ],
          "history":[
            {"id":"3","artist":"A","title":"D","imported_at":"2026-01-01T00:00:00Z","pending":false,"failed":false}
          ]
        }
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let state = try decoder.decode(MusicServiceState.self, from: Data(payload.utf8))
        XCTAssertEqual(state.matched, Set([42]))
        XCTAssertEqual(state.canUpload, true)
        XCTAssertEqual(state.hasSource, false)
        XCTAssertEqual(state.missing.map(\.id), ["00000000-0000-0000-0000-000000000001"])
        XCTAssertEqual(state.missing.first?.status, "В очереди")
        XCTAssertEqual(state.history.map(\.id), ["3"])
        XCTAssertNotNil(state.history.first?.importedAt)
    }
}
