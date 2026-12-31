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

    func testYandexAuthorizationStartsPassportSession() throws {
        let request = YandexAuth.authorizationRequest(deviceID: "test-device", model: "iPhone")
        let url = try XCTUnwrap(request.url)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(url.host, "passport.yandex.ru")
        XCTAssertEqual(url.path, "/am")
        XCTAssertEqual(items.filter { $0.name == "app_id" }.map(\.value), ["ru.yandex.music"])
        XCTAssertEqual(items.filter { $0.name == "app_platform" }.map(\.value), ["ios"])
        XCTAssertEqual(items.filter { $0.name == "device_id" }.map(\.value), ["test-device"])
        XCTAssertEqual(items.filter { $0.name == "uuid" }.map(\.value), ["test-device"])
        XCTAssertEqual(items.filter { $0.name == "mode" }.map(\.value), ["welcome"])
        XCTAssertNil(items.first { $0.name == "response_type" || $0.name == "redirect_uri" })
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Requested-With"), "ru.yandex.music")
    }

    func testYandexPassportFinishExtractsOnlySingleValidTrackID() throws {
        let snakeCase = URL(string: "https://passport.yandex.ru/am/finish?status=ok&track_id=test-track-123")!
        let camelCase = URL(string: "https://passport.yandex.ru/am/finish?trackId=test-track-123&status=ok")!
        XCTAssertEqual(YandexAuth.trackID(from: snakeCase), "test-track-123")
        XCTAssertEqual(YandexAuth.trackID(from: camelCase), "test-track-123")

        let urls = [
            "http://passport.yandex.ru/am/finish?status=ok&track_id=test-track-123",
            "https://example.com/am/finish?status=ok&track_id=test-track-123",
            "https://passport.yandex.ru.evil.example/am/finish?status=ok&track_id=test-track-123",
            "https://user@passport.yandex.ru/am/finish?status=ok&track_id=test-track-123",
            "https://passport.yandex.ru:444/am/finish?status=ok&track_id=test-track-123",
            "https://passport.yandex.ru/am/finish?status=error&track_id=test-track-123",
            "https://passport.yandex.ru/am/finish?status=ok&status=ok&track_id=test-track-123",
            "https://passport.yandex.ru/am/finish?status=ok&track_id=one&trackId=two",
            "https://passport.yandex.ru/am/finish?status=ok",
            "https://passport.yandex.ru/am/finish?status=ok&track_id=bad%2Ftrack",
            "https://passport.yandex.ru/am/other?status=ok&track_id=test-track-123"
        ]
        for rawURL in urls {
            XCTAssertNil(YandexAuth.trackID(from: URL(string: rawURL)!), rawURL)
        }
    }

    func testYandexXTokenRequestUsesSessionCookieAndFormBody() throws {
        let request = YandexAuth.xTokenRequest(
            deviceID: "test-device", model: "iPhone", trackID: "test-track-123", cookieHeader: "sessionid=test-cookie"
        )
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.host, "mobileproxy.passport.yandex.net")
        XCTAssertEqual(request.url?.path, "/1/bundle/oauth/token_by_sessionid")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Ya-Client-Host"), "passport.yandex.ru")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Ya-Client-Cookie"), "sessionid=test-cookie")
        XCTAssertFalse(request.httpShouldHandleCookies)
        let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(query.filter { $0.name == "device_id" }.map(\.value), ["test-device"])
        XCTAssertEqual(query.filter { $0.name == "deviceid" }.map(\.value), ["test-device"])
        XCTAssertEqual(query.filter { $0.name == "model" }.map(\.value), ["iPhone"])
        let body = try formItems(request)
        XCTAssertEqual(body.filter { $0.name == "track_id" }.map(\.value), ["test-track-123"])
        XCTAssertEqual(body.filter { $0.name == "client_id" }.count, 1)
        XCTAssertEqual(body.filter { $0.name == "client_secret" }.count, 1)
    }

    func testYandexMusicTokenRequestExchangesXTokenWithoutRedirectURL() throws {
        let request = YandexAuth.musicTokenRequest(deviceID: "test-device", model: "iPhone", xToken: "test_x_token_1234567890")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.host, "mobileproxy.passport.yandex.net")
        XCTAssertEqual(request.url?.path, "/1/token")
        let body = try formItems(request)
        XCTAssertEqual(body.filter { $0.name == "access_token" }.map(\.value), ["test_x_token_1234567890"])
        XCTAssertEqual(body.filter { $0.name == "grant_type" }.map(\.value), ["x-token"])
        XCTAssertEqual(body.filter { $0.name == "payment_auth_retpath" }.map(\.value), ["https://passport.yandex.ru/closewebview"])
        XCTAssertEqual(body.filter { $0.name == "client_secret" }.count, 1)
        let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertNil(query.first { $0.name == "redirect_uri" })
    }

    func testYandexCookieHeaderIncludesOnlyYandexCookies() throws {
        let cookies = [
            cookie(name: "sessionid", value: "first==", domain: "passport.yandex.ru"),
            cookie(name: "foreign", value: "ignored", domain: "example.com"),
            cookie(name: "yandexuid", value: "second", domain: ".yandex.ru")
        ]
        XCTAssertEqual(YandexAuth.cookieHeader(from: cookies), "yandexuid=second; sessionid=first==")
    }

    func testYandexTokenSessionDoesNotPersistCookiesOrCache() {
        let session = YandexAuth.makeSession()
        defer { session.finishTasksAndInvalidate() }
        XCTAssertFalse(session.configuration.httpShouldHandleCookies)
        XCTAssertEqual(session.configuration.httpCookieAcceptPolicy, .never)
        XCTAssertNil(session.configuration.httpCookieStorage)
        XCTAssertNil(session.configuration.urlCache)
        XCTAssertEqual(session.configuration.requestCachePolicy, .reloadIgnoringLocalCacheData)
    }

    func testYandexTokenResponseRejectsMissingOrMalformedTokens() throws {
        let valid = Data(#"{"access_token":"test_token-1234567890.~"}"#.utf8)
        XCTAssertEqual(YandexAuth.accessToken(from: valid), "test_token-1234567890.~")
        let invalid = [
            Data(#"{"error":"access_denied"}"#.utf8),
            Data(#"{"access_token":"short"}"#.utf8),
            Data(#"{"access_token":"test_token_1234567890/bad"}"#.utf8),
            Data("not-json".utf8)
        ]
        for data in invalid { XCTAssertNil(YandexAuth.accessToken(from: data)) }
    }

    private func formItems(_ request: URLRequest) throws -> [URLQueryItem] {
        let data = try XCTUnwrap(request.httpBody)
        let query = try XCTUnwrap(String(data: data, encoding: .utf8))
        return URLComponents(string: "?\(query)")?.queryItems ?? []
    }

    private func cookie(name: String, value: String, domain: String) -> HTTPCookie {
        HTTPCookie(properties: [
            .name: name, .value: value, .domain: domain, .path: "/", .secure: "TRUE"
        ])!
    }
}
