/// An empty automatic queue can wait for a connection even while AVPlayer is paused.
enum NetworkWait {
    case none, resume, paused

    mutating func pause() {
        if self == .resume { self = .paused }
    }

    func shouldResume(ready: Bool, busy: Bool) -> Bool {
        self == .resume && ready && !busy
    }
}

struct LocalPlaybackQueue {
    var tracks: [Track] = []
    var index = 0
    var automatic = false
    var interruptedSession: String?
    var heard: Set<Int> = []
    var reachable = false

    func canReturn(online: Bool) -> Bool {
        automatic && online && reachable
    }

    mutating func select(_ position: Int) -> Track {
        index = position
        let track = tracks[position]
        if automatic { heard.insert(track.id) }
        return track
    }

    /// Shuffle is a queue edit, not a new playback session.
    mutating func shuffle(isPlayable: (Int) -> Bool) -> Bool {
        let available = tracks.filter { isPlayable($0.id) }
        guard !available.isEmpty else { return false }
        tracks = available.shuffled()
        index = 0
        return true
    }

    func nextIndex(isPlayable: (Int) -> Bool) -> Int? {
        if let next = tracks.indices.dropFirst(index + 1).first(where: { isPlayable(tracks[$0].id) }) {
            return next
        }
        guard automatic, tracks.indices.contains(index) else { return nil }
        let currentID = tracks[index].id
        return tracks.indices.prefix(index).shuffled().first {
            tracks[$0].id != currentID && isPlayable(tracks[$0].id)
        }
    }
}
