import SwiftUI
import UIKit
import WebKit

enum YandexAuth {
    private static let appID = "ru.yandex.music"
    private static let authVersion = "7.33.2(733022870)"
    private static let authUserAgent = "com.yandex.mobile.auth.sdk/7.33.2.733022870"
    private static let musicClient = "YandexMusicAndroid/24023131"
    private static let xTokenClientID = "c0ebe342af7d48fbbbfcf2d2eedb8f9e"
    private static let xTokenClientSecret = "ad0a908f0aa341a182a37ecd75bc319e"
    private static let musicClientID = "23cabbbdc6cd418abb4b39c32c41195d"
    private static let musicClientSecret = "53bc75238f0c4d08a118e51fe9203300"
    private static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    }

    static func authorizationRequest(deviceID: String, model: String) -> URLRequest {
        var components = URLComponents(string: "https://passport.yandex.ru/am")!
        components.queryItems = [
            URLQueryItem(name: "lang", value: "ru"),
            URLQueryItem(name: "app_id", value: appID),
            URLQueryItem(name: "app_platform", value: "ios"),
            URLQueryItem(name: "manufacturer", value: "Apple"),
            URLQueryItem(name: "model", value: model),
            URLQueryItem(name: "am_version_name", value: authVersion),
            URLQueryItem(name: "app_version_name", value: appVersion),
            URLQueryItem(name: "device_id", value: deviceID),
            URLQueryItem(name: "theme", value: "dark"),
            URLQueryItem(name: "source", value: "null"),
            URLQueryItem(name: "device_name", value: model),
            URLQueryItem(name: "uuid", value: deviceID),
            URLQueryItem(name: "nosocial", value: "false"),
            URLQueryItem(name: "auth_type", value: "yandex,lite,social,pdd,children"),
            URLQueryItem(name: "reg_type", value: "neophonish"),
            URLQueryItem(name: "noreturn", value: "0"),
            URLQueryItem(name: "enable_2fa", value: "false"),
            URLQueryItem(name: "mode", value: "welcome")
        ]
        var request = URLRequest(url: components.url!)
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        request.setValue(appID, forHTTPHeaderField: "X-Requested-With")
        return request
    }

    static func trackID(from url: URL) -> String? {
        guard url.scheme?.lowercased() == "https",
              url.host?.lowercased() == "passport.yandex.ru",
              url.user == nil, url.password == nil, (url.port ?? 443) == 443,
              url.path == "/am/finish",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              items.filter({ $0.name == "status" }).map(\.value) == ["ok"] else { return nil }
        let values = items.filter { $0.name == "track_id" || $0.name == "trackId" }.compactMap(\.value)
        guard values.count == 1, (1...256).contains(values[0].count) else { return nil }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        guard values[0].unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        return values[0]
    }

    static func xTokenRequest(deviceID: String, model: String, trackID: String, cookieHeader: String) -> URLRequest {
        var components = URLComponents(string: "https://mobileproxy.passport.yandex.net/1/bundle/oauth/token_by_sessionid")!
        components.queryItems = deviceQuery(deviceID: deviceID, model: model, includeModel: true)
        var request = mobileRequest(components: components, body: [
            URLQueryItem(name: "client_id", value: xTokenClientID),
            URLQueryItem(name: "client_secret", value: xTokenClientSecret),
            URLQueryItem(name: "track_id", value: trackID)
        ])
        request.setValue("passport.yandex.ru", forHTTPHeaderField: "Ya-Client-Host")
        request.setValue(cookieHeader, forHTTPHeaderField: "Ya-Client-Cookie")
        return request
    }

    static func musicTokenRequest(deviceID: String, model: String, xToken: String) -> URLRequest {
        var components = URLComponents(string: "https://mobileproxy.passport.yandex.net/1/token")!
        components.queryItems = deviceQuery(deviceID: deviceID, model: model, includeModel: false)
        return mobileRequest(components: components, body: [
            URLQueryItem(name: "access_token", value: xToken),
            URLQueryItem(name: "client_id", value: musicClientID),
            URLQueryItem(name: "client_secret", value: musicClientSecret),
            URLQueryItem(name: "grant_type", value: "x-token"),
            URLQueryItem(name: "payment_auth_retpath", value: "https://passport.yandex.ru/closewebview")
        ])
    }

    static func cookieHeader(from cookies: [HTTPCookie]) -> String {
        let accepted = cookies.filter { cookie in
            let domain = cookie.domain.lowercased()
            return (domain == "yandex.ru" || domain.hasSuffix(".yandex.ru")) &&
                validCookieName(cookie.name) && validCookieValue(cookie.value)
        }
        return accepted.sorted {
            if $0.domain != $1.domain { return $0.domain < $1.domain }
            if $0.path != $1.path { return $0.path < $1.path }
            return $0.name < $1.name
        }.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    static func accessToken(from data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = object["access_token"] as? String,
              (16...2048).contains(token.count) else { return nil }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._~-")
        guard token.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        return token
    }

    static func requestToken(_ request: URLRequest, session: URLSession) async throws -> String {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let token = accessToken(from: data) else { throw YandexAuthError.invalidResponse }
        return token
    }

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldHandleCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        return URLSession(configuration: configuration, delegate: YandexAuthRedirectPolicy(), delegateQueue: nil)
    }

    private static func deviceQuery(deviceID: String, model: String, includeModel: Bool) -> [URLQueryItem] {
        var items = [
            URLQueryItem(name: "manufacturer", value: "Apple"),
            URLQueryItem(name: "app_platform", value: "iPhone"),
            URLQueryItem(name: "am_version_name", value: authVersion),
            URLQueryItem(name: "app_id", value: appID),
            URLQueryItem(name: "app_version_name", value: appVersion),
            URLQueryItem(name: "am_app", value: "\(appID)+\(appVersion)"),
            URLQueryItem(name: "deviceid", value: deviceID),
            URLQueryItem(name: "device_id", value: deviceID)
        ]
        if includeModel { items.insert(URLQueryItem(name: "model", value: model), at: 1) }
        return items
    }

    private static func mobileRequest(components: URLComponents, body: [URLQueryItem]) -> URLRequest {
        var request = URLRequest(url: components.url!)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue(authUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(musicClient, forHTTPHeaderField: "X-Yandex-Music-Client")
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        var form = URLComponents()
        form.queryItems = body
        request.httpBody = Data((form.percentEncodedQuery ?? "").utf8)
        return request
    }

    private static func validCookieName(_ value: String) -> Bool {
        validCookieValue(value) && !value.contains("=")
    }

    private static func validCookieValue(_ value: String) -> Bool {
        !value.isEmpty && !value.contains(";") && !value.contains("\r") && !value.contains("\n")
    }
}

private enum YandexAuthError: Error {
    case invalidResponse
}

private final class YandexAuthRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor
private final class YandexLoginModel: NSObject, ObservableObject, WKNavigationDelegate {
    @Published private(set) var isLoading = true
    @Published private(set) var isExchanging = false
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    @Published private(set) var issue: String?
    @Published private(set) var token: String?

    let webView: WKWebView
    private var deviceID = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    private var attempt = 0
    private var finished = false
    private var exchangeTask: Task<Void, Never>?
    private var session = YandexAuth.makeSession()

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        reload()
    }

    func reload() {
        attempt += 1
        exchangeTask?.cancel()
        exchangeTask = nil
        deviceID = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        finished = false
        issue = nil
        token = nil
        isExchanging = false
        isLoading = true
        webView.stopLoading()
        webView.load(YandexAuth.authorizationRequest(deviceID: deviceID, model: UIDevice.current.model))
    }

    func cancel() {
        attempt += 1
        finished = true
        exchangeTask?.cancel()
        exchangeTask = nil
        isLoading = false
        webView.stopLoading()
        webView.navigationDelegate = nil
        session.invalidateAndCancel()
    }

    func goBack() {
        guard !isExchanging else { return }
        finished = false
        issue = nil
        webView.goBack()
    }

    func goForward() {
        guard !isExchanging else { return }
        finished = false
        issue = nil
        webView.goForward()
    }

    private func updateNavigation() {
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
    }

    private func complete(_ trackID: String) {
        guard !finished else { return }
        finished = true
        isLoading = true
        isExchanging = true
        issue = nil
        webView.stopLoading()
        let currentAttempt = attempt
        webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
            Task { @MainActor [weak self] in
                guard let self, self.attempt == currentAttempt, self.finished else { return }
                self.exchange(trackID: trackID, cookies: cookies, attempt: currentAttempt)
            }
        }
    }

    private func exchange(trackID: String, cookies: [HTTPCookie], attempt: Int) {
        let cookieHeader = YandexAuth.cookieHeader(from: cookies)
        guard !cookieHeader.isEmpty else {
            exchangeFailed(attempt: attempt)
            return
        }
        let session = session
        let deviceID = deviceID
        let model = UIDevice.current.model
        exchangeTask = Task { [weak self] in
            do {
                let xToken = try await YandexAuth.requestToken(
                    YandexAuth.xTokenRequest(deviceID: deviceID, model: model, trackID: trackID, cookieHeader: cookieHeader),
                    session: session
                )
                let musicToken = try await YandexAuth.requestToken(
                    YandexAuth.musicTokenRequest(deviceID: deviceID, model: model, xToken: xToken),
                    session: session
                )
                guard !Task.isCancelled, let self, self.attempt == attempt else { return }
                self.isLoading = false
                self.token = musicToken
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.exchangeFailed(attempt: attempt)
            }
        }
    }

    private func exchangeFailed(attempt: Int) {
        guard self.attempt == attempt else { return }
        isLoading = false
        isExchanging = false
        issue = "Яндекс ID не подтвердил вход. Проверь сеть и попробуй ещё раз."
        updateNavigation()
    }

    private func failed(_ error: Error) {
        guard !finished, (error as NSError).code != NSURLErrorCancelled else { return }
        isLoading = false
        issue = "Не удалось открыть Яндекс ID. Проверь сеть и попробуй ещё раз."
        updateNavigation()
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let scheme = navigationAction.request.url?.scheme?.lowercased(),
              ["http", "https"].contains(scheme) else {
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if let url = navigationResponse.response.url, let trackID = YandexAuth.trackID(from: url) {
            complete(trackID)
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard !finished else { return }
        isLoading = true
        issue = nil
        updateNavigation()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let url = webView.url, let trackID = YandexAuth.trackID(from: url) {
            complete(trackID)
        } else if !finished {
            isLoading = false
        }
        updateNavigation()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failed(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failed(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard !finished else { return }
        isLoading = false
        issue = "Страница Яндекс ID закрылась. Попробуй открыть её ещё раз."
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil,
           ["http", "https"].contains(navigationAction.request.url?.scheme?.lowercased() ?? "") {
            webView.load(navigationAction.request)
        }
        return nil
    }
}

private struct YandexWebView: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct YandexLoginView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = YandexLoginModel()
    let onToken: (String) -> Void

    var body: some View {
        NavigationStack {
            ZStack {
                YandexWebView(webView: model.webView)
                if model.isLoading && model.issue == nil {
                    ProgressView(model.isExchanging ? "Завершаем вход…" : "Открываем Яндекс ID…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(uiColor: .systemBackground))
                }
                if let issue = model.issue {
                    VStack(spacing: 16) {
                        Image(systemName: "exclamationmark.circle")
                            .font(.largeTitle).foregroundStyle(Theme.accentBright)
                        Text(issue).multilineTextAlignment(.center)
                        Button("Повторить") { model.reload() }.buttonStyle(PrimaryButtonStyle())
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(uiColor: .systemBackground))
                }
            }
            .navigationTitle("Яндекс ID")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    Button { model.goBack() } label: {
                        Label("Назад", systemImage: "chevron.left")
                    }.labelStyle(.iconOnly).disabled(!model.canGoBack || model.isExchanging)
                    Button { model.goForward() } label: {
                        Label("Вперёд", systemImage: "chevron.right")
                    }.labelStyle(.iconOnly).disabled(!model.canGoForward || model.isExchanging)
                    Spacer()
                    Button { model.reload() } label: {
                        Label("Обновить", systemImage: "arrow.clockwise")
                    }.labelStyle(.iconOnly)
                }
            }
            .onChange(of: model.token) { _, token in
                guard let token else { return }
                onToken(token)
                dismiss()
            }
            .onDisappear { model.cancel() }
        }
    }
}
