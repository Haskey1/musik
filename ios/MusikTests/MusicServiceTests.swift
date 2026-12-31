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

    func testYandexDownloadStatesDecodeAndStayActionable() throws {
        let payload = """
        {
          "linked":true,"daily":false,"revision":"next","queued":2,
          "tracks":[
            {"id":"1","artist":"A","title":"Queued","pending":false,"failed":false,"download_state":"queued","download_attempts":0},
            {"id":"2","artist":"A","title":"Retry","pending":false,"failed":false,"download_state":"retry_wait","download_error":"no_match","download_attempts":2},
            {"id":"3","artist":"A","title":"Failed","pending":false,"failed":false,"download_state":"failed","download_error":"no_match","download_attempts":5},
            {"id":"4","artist":"A","title":"Imported","track_id":42,"pending":false,"failed":false,"download_state":"in_library","download_attempts":1}
          ],"history":[]
        }
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let state = try decoder.decode(MusicServiceState.self, from: Data(payload.utf8))
        XCTAssertEqual(state.queued, 2)
        XCTAssertEqual(state.tracks[0].status, "В очереди на скачивание")
        XCTAssertEqual(state.tracks[1].status, "Повторим позже · попытка 2")
        XCTAssertTrue(state.tracks[1].downloadActive)
        XCTAssertEqual(state.tracks[2].status, "Не найдено · можно повторить")
        XCTAssertTrue(state.tracks[2].canDownload)
        XCTAssertFalse(state.tracks[0].canDownload)
        XCTAssertEqual(state.tracks[3].status, "В библиотеке")
        XCTAssertEqual(state.matched, Set([42]))
    }

    func testYandexAuthorizationUsesImplicitGrantAndState() throws {
        let url = YandexOAuth.authorizationURL(state: "expected-state")
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let items = components?.queryItems ?? []
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(url.host, "oauth.yandex.com")
        XCTAssertEqual(url.path, "/authorize")
        XCTAssertEqual(items.filter { $0.name == "response_type" }.map(\.value), ["token"])
        XCTAssertEqual(items.filter { $0.name == "state" }.map(\.value), ["expected-state"])
        XCTAssertEqual(items.filter { $0.name == "client_id" }.count, 1)
    }

    func testYandexCallbackAcceptsOnlyMatchingStateAndValidToken() throws {
        let token = "test_token-1234567890.~"
        let url = URL(string: "https://oauth.yandex.ru/verification_code#access_token=\(token)&token_type=bearer&expires_in=31536000&state=expected-state")!
        XCTAssertTrue(YandexOAuth.isCallback(url))
        XCTAssertEqual(YandexOAuth.token(from: url, expectedState: "expected-state"), token)
        XCTAssertNil(YandexOAuth.token(from: url, expectedState: "another-state"))
    }

    func testYandexCallbackSupportsCurrentOAuthHost() throws {
        let token = "test_token_1234567890"
        let url = URL(string: "https://oauth.yandex.com/verification_code#access_token=\(token)&expires_in=31536000&state=expected-state")!
        XCTAssertTrue(YandexOAuth.isCallback(url))
        XCTAssertEqual(YandexOAuth.token(from: url, expectedState: "expected-state"), token)
    }

    func testYandexCallbackSupportsDirectAuthorizationResponse() throws {
        let url = URL(string: "https://oauth.yandex.ru/authorize#access_token=test_token_1234567890&state=expected-state")!
        XCTAssertEqual(YandexOAuth.token(from: url, expectedState: "expected-state"), "test_token_1234567890")
    }

    func testYandexCallbackRejectsWrongOriginAndMalformedParameters() throws {
        let urls = [
            "http://oauth.yandex.ru/verification_code#access_token=test_token_1234567890&state=expected-state",
            "https://example.com/verification_code#access_token=test_token_1234567890&state=expected-state",
            "https://oauth.yandex.com.evil.example/verification_code#access_token=test_token_1234567890&state=expected-state",
            "https://user@oauth.yandex.ru/verification_code#access_token=test_token_1234567890&state=expected-state",
            "https://oauth.yandex.ru:444/verification_code#access_token=test_token_1234567890&state=expected-state",
            "https://oauth.yandex.ru/token#access_token=test_token_1234567890&state=expected-state",
            "https://oauth.yandex.ru/verification_code?access_token=test_token_1234567890&state=expected-state",
            "https://oauth.yandex.ru/verification_code#access_token=test_token_1234567890",
            "https://oauth.yandex.ru/verification_code#access_token=test_token_1234567890&state=expected-state&state=expected-state",
            "https://oauth.yandex.ru/verification_code#access_token=test_token_1234567890&access_token=test_token_1234567890&state=expected-state",
            "https://oauth.yandex.ru/verification_code#access_token=short&state=expected-state",
            "https://oauth.yandex.ru/verification_code#access_token=test_token_1234567890%2Fbad&state=expected-state"
        ]
        for rawURL in urls {
            let url = URL(string: rawURL)!
            XCTAssertNil(YandexOAuth.token(from: url, expectedState: "expected-state"), rawURL)
        }
    }

    func testYandexOAuthDenialIsCallbackWithoutToken() throws {
        let url = URL(string: "https://oauth.yandex.ru/verification_code#error=access_denied&state=expected-state")!
        XCTAssertTrue(YandexOAuth.isCallback(url))
        XCTAssertNil(YandexOAuth.token(from: url, expectedState: "expected-state"))
    }
}
