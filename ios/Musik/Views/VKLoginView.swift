import AuthenticationServices
import CryptoKit
import SwiftUI

struct VKLoginView: View {
    @StateObject private var login = VKLoginTest()

    var body: some View {
        List {
            Section {
                Button("Войти через VK ID") { login.start() }
                    .disabled(login.busy)
                if login.busy { ProgressView() }
                if let status = login.status { Text(status) }
            } footer: {
                Text("Проверка входа для этой установки Musik.")
            }
        }
        .collectionScreen("VK Музыка")
        .onDisappear { login.cancel() }
    }
}

@MainActor
private final class VKLoginTest: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    @Published var busy = false
    @Published var status: String?
    private let appID = "55008587"
    private let redirect = "vk55008587://vk.ru/blank.html"
    private var browser: ASWebAuthenticationSession?
    private var attempt: UUID?
    private weak var window: UIWindow?
    private var exchange: Task<Void, Never>?

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        window ?? ASPresentationAnchor()
    }

    func cancel() {
        attempt = nil
        browser?.cancel()
        browser = nil
        exchange?.cancel()
        exchange = nil
        busy = false
    }

    func start() {
        guard !busy else { return }
        window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?.keyWindow
        guard window != nil else { status = "Не удалось открыть окно входа."; return }
        let verifier = UUID().uuidString + UUID().uuidString
        let state = UUID().uuidString
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        var url = URLComponents(string: "https://id.vk.ru/authorize")!
        url.queryItems = items(["client_id": appID, "redirect_uri": redirect, "response_type": "code",
                                "state": state, "code_challenge": challenge, "code_challenge_method": "S256"])
        let id = UUID()
        attempt = id
        busy = true
        status = nil
        let session = ASWebAuthenticationSession(url: url.url!, callbackURLScheme: "vk55008587") { [weak self] callback, error in
            Task { @MainActor in
                guard let self, self.attempt == id else { return }
                self.browser = nil
                guard error == nil, let callback else {
                    self.busy = false
                    self.status = "Вход прерван."
                    return
                }
                self.exchange = Task { await self.finish(callback, state: state, verifier: verifier, id: id) }
            }
        }
        session.presentationContextProvider = self
        browser = session
        if !session.start() { cancel(); status = "Не удалось открыть VK ID." }
    }

    private func items(_ values: [String: String]) -> [URLQueryItem] {
        values.map { URLQueryItem(name: $0.key, value: $0.value) }
    }

    private func finish(_ url: URL, state: String, verifier: String, id: UUID) async {
        guard attempt == id else { return }
        defer { if attempt == id { busy = false } }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ key: String) -> String? {
            let matches = query.filter { $0.name == key }
            return matches.count == 1 ? matches.first?.value : nil
        }
        guard url.scheme == "vk55008587", url.host == "vk.ru", url.path == "/blank.html",
              value("state") == state, let code = value("code"), let device = value("device_id") else {
            status = "VK ID не подтвердил запрос входа."
            return
        }
        var form = URLComponents()
        form.queryItems = items(["grant_type": "authorization_code", "client_id": appID, "redirect_uri": redirect,
                                 "code": code, "device_id": device, "state": state, "code_verifier": verifier])
        var request = URLRequest(url: URL(string: "https://id.vk.ru/oauth2/auth")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = form.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        do {
            let (data, response) = try await session.data(for: request)
            guard attempt == id else { return }
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let result = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let token = result["access_token"] as? String, !token.isEmpty,
                  let user = result["user_id"] as? NSNumber else {
                status = "VK ID отклонил обмен кода. Проверь настройки iOS-приложения в кабинете VK."
                return
            }
            status = "Вход подтверждён · VK ID " + user.stringValue
        } catch {
            if attempt == id { status = "Не удалось получить ответ VK ID. Попробуй ещё раз." }
        }
    }
}
