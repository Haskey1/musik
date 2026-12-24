import Foundation

struct RecapStory: Decodable {
    struct Together: Decodable {
        let since: String
        let plays, hours, tracks: Int
    }
    struct Month: Decodable {
        let month, plays: Int
        let track: ListeningTrack
    }

    let together: Together?
    let first: ListeningTrack?
    let firstAt: String
    let plays, tracks, artists, singles: Int
    let days: [String]
    let streak: Int
    let streakEnd: String
    let hours: [Int]
    let bestDay: String
    let daySeconds, dayPlays: Int
    let dayTrack: ListeningTrack?
    let tempo: Int
    let minorPercent: Int?
    let genres: [String]?
    let genreCount: Int?
    let typical, surprise, secondChance: ListeningTrack?
    let skips: Int
    let companion: ListeningTrack?
    let visits, discoveries: Int
    let radio: [ListeningTrack]?
    let album, albumArtist: String
    let albumPlays, albumTracks: Int
    let albumTrack: ListeningTrack?
    let months: [Month]?

    static let monthNames = ["Январь","Февраль","Март","Апрель","Май","Июнь",
                             "Июль","Август","Сентябрь","Октябрь","Ноябрь","Декабрь"]
    static func date(_ stamp: String, year: Bool = false) -> String {
        let parts = stamp.prefix(10).split(separator: "-")
        let names = ["января","февраля","марта","апреля","мая","июня","июля",
                     "августа","сентября","октября","ноября","декабря"]
        guard parts.count == 3, let m = Int(parts[1]), (1...12).contains(m),
              let d = Int(parts[2]) else { return stamp }
        return "\(d) \(names[m-1])" + (year ? " \(parts[0])" : "")
    }

    var peak: Int { hours.firstIndex(of: hours.max() ?? 0) ?? 0 }
    var daypart: (name: String, percentage: Int) {
        let part = min(3, peak / 6)
        let count = hours.dropFirst(6 * part).prefix(6).reduce(0,+)
        return (["ночью","утром","днём","вечером"][part], Int((Double(count) * 100 / Double(max(1,plays))).rounded()))
    }

    // Rules use observed behavior. Keep the evidence next to each label.
    var character: (name: String, reason: String)? {
        guard plays >= 30, tracks >= 5, days.count >= 3 else { return nil }
        if tracks * 4 <= plays {
            return ("Однолюб", "На каждый трек приходится в среднем \(plays / tracks) \(RussianCount.plays(plays / tracks)). К любимому звуку хочется возвращаться.")
        }
        if hours.prefix(6).reduce(0,+) * 2 > plays {
            return ("Ночной меломан", "Больше половины твоих прослушиваний — между полуночью и шестью утра.")
        }
        if discoveries * 5 >= tracks {
            return ("Коллекционер", "Из радио в твоё избранное попал каждый пятый трек или даже больше.")
        }
        if singles * 2 > tracks {
            return ("Исследователь", "Из \(tracks) треков \(singles) прозвучали всего раз. Похоже, тебе всегда интересно, что там дальше.")
        }
        if tempo >= 145 {
            return ("Энергия", "Медианный темп твоих треков — \(tempo) ударов в минуту. Под такую музыку трудно усидеть на месте.")
        }
        if let months, months.count >= 3, Set(months.map { $0.track.artist }).count >= 3 {
            return ("По настроению", "За эти месяцы на первом месте у тебя побывали как минимум три разных исполнителя.")
        }
        if let n = genreCount, n >= 12 {
            return ("Вне жанров", "В твоей музыке встретились \(n) разных жанровых тегов. Одним словом такой вкус не описать.")
        }
        if artists * 2 >= tracks {
            return ("Искатель своего", "На \(tracks) разных треков у тебя \(artists) исполнителей. Похоже, ты выбираешь песни по одной.")
        }
        return ("На повторе", "Треков, которые ты включал снова, — \(tracks - singles) из \(tracks).")
    }
}

extension RecapPayload {
    func storyPages(_ s: RecapStory) -> [RecapPage] {
        var result: [RecapPage] = [.intro, .welcome]
        if s.first?.hasRecapMetadata == true { result.append(.first) }
        if stats.listenedSeconds >= 1 { result.append(.time) }
        if s.tracks > 1 { result.append(.world) }
        if s.streak >= 3 { result.append(.streak) }
        if s.hours.count == 24 && s.plays >= 10 { result.append(.clock) }
        if s.days.count > 1 && s.daySeconds >= 60 { result.append(.day) }
        if s.tempo > 0 { result.append(.pulse) }
        if (s.genres?.count ?? 0) >= 2 { result.append(.dna) }
        if s.character != nil { result.append(.character) }
        if s.surprise?.hasRecapMetadata == true { result.append(.surprise) }
        if s.secondChance?.hasRecapMetadata == true && s.skips > 0 { result.append(.secondChance) }
        if let t = s.companion, t.hasRecapMetadata, t.trackId != trackOfYear?.trackId,
           t.trackId != s.secondChance?.trackId, t.trackId != s.surprise?.trackId { result.append(.companion) }
        if s.discoveries > 0 { result.append(.discoveries) }
        if !s.album.isEmpty && s.albumTracks > 1 { result.append(.album) }
        if (s.months?.count ?? 0) > 1 { result.append(.months) }
        if rankedTracks.count > 1 { result.append(.tracks) }
        if trackOfYear != nil { result.append(.track) }
        if rankedArtists.count > 1 { result.append(.artists) }
        if artistOfYear != nil { result.append(.artist) }
        return result + [.finish, .goodbye]
    }

    func storyMusic(_ page: RecapPage, _ s: RecapStory) -> [ListeningTrack] {
        let familiar = s.typical ?? chart.last
        let track: ListeningTrack?
        switch page {
        case .intro, .welcome: track = chart.last
        case .first: track = s.first
        case .time, .world, .streak, .clock: track = chart.dropFirst().first ?? familiar
        case .day: track = s.dayTrack
        case .pulse, .dna, .character: track = familiar
        case .surprise: track = s.surprise
        case .secondChance: track = s.secondChance
        case .companion: track = s.companion
        case .discoveries: track = s.radio?.first
        case .album: track = s.albumTrack
        case .months: return s.months?.map(\.track) ?? []
        case .track, .finish: track = trackOfYear
        case .tracks: track = chart.dropFirst().first
        case .artists, .artist: track = artistTrack
        case .goodbye, .repeatTrack: return []
        }
        return [track ?? familiar].compactMap { $0 }
    }
}
