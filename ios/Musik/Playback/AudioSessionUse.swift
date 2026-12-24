import AVFoundation
import MediaPlayer

@MainActor
enum AudioSessionUse {
    static let silence = Notification.Name("MusikSilenceAuxiliaryAudio")
    private static var main = false
    private static var other = Set<UUID>()
    static var hasAuxiliary: Bool { !other.isEmpty }

    static func mainStarted() {
        main = true
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    static func mainStopped() {
        main = false
        deactivateIfIdle()
    }

    static func acquire(_ id: UUID) {
        if other.insert(id).inserted { try? AVAudioSession.sharedInstance().setActive(true) }
    }

    static func release(_ id: UUID) {
        if other.remove(id) != nil { deactivateIfIdle() }
    }

    private static func deactivateIfIdle() {
        if !main && other.isEmpty {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    nonisolated static func shouldPause(reason: AVAudioSession.RouteChangeReason,
                                        previous: [AVAudioSession.Port], current: [AVAudioSession.Port]) -> Bool {
        guard reason == .oldDeviceUnavailable else { return false }
        return (previous.isEmpty || previous.contains { $0 != .builtInSpeaker && $0 != .builtInReceiver })
            && (current.isEmpty || current.contains(.builtInSpeaker) || current.contains(.builtInReceiver))
    }
}

enum TransportAction {
    case play, pause, toggle, next, previous, seek, like, dislike

    func status(hasTrack: Bool, busy: Bool, playable: Bool, canNavigate: Bool,
                canRate: Bool, seekable: Bool) -> MPRemoteCommandHandlerStatus {
        guard hasTrack else { return .noActionableNowPlayingItem }
        if self == .pause { return .success }
        guard !busy else { return .commandFailed }
        switch self {
        case .play, .toggle: return playable ? .success : .noSuchContent
        case .next, .previous: return canNavigate ? .success : .noSuchContent
        case .seek: return seekable ? .success : .commandFailed
        case .like, .dislike: return canRate ? .success : .commandFailed
        case .pause: return .success
        }
    }
}
