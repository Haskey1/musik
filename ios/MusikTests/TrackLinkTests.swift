import XCTest
@testable import Musik

final class TrackLinkTests: XCTestCase {
    func testSharedTrackLinks() throws {
        let base = "https://music.example/open/"
        let token = "42-" + String(repeating: "a", count: 32)
        func parse(_ path: String) throws -> Int? {
            AppState.sharedTrackID(try XCTUnwrap(URL(string: base + path)))
        }
        XCTAssertEqual(try parse("preview/" + token), 42)
        XCTAssertEqual(try parse("track/42?t=Title"), 42)
        XCTAssertNil(try parse("preview/42"))
        XCTAssertNil(try parse("preview/" + token + "/clip.mp3"))
        XCTAssertNil(try parse("preview/" + token + "/cover.jpg"))
        XCTAssertNil(try parse("track/-42"))
    }
}
