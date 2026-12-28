import Foundation

struct APIError: LocalizedError {
    let status: Int
    let code: String?
    let message: String

    var errorDescription: String? { message }
    var isUnauthorized: Bool { status == 401 }
    var isNotFound: Bool { status == 404 }
}

private struct ErrorEnvelope: Decodable {
    let error: String?
    let code: String?
}

final class OriginPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static func allows(_ source: URL?, _ target: URL?) -> Bool {
        guard let source, let target, let host = source.host, let scheme = source.scheme?.lowercased(),
              ["http", "https"].contains(scheme), target.scheme?.lowercased() == scheme,
              target.host?.lowercased() == host.lowercased(), target.user == nil, target.password == nil else { return false }
        let port = scheme == "https" ? 443 : 80
        return (source.port ?? port) == (target.port ?? port)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(Self.allows(task.originalRequest?.url, request.url) ? request : nil)
    }
}

/// Thin JSON client using a Bearer token or the password login cookie.
final class APIClient: @unchecked Sendable {
    let settings: Settings
    let session: URLSession
    /// Called on the main actor when the server answers 401 to an authed request.
    var onUnauthorized: (@MainActor () -> Void)?

    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }()

    init(settings: Settings) {
        self.settings = settings
        let cfg = URLSessionConfiguration.default
        cfg.httpCookieStorage = .shared
        cfg.httpCookieAcceptPolicy = .always
        cfg.urlCache = URLCache(memoryCapacity: 32 << 20, diskCapacity: 256 << 20)
        cfg.timeoutIntervalForRequest = 20
        session = URLSession(configuration: cfg, delegate: OriginPolicy(), delegateQueue: nil)
    }

    // MARK: URLs

    func url(_ path: String, query: [URLQueryItem] = []) throws -> URL {
        try url(path, query: query, baseURL: settings.baseURL)
    }

    private func url(_ path: String, query: [URLQueryItem], baseURL: String) throws -> URL {
        guard !baseURL.isEmpty, var comps = URLComponents(string: baseURL + path) else {
            throw APIError(status: 0, code: "bad_url", message: "Неверный адрес сервера")
        }
        if !query.isEmpty {
            comps.queryItems = (comps.queryItems ?? []) + query
            // Go decodes "+" in a query as a space; keep literal pluses literal.
            comps.percentEncodedQuery = comps.percentEncodedQuery?
                .replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = comps.url, OriginPolicy.allows(URL(string: baseURL), url) else {
            throw APIError(status: 0, code: "bad_url", message: "Неверный адрес сервера")
        }
        return url
    }

    func mediaItem(for url: URL) throws -> MediaItem {
        guard OriginPolicy.allows(URL(string: settings.baseURL), url) else { throw URLError(.badURL) }
        return MediaItem(url: url, headers: authHeaders())
    }

    func authHeaders() -> [String: String] {
        if let token = settings.token, !token.isEmpty {
            return ["Authorization": "Bearer \(token)"]
        }
        return [:]
    }

    func cookies(for url: URL) -> [HTTPCookie] {
        HTTPCookieStorage.shared.cookies(for: url) ?? []
    }

    private let artworkLock = NSLock()
    private var artworkToken: String?
    private var artworkCookies: Set<String> = []
    private var artworkIdentity = UUID()

    func artworkScope(_ url: URL) -> String {
        let token = settings.token
        let cookies = Set(self.cookies(for: url).map { "\($0.domain)|\($0.path)|\($0.name)=\($0.value)" })
        return artworkLock.withLock {
            if artworkToken != token || artworkCookies != cookies {
                artworkToken = token
                artworkCookies = cookies
                artworkIdentity = UUID()
            }
            return artworkIdentity.uuidString
        }
    }

    func artworkURL(trackId: Int, width: Int, revision: String? = nil) -> URL? {
        var query = [URLQueryItem(name: "w", value: String(width))]
        if let revision { query.append(.init(name: "revision", value: revision)) }
        return try? url("/api/artwork/\(trackId)", query: query)
    }

    func streamURL(for track: Track) -> URL? {
        let path = track.stream ?? "/api/stream/\(track.id)"
        let query = settings.mobileStream ? [URLQueryItem(name: "q", value: "mobile")] : []
        return try? url(path, query: query)
    }

    /// AVPlayer does not use URLSession, so the player asks for this switch when its
    /// stream fails. The next stream URL is then built on the fallback domain.
    func switchToFallback(after failedBase: String) -> Bool {
        guard failedBase == Settings.builtInServer, !failedBase.isEmpty else { return false }
        if settings.activateFallback(after: failedBase) != nil { return true }
        return !Settings.builtInFallbackServer.isEmpty && settings.baseURL == Settings.builtInFallbackServer
            && failedBase != settings.baseURL
    }

    // MARK: Requests

    func send(_ method: String, _ path: String, query: [URLQueryItem] = [],
              body: [String: Any]? = nil, redirectOn401: Bool = true,
              timeout: TimeInterval? = nil) async throws -> Data {
        var base = settings.baseURL
        var triedFallback = false
        while true {
            do {
                return try await performSend(method, path, query: query, body: body,
                                             redirectOn401: redirectOn401, timeout: timeout, baseURL: base)
            } catch {
                guard !triedFallback,
                      let e = error as? APIError,
                      Self.isUnavailable(e),
                      let fallback = settings.activateFallback(after: base) else { throw error }
                triedFallback = true
                base = fallback
            }
        }
    }

    private func performSend(_ method: String, _ path: String, query: [URLQueryItem],
                             body: [String: Any]?, redirectOn401: Bool,
                             timeout: TimeInterval?, baseURL: String) async throws -> Data {
        var req = URLRequest(url: try url(path, query: query, baseURL: baseURL))
        if path == "/api/services/yandex", body?["token"] != nil, req.url?.scheme?.lowercased() != "https" {
            throw APIError(status: 400, code: "https_required", message: "Для передачи токена подключитесь к Musik по HTTPS.")
        }
        req.httpMethod = method
        if let timeout { req.timeoutInterval = timeout }
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        for (k, v) in authHeaders() { req.setValue(v, forHTTPHeaderField: k) }
        if method != "GET" {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body ?? [:])
        }
        let data: Data
        let resp: URLResponse
        do {
            (data, resp) = try await session.data(for: req)
        } catch let e as URLError where e.code == .cancelled {
            throw CancellationError()
        } catch let e as URLError {
            throw APIError(status: 0, code: "network", message: Self.describe(e))
        }
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let env = try? decoder.decode(ErrorEnvelope.self, from: data)
            if status == 401 && redirectOn401, let handler = onUnauthorized {
                await handler()
            }
            throw APIError(status: status, code: env?.code,
                           message: env?.error ?? "Ошибка сервера (HTTP \(status))")
        }
        return data
    }

    func uploadServiceFile(_ file: URL, revision: String) async throws {
        let access = file.startAccessingSecurityScopedResource()
        defer { if access { file.stopAccessingSecurityScopedResource() } }
        let format = file.pathExtension.lowercased()
        guard ["mp3", "m4a", "flac", "opus", "ogg", "wav"].contains(format),
              let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size > 0, size <= 64 * 1024 * 1024 else {
            throw APIError(status: 422, code: "format", message: "Поддерживаются MP3, M4A, FLAC, Opus, Ogg и WAV до 64 МБ.")
        }
        var request = URLRequest(url: try url("/api/services/yandex/files"))
        request.httpMethod = "POST"
        request.timeoutInterval = 95
        for (name, value) in authHeaders() { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.setValue(revision, forHTTPHeaderField: "X-Musik-Revision")
        request.setValue(format, forHTTPHeaderField: "X-Musik-Format")
        let (data, response) = try await session.upload(for: request, fromFile: file)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401, let handler = onUnauthorized { await handler() }
        struct Receipt: Decodable { let queued: Bool }
        guard status == 200, (try? decoder.decode(Receipt.self, from: data))?.queued == true else {
            let error = try? decoder.decode(ErrorEnvelope.self, from: data)
            throw APIError(status: status, code: error?.code, message: error?.error ?? "Сервер не подтвердил загрузку.")
        }
    }

    func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try decoder.decode(type, from: data)
        } catch {
            throw APIError(status: 0, code: "decode", message: "Неожиданный ответ сервера")
        }
    }

    func get<T: Decodable>(_ path: String, query: [URLQueryItem] = [], timeout: TimeInterval? = nil,
                           as type: T.Type = T.self) async throws -> T {
        try decode(type, from: try await send("GET", path, query: query, timeout: timeout))
    }

    func post<T: Decodable>(_ path: String, _ body: [String: Any]? = nil, timeout: TimeInterval? = nil,
                            as type: T.Type = T.self) async throws -> T {
        try decode(type, from: try await send("POST", path, body: body, timeout: timeout))
    }

    /// Fetches raw bytes (artwork) with the same auth as API calls.
    func data(from url: URL) async throws -> Data {
        var target = url
        var triedFallback = false
        while true {
            do {
                return try await performData(from: target)
            } catch {
                guard !triedFallback,
                      let e = error as? APIError,
                      Self.isUnavailable(e),
                      let fallbackTarget = rehostedOnFallback(target) else { throw error }
                triedFallback = true
                target = fallbackTarget
            }
        }
    }

    private func performData(from url: URL) async throws -> Data {
        guard OriginPolicy.allows(URL(string: settings.baseURL), url) else { throw URLError(.badURL) }
        var req = URLRequest(url: url)
        for (k, v) in authHeaders() { req.setValue(v, forHTTPHeaderField: k) }
        let data: Data
        let resp: URLResponse
        do {
            (data, resp) = try await session.data(for: req)
        } catch let e as URLError where e.code == .cancelled {
            throw CancellationError()
        } catch let e as URLError {
            throw APIError(status: 0, code: "network", message: Self.describe(e))
        }
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw APIError(status: status, code: nil, message: "HTTP \(status)")
        }
        return data
    }

    /// Downloads audio with the same failover as JSON and artwork requests.
    func download(from url: URL, timeout: TimeInterval) async throws -> (URL, URLResponse) {
        var target = url
        var triedFallback = false
        while true {
            do {
                return try await performDownload(from: target, timeout: timeout)
            } catch {
                guard !triedFallback,
                      let e = error as? APIError,
                      Self.isUnavailable(e),
                      let fallbackTarget = rehostedOnFallback(target) else { throw error }
                triedFallback = true
                target = fallbackTarget
            }
        }
    }

    private func performDownload(from url: URL, timeout: TimeInterval) async throws -> (URL, URLResponse) {
        guard OriginPolicy.allows(URL(string: settings.baseURL), url) else { throw URLError(.badURL) }
        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        for (k, v) in authHeaders() { req.setValue(v, forHTTPHeaderField: k) }
        let tmp: URL
        let resp: URLResponse
        do {
            (tmp, resp) = try await session.download(for: req)
        } catch let e as URLError where e.code == .cancelled {
            throw CancellationError()
        } catch let e as URLError {
            throw APIError(status: 0, code: "network", message: Self.describe(e))
        }
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            try? FileManager.default.removeItem(at: tmp)
            throw APIError(status: status, code: nil, message: "HTTP \(status)")
        }
        return (tmp, resp)
    }

    /// Rehosts an internal URL on the fallback, preserving its escaped path and query.
    private func rehostedOnFallback(_ url: URL) -> URL? {
        let candidates = [settings.baseURL, Settings.builtInServer, Settings.builtInFallbackServer]
        guard let base = candidates.first(where: {
            !$0.isEmpty && (url.absoluteString == $0 || url.absoluteString.hasPrefix($0 + "/"))
        }), let fallback = settings.activateFallback(after: base) else { return nil }
        let suffix = url.absoluteString.dropFirst(base.count)
        guard let target = URL(string: fallback + String(suffix)) else { return nil }
        return target
    }

    private static func isUnavailable(_ e: APIError) -> Bool {
        (e.status == 0 && e.code == "network") || e.status >= 500
    }

    private static func describe(_ e: URLError) -> String {
        switch e.code {
        case .notConnectedToInternet: return "Нет сети"
        case .timedOut: return "Сервер не отвечает"
        case .cannotConnectToHost, .cannotFindHost: return "Не удаётся подключиться к серверу"
        default: return e.localizedDescription
        }
    }
}
