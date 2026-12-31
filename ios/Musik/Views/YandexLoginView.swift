import SwiftUI
import WebKit

enum YandexOAuth {
    private static let clientID = "23cabbbdc6cd418abb4b39c32c41195d"
    private static let callbackHosts = Set(["oauth.yandex.ru", "oauth.yandex.com"])
    private static let callbackPaths = Set(["/authorize", "/verification_code"])

    static func authorizationURL(state: String) -> URL {
        var components = URLComponents(string: "https://oauth.yandex.com/authorize")!
        components.queryItems = [
            URLQueryItem(name: "response_type", value: "token"),
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "state", value: state)
        ]
        return components.url!
    }

    static func isCallback(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              callbackHosts.contains(url.host?.lowercased() ?? ""),
              url.user == nil, url.password == nil, (url.port ?? 443) == 443,
              callbackPaths.contains(url.path),
              let fragment = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedFragment,
              !fragment.isEmpty else { return false }
        return true
    }

    static func token(from url: URL, expectedState: String) -> String? {
        guard isCallback(url) else { return nil }
        let values = fragmentValues(url)
        guard values["state"] == [expectedState],
              let tokens = values["access_token"], tokens.count == 1 else { return nil }
        let token = tokens[0]
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._~-")
        guard (16...2048).contains(token.count), !token.isEmpty,
              token.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        return token
    }

    private static func fragmentValues(_ url: URL) -> [String: [String]] {
        guard let fragment = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedFragment else { return [:] }
        var result: [String: [String]] = [:]
        for pair in fragment.split(separator: "&", omittingEmptySubsequences: true) {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let name = String(parts[0]).removingPercentEncoding else { continue }
            let value = parts.count == 2 ? String(parts[1]).removingPercentEncoding ?? "" : ""
            result[name, default: []].append(value)
        }
        return result
    }
}

@MainActor
private final class YandexLoginModel: NSObject, ObservableObject, WKNavigationDelegate {
    @Published private(set) var isLoading = true
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    @Published private(set) var issue: String?
    @Published private(set) var token: String?

    let webView: WKWebView
    private var expectedState = UUID().uuidString
    private var finished = false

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
        expectedState = UUID().uuidString
        finished = false
        issue = nil
        token = nil
        isLoading = true
        webView.load(URLRequest(url: YandexOAuth.authorizationURL(state: expectedState)))
    }

    func cancel() {
        finished = true
        isLoading = false
        webView.stopLoading()
        webView.navigationDelegate = nil
    }

    func goBack() {
        finished = false
        issue = nil
        webView.goBack()
    }

    func goForward() {
        finished = false
        issue = nil
        webView.goForward()
    }

    private func updateNavigation() {
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
    }

    private func complete(_ url: URL) {
        guard !finished, YandexOAuth.isCallback(url) else { return }
        finished = true
        isLoading = false
        if let token = YandexOAuth.token(from: url, expectedState: expectedState) {
            self.token = token
        } else {
            issue = "Яндекс ID не подтвердил вход. Закрой окно или попробуй ещё раз."
        }
    }

    private func failed(_ error: Error) {
        guard !finished, (error as NSError).code != NSURLErrorCancelled else { return }
        isLoading = false
        issue = "Не удалось открыть Яндекс ID. Проверь сеть и попробуй ещё раз."
        updateNavigation()
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        if YandexOAuth.isCallback(url) {
            decisionHandler(.cancel)
            complete(url)
            updateNavigation()
            return
        }
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading = true
        issue = nil
        updateNavigation()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false
        if let url = webView.url { complete(url) }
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
                    ProgressView("Открываем Яндекс ID…")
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
                    }.labelStyle(.iconOnly).disabled(!model.canGoBack)
                    Button { model.goForward() } label: {
                        Label("Вперёд", systemImage: "chevron.right")
                    }.labelStyle(.iconOnly).disabled(!model.canGoForward)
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
