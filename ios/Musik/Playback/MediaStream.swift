import AVFoundation
import UniformTypeIdentifiers

enum StreamFailure: Equatable {
    case unavailable, rejected, media

    enum Recovery { case stop, retryFallback, offline, advance }

    func recovery(local: Bool, online: Bool, switchServer: () -> Bool) -> Recovery {
        if self == .rejected { return .stop }
        if local { return .advance }
        if !online { return .offline }
        if self == .unavailable { return switchServer() ? .retryFallback : .offline }
        return .advance
    }

    static func classify(_ error: Error?, http: Int? = nil, log: Int? = nil) -> Self {
        var cause = error as NSError?
        var status = http
        var network = false
        for _ in 0..<8 {
            guard let e = cause else { break }
            if let response = e.userInfo["NSErrorFailingURLResponseKey"] as? HTTPURLResponse {
                status = status ?? response.statusCode
            }
            if e.domain == "Musik.HTTP" { status = status ?? e.code }
            if e.domain == NSURLErrorDomain {
                switch URLError.Code(rawValue: e.code) {
                case .timedOut, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost,
                     .dnsLookupFailed, .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff:
                    network = true
                case .userAuthenticationRequired: return .rejected
                default: break
                }
            }
            if e.domain == AVFoundationErrorDomain {
                if e.code == AVError.Code.contentIsNotAuthorized.rawValue { return .rejected }
            }
            cause = e.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        if let code = status ?? log {
            if (400...499).contains(code) { return .rejected }
            if (500...599).contains(code) { return .unavailable }
        }
        return network ? .unavailable : .media
    }
}

enum StallAction: Equatable {
    case wait, stop, tryFallback, offline

    static func shouldCheck(preparing: Bool, buffering: Bool, wantsPlayback: Bool,
                            online: Bool, elapsed: TimeInterval) -> Bool {
        wantsPlayback && (preparing || buffering) && elapsed >= (online ? 8 : 4)
    }

    static func decide(online: Bool, failure: StreamFailure, healthy: Bool?,
                       idle: TimeInterval, serverChanged: Bool) -> Self {
        if failure == .rejected { return .stop }
        guard online else { return .offline }
        // A successful health check doesn't guarantee that the stream is delivering bytes.
        if failure == .unavailable || healthy == false || serverChanged || idle >= 24 {
            return .tryFallback
        }
        return .wait
    }
}

/// AVFoundation owns scheduling and seeking. Authenticated requests go through a
/// same-origin URLSession so redirects cannot carry a bearer to another host.
final class MediaStream: NSObject, AVAssetResourceLoaderDelegate, URLSessionDataDelegate, @unchecked Sendable {
    private let url: URL
    private let headers: [String: String]
    private let queue = DispatchQueue(label: "musik.stream")
    private var requests: [Int: (AVAssetResourceLoadingRequest, URLSessionDataTask)] = [:]
    private var session: URLSession!
    private let statusLock = NSLock()
    private var failure: Int?
    private var transport: NSError?
    private var lastDataAt: TimeInterval = 0
    var lastDataTime: TimeInterval { statusLock.withLock { lastDataAt } }
    var networkFailure: Error? { statusLock.withLock { transport } }
    var httpFailure: Int? { statusLock.withLock { failure } }

    init(url: URL, headers: [String: String]) {
        self.url = url
        self.headers = headers
        super.init()
        let operations = OperationQueue()
        operations.maxConcurrentOperationCount = 1
        operations.underlyingQueue = queue
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = .shared
        config.timeoutIntervalForRequest = 15
        session = URLSession(configuration: config, delegate: self, delegateQueue: operations)
    }

    func invalidate() { session.invalidateAndCancel() }

    func asset() -> AVURLAsset {
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        parts.scheme = "musik-media"
        let asset = AVURLAsset(url: parts.url!)
        asset.resourceLoader.setDelegate(self, queue: queue)
        return asset
    }

    static func range(offset: Int64, length: Int?, current: Int64) -> String? {
        guard offset >= 0, current >= 0 else { return nil }
        let start = max(current, offset)
        guard let length else { return "bytes=\(start)-" }
        guard length > 0, Int64(length) <= Int64.max - offset else { return nil }
        let end = offset + Int64(length) - 1
        return start <= end ? "bytes=\(start)-\(end)" : nil
    }

    func resourceLoader(_ loader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        guard request.dataRequest != nil || request.contentInformationRequest != nil else { return false }
        let range: String
        if let data = request.dataRequest {
            guard let value = Self.range(offset: data.requestedOffset,
                                         length: data.requestsAllDataToEndOfResource ? nil : data.requestedLength,
                                         current: data.currentOffset) else { return false }
            range = value
        } else {
            range = "bytes=0-1"
        }
        var req = URLRequest(url: url)
        req.allHTTPHeaderFields = headers
        req.setValue(range, forHTTPHeaderField: "Range")
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let task = session.dataTask(with: req)
        requests[task.taskIdentifier] = (request, task)
        task.resume()
        return true
    }

    func resourceLoader(_ loader: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest) {
        if let id = requests.first(where: { $0.value.0 === request })?.key {
            requests.removeValue(forKey: id)?.1.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(OriginPolicy.allows(url, request.url) ? request : nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let (request, _) = requests[dataTask.taskIdentifier], let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            return
        }
        let range = http.value(forHTTPHeaderField: "Content-Range")
        let offset = request.dataRequest.map { max($0.requestedOffset, $0.currentOffset) } ?? 0
        guard (http.statusCode == 200 && offset == 0) ||
              (http.statusCode == 206 && range?.hasPrefix("bytes \(offset)-") == true) else {
            statusLock.withLock { failure = http.statusCode; transport = nil }
            requests[dataTask.taskIdentifier] = nil
            request.finishLoading(with: NSError(domain: "Musik.HTTP", code: http.statusCode))
            completionHandler(.cancel)
            return
        }
        statusLock.withLock { failure = nil; transport = nil }
        if let info = request.contentInformationRequest {
            info.contentType = http.mimeType.flatMap { UTType(mimeType: $0)?.identifier }
            info.contentLength = range?.split(separator: "/").last.flatMap { Int64($0) } ?? http.expectedContentLength
            info.isByteRangeAccessSupported = http.statusCode == 206 || http.value(forHTTPHeaderField: "Accept-Ranges") == "bytes"
        }
        if request.dataRequest == nil {
            requests[dataTask.taskIdentifier] = nil
            request.finishLoading()
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let request = requests[dataTask.taskIdentifier]?.0, let target = request.dataRequest else { return }
        if !data.isEmpty { statusLock.withLock { lastDataAt = ProcessInfo.processInfo.systemUptime } }
        if target.requestsAllDataToEndOfResource { target.respond(with: data); return }
        let left = target.requestedOffset + Int64(target.requestedLength) - max(target.currentOffset, target.requestedOffset)
        guard left > 0 else { return }
        target.respond(with: data.prefix(Int(left)))
        if data.count >= left {
            requests[dataTask.taskIdentifier] = nil
            request.finishLoading()
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let request = requests.removeValue(forKey: task.taskIdentifier)?.0 else { return }
        if let error {
            statusLock.withLock { transport = error as NSError }
            request.finishLoading(with: error)
        } else { request.finishLoading() }
    }
}

final class MediaItem: AVPlayerItem, @unchecked Sendable {
    let stream: MediaStream

    init(url: URL, headers: [String: String]) {
        stream = MediaStream(url: url, headers: headers)
        super.init(asset: stream.asset(), automaticallyLoadedAssetKeys: nil)
    }

    deinit { stream.invalidate() }
}
