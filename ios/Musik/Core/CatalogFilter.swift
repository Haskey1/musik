import Foundation

struct CatalogFilter: Sendable {
    enum Mode: Sendable { case words, phrase }
    let mode: Mode
    private let terms: [String]

    init(_ query: String, mode: Mode) {
        self.mode = mode
        switch mode {
        case .words:
            terms = Self.fold(query).split(whereSeparator: { $0.isWhitespace }).map(String.init)
        case .phrase:
            let phrase = query.trimmingCharacters(in: .whitespaces)
            terms = phrase.isEmpty ? [] : [phrase]
        }
    }

    var isEmpty: Bool { terms.isEmpty }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    func tracks(_ source: [Track]) -> [Track] {
        switch mode {
        case .words: return filter(source) { [$0.title ?? "", $0.artist ?? "", $0.album ?? "", ($0.artists ?? []).joined(separator: " ")] }
        case .phrase: return filter(source) { [$0.title ?? "", $0.artist ?? "", $0.album ?? ""] }
        }
    }

    func filter<Item>(_ source: [Item], fields: (Item) -> [String]) -> [Item] {
        guard let phrase = terms.first else { return mode == .phrase ? source : [] }
        var result: [Item] = []
        for (i, item) in source.enumerated() {
            if i.isMultiple(of: 128), Task.isCancelled { return [] }
            let values = fields(item)
            switch mode {
            case .words:
                let hay = Self.fold(values.joined(separator: " "))
                if terms.allSatisfy({ hay.contains($0) }) { result.append(item) }
            case .phrase:
                if values.contains(where: { $0.localizedCaseInsensitiveContains(phrase) }) { result.append(item) }
            }
        }
        return result
    }

    static func background<T: Sendable>(_ operation: @escaping @Sendable () -> T) async -> T {
        let task = Task.detached(priority: .userInitiated) { operation() }
        return await withTaskCancellationHandler(operation: { await task.value }, onCancel: { task.cancel() })
    }
}

struct CatalogResults: Sendable {
    var tracks: [Track] = []
    var artists: [ArtistItem] = []
    var albums: [AlbumItem] = []
}

struct CatalogQuery: Hashable {
    let text: String
    let revision: Int

    func accepts(_ response: Self) -> Bool { self == response && !Task.isCancelled }
}

enum LoadIssue: Equatable {
    case offline, unauthorized, server, other

    static func from(_ error: Error) -> Self? {
        if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled { return nil }
        if let error = error as? APIError {
            if error.status == 0 && error.code == "network" { return .offline }
            if [401, 403].contains(error.status) { return .unauthorized }
            if error.status >= 500 { return .server }
        }
        if (error as? URLError)?.code == .notConnectedToInternet { return .offline }
        return .other
    }

    var message: String {
        switch self {
        case .offline: return "Нет связи с сервером"
        case .unauthorized: return "Нет доступа. Проверь вход"
        case .server: return "Сервер временно недоступен"
        case .other: return "Не удалось загрузить данные"
        }
    }
}

@MainActor
func loadResult<T>(_ operation: () async throws -> T) async -> Result<T, Error> {
    do { return .success(try await operation()) }
    catch { return .failure(error) }
}

extension Result where Failure == Error {
    var loadIssue: LoadIssue? {
        if case .failure(let error) = self { return LoadIssue.from(error) }
        return nil
    }
}
