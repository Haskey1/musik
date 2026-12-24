import Foundation

/// A sheet keeps its origin until SwiftUI calls onDismiss, including during an interactive close.
struct PlayerPresentation {
    struct Destination {
        let route: Route
        let tab: Int
    }

    private(set) var sheetInFlight = false
    private(set) var sourceTab: Int?
    private var destination: Destination?
    private var originTab: Int?

    mutating func begin(sourceTab: Int?, originTab: Int) -> Bool {
        guard !sheetInFlight else { return false }
        sheetInFlight = true
        self.sourceTab = sourceTab
        self.originTab = originTab
        return true
    }

    mutating func route(_ route: Route, from tab: Int) -> Destination? {
        let request = Destination(route: route, tab: originTab ?? tab)
        guard sheetInFlight else { return request }
        destination = request
        return nil
    }

    mutating func didDismiss() -> Destination? {
        defer { self = Self() }
        return destination
    }
}

struct PendingHeart {
    let token = UUID()
    let occurrence: Int
    let requested: Bool

    func matches(_ pending: Self?, occurrence: Int) -> Bool {
        pending?.token == token && self.occurrence == occurrence
    }
}

enum PlayerMotionActivity {
    static func canTick(visible: Bool, foreground: Bool, paused: Bool) -> Bool {
        visible && foreground && !paused
    }
}

enum LyricsTiming {
    /// LRC timestamps are sorted; at equal timestamps the final line wins.
    static func activeIndex(in lines: [(time: Double, text: String)], position: Double) -> Int? {
        guard position.isFinite else { return nil }
        var low = 0
        var high = lines.count
        while low < high {
            let mid = low + (high - low) / 2
            if lines[mid].time <= position + 0.3 { low = mid + 1 }
            else { high = mid }
        }
        return low == 0 ? nil : low - 1
    }
}

struct ScrubDraft {
    let occurrence: Int
    var fraction: Double

    static func fraction(point: CGFloat, width: CGFloat) -> Double {
        guard width > 0, point.isFinite else { return 0 }
        return Double(min(1, max(0, point / width)))
    }

    func target(occurrence: Int, duration: Double) -> Double? {
        guard self.occurrence == occurrence, duration.isFinite, duration > 0 else { return nil }
        return fraction * duration
    }
}

struct LyricsFollowing<ID: Hashable> {
    private(set) var followed: ID?
    private(set) var suspended = false

    mutating func suspend() { suspended = true }

    mutating func resume() {
        suspended = false
        followed = nil
    }

    mutating func claim(_ id: ID, needsCentering: Bool) -> Bool {
        guard !suspended, needsCentering, followed != id else { return false }
        followed = id
        return true
    }
}
