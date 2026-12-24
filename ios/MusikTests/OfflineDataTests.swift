import Foundation
import UIKit
import XCTest
@testable import Musik

final class OfflineDataTests: XCTestCase {
    private func isolatedRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    @MainActor
    private func file(_ dir: URL) throws -> URL {
        let url = dir.appendingPathComponent(UUID().uuidString + ".m4a")
        try Data([1, 2, 3]).write(to: url)
        return url
    }

    @MainActor
    func testRevisionPersistsAndCurrentFileIsReusedAfterRestart() async throws {
        let root = isolatedRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        var transfers = 0
        let store = OfflineStore(root: root, transfer: { _, dir, revision in
            transfers += 1
            XCTAssertEqual(revision, "fixture-revision")
            return try? self.file(dir)
        }, revision: { _ in "fixture-revision" })
        store.save(Track(id: 1))
        await store.waitForSaves()
        XCTAssertEqual(store.saved[1]?.replacementRevision, "fixture-revision")
        XCTAssertEqual(transfers, 1)
        let reopened = OfflineStore(root: root)
        XCTAssertEqual(reopened.saved[1]?.replacementRevision, "fixture-revision")
        let oldFile = reopened.playableURL(1)
        XCTAssertNotNil(oldFile)
        reopened.refreshReplacedTrack(1, duration: 10, revision: "fixture-revision")
        XCTAssertEqual(reopened.playableURL(1), oldFile)
    }

    @MainActor
    func testRevisionChangesDuringTransfer() async {
        let root = isolatedRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        var actual = "first"
        var attempts: [String?] = []
        let store = OfflineStore(root: root, transfer: { _, dir, revision in
            attempts.append(revision)
            actual = "second"
            return try? self.file(dir)
        }, revision: { _ in actual })
        store.save(Track(id: 1))
        await store.waitForSaves()
        XCTAssertEqual(attempts, ["first", "second"])
        XCTAssertEqual(store.saved[1]?.replacementRevision, "second")
        let children = (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Offline").path)) ?? []
        XCTAssertEqual(children.filter { $0.hasSuffix(".m4a") }.count, 1)
    }

    @MainActor
    func testIndexFailureRetainsPreviousFileAndRecordAfterRestart() throws {
        let root = isolatedRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        var fail = false
        let store = OfflineStore(root: root, persist: { data, url in
            if fail { throw CocoaError(.fileWriteOutOfSpace) }
            try data.write(to: url, options: .atomic)
        })
        let dir = root.appendingPathComponent("Offline")
        let old = try file(dir)
        XCTAssertTrue(store.install(Track(id: 1), file: old, auto: false, revision: "old"))
        let staged = try file(dir)
        fail = true
        XCTAssertFalse(store.install(Track(id: 1), file: staged, auto: false, revision: "new"))
        store.removeAll()
        XCTAssertTrue(FileManager.default.fileExists(atPath: old.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.path))
        XCTAssertEqual(OfflineStore(root: root).saved[1]?.replacementRevision, "old")
    }

    @MainActor
    func testUnlikeCancelsPendingAndDiscardsCompletedTransfer() async {
        let root = isolatedRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let started = expectation(description: "started transfer")
        var finish: CheckedContinuation<Void, Never>?
        var transferred = [Int]()
        let store = OfflineStore(root: root, transfer: { track, dir, _ in
            transferred.append(track.id)
            if track.id == 1 { await withCheckedContinuation { finish = $0; started.fulfill() } }
            return try? self.file(dir)
        })
        store.autoSaveFavorites = true
        store.save(Track(id: 1), auto: true)
        store.save(Track(id: 2), auto: true)
        await fulfillment(of: [started], timeout: 2)
        store.favoriteChanged(Track(id: 2), favorited: false)
        store.favoriteChanged(Track(id: 1), favorited: false)
        finish?.resume()
        await store.waitForSaves()
        XCTAssertEqual(transferred, [1])
        XCTAssertTrue(store.saved.isEmpty)
        XCTAssertNil(OfflineStore(root: root).playableURL(1))
    }

    @MainActor
    func testManualSaveTakesPriorityDuringAutomaticTransfer() async {
        let root = isolatedRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let started = expectation(description: "started transfer")
        var finish: CheckedContinuation<Void, Never>?
        let store = OfflineStore(root: root, transfer: { _, dir, _ in
            await withCheckedContinuation { finish = $0; started.fulfill() }
            return try? self.file(dir)
        })
        let track = Track(id: 1)
        store.save(track, auto: true)
        await fulfillment(of: [started], timeout: 2)
        store.save(track)
        store.favoriteChanged(track, favorited: false)
        finish?.resume()
        await store.waitForSaves()
        XCTAssertEqual(OfflineStore(root: root).saved[1]?.auto, false)
    }

    @MainActor
    func testBatchIndexWrite() throws {
        let root = isolatedRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        var writes = 0
        let store = OfflineStore(root: root, persist: { data, url in
            writes += 1
            try data.write(to: url, options: .atomic)
        })
        for id in 1...4 {
            XCTAssertTrue(store.install(Track(id: id), file: try file(root.appendingPathComponent("Offline")), auto: false, revision: nil))
        }
        store.removeAll()
        XCTAssertEqual(writes, 5)
        XCTAssertTrue(OfflineStore(root: root).saved.isEmpty)
    }

    func testSearchQueryIdentityAndOrderWithDuplicates() {
        let previous = CatalogQuery(text: "рок", revision: 1)
        XCTAssertFalse(CatalogQuery(text: "jazz", revision: 1).accepts(previous))
        XCTAssertFalse(CatalogQuery(text: "рок", revision: 2).accepts(previous))
        XCTAssertTrue(previous.accepts(previous))
        let list = [Track(id: 3, artist: "Beyoncé", title: "Рок"),
                    Track(id: 1, title: "Jazz"),
                    Track(id: 3, artist: "BEYONCE", title: "рок")]
        XCTAssertEqual(CatalogFilter("рок beyonce", mode: .words).tracks(list).map(\.id), [3, 3])
        XCTAssertEqual(CatalogFilter("рок", mode: .phrase).tracks(list), [list[0], list[2]])
    }

    func testSearchCatalogSizes() {
        for size in [1_000, 10_000, 50_000] {
            let input = (0..<size).map { Track(id: $0, artist: $0 % 10 == 0 ? "Рок" : "Jazz", title: "Live \($0)") }
            let start = ContinuousClock.now
            let filtered = CatalogFilter("live рок", mode: .words).tracks(input)
            print("Catalog \(size): \(start.duration(to: .now))")
            XCTAssertEqual(filtered.count, size / 10)
            XCTAssertEqual(filtered.last?.id, size - 10)
        }
    }

    func testLoadClassification() {
        XCTAssertNil(LoadIssue.from(CancellationError()))
        XCTAssertEqual(LoadIssue.from(APIError(status: 0, code: "network", message: "")), .offline)
        XCTAssertEqual(LoadIssue.from(APIError(status: 401, code: nil, message: "")), .unauthorized)
        XCTAssertEqual(LoadIssue.from(APIError(status: 503, code: nil, message: "")), .server)
    }

    actor Counter {
        private(set) var value = 0
        func increment() { value += 1 }
    }

    func testImageRequestsCombineWithinScope() async {
        let loader = ImageLoader()
        let counter = Counter()
        let url = URL(fileURLWithPath: "/cover")
        let pixel = await MainActor.run {
            UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).pngData { _ in }
        }
        let fetch: @Sendable () async throws -> Data = {
            await counter.increment()
            try await Task.sleep(for: .milliseconds(50))
            return pixel
        }
        async let first = loader.image(url, scope: "a", fetch: fetch)
        async let second = loader.image(url, scope: "a", fetch: fetch)
        let (a, b) = await (first, second)
        XCTAssertNotNil(a)
        XCTAssertNotNil(b)
        let combined = await counter.value
        XCTAssertEqual(combined, 1)
        _ = await loader.image(url, scope: "b", fetch: fetch)
        let separated = await counter.value
        XCTAssertEqual(separated, 2)
    }

    func testArtworkTaskIdentityIncludesSizeAndOrigin() {
        let small = ArtworkView.LoadKey(trackId: 1, size: 96, server: "a", photo: nil, alternate: nil)
        XCTAssertNotEqual(small, .init(trackId: 1, size: 640, server: "a", photo: nil, alternate: nil))
        XCTAssertNotEqual(small, .init(trackId: 1, size: 96, server: "b", photo: nil, alternate: nil))
    }

    func testOpeningPlayerPreviewRequiresSameTrackServerAndRevision() {
        let key = ArtworkView.LoadKey(trackId: 7, size: 96, server: "a", photo: nil, alternate: nil, revision: "v2")
        XCTAssertTrue(key.matchesPlayer(track: 7, server: "a", revision: "v2"))
        XCTAssertFalse(key.matchesPlayer(track: 9, server: "a", revision: "v2"))
        XCTAssertFalse(key.matchesPlayer(track: 7, server: "b", revision: "v2"))
        XCTAssertFalse(key.matchesPlayer(track: 7, server: "a", revision: nil))
    }

    func testCredentialMigrationAndFailedUpdate() {
        var old: String? = "legacy fixture"
        var persisted: String?
        var keychainAvailable = false
        func storage() -> CredentialStorage {
            CredentialStorage(read: { persisted }, write: { value in
                guard keychainAvailable else { return false }
                persisted = value
                return true
            }, erase: { false }, legacy: { old }, eraseLegacy: { old = nil })
        }
        let unavailable = storage()
        XCTAssertEqual(unavailable.get(), old)
        XCTAssertNotNil(old)
        XCTAssertTrue(unavailable.hasWarning)
        unavailable.set("memory-only fixture")
        XCTAssertEqual(unavailable.get(), "memory-only fixture")
        XCTAssertNil(persisted)
        XCTAssertEqual(old, "legacy fixture")
        keychainAvailable = true
        let reopened = storage()
        XCTAssertEqual(reopened.get(), "legacy fixture")
        XCTAssertNil(old)
        XCTAssertFalse(reopened.hasWarning)
        reopened.set(nil)
        XCTAssertNil(reopened.get())
        XCTAssertTrue(reopened.hasWarning)
    }
}
