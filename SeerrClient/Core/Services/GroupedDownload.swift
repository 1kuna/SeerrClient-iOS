import Foundation

struct TVDownloadEpisode: Decodable, Identifiable, Sendable {
    let seasonNumber, episodeNumber: Int
    let code: String
    let title: String?
    let status: String
    let progress: Double
    let dlspeed: Double?
    let eta: Int?
    let readyToStart: Bool
    let streamPath, hash: String?
    var id: String { code }
    var label: String {
        switch status {
        case "downloading": return "Downloading \(Int(progress * 100))%"
        case "completed": return "In Library"
        default: return status.capitalized
        }
    }
}

struct TVDownloadQueue: Decodable, Identifiable, Sendable {
    let tmdbId, seriesId: Int
    let title: String
    let posterPath: String?
    let totalEpisodes, completedEpisodes, downloadingEpisodes, queuedEpisodes, failedEpisodes: Int
    let overallProgress: Double
    let currentEpisodeCode, currentEpisodeTitle: String?
    let currentProgress, dlspeed: Double
    let eta: Int?
    let readyToStart: Bool
    let streamPath, playNowHash: String?
    let episodes: [TVDownloadEpisode]
    var id: Int { seriesId }
    var active: Bool { downloadingEpisodes + queuedEpisodes > 0 }
}

struct GroupedDownload: Identifiable {
    struct Source {
        let title: String
        let release: String
        let tmdbId: Int?
        let isTV: Bool
        let posterPath: String?
        let progress: Double
        let item: PlayNowItem?
    }

    let id: String
    let tmdbId: Int?
    let title: String
    let isTV: Bool
    var posterPath: String?
    let queue: TVDownloadQueue?
    var episodes: [TVDownloadEpisode]
    var posterURL: URL? { posterPath.flatMap { URL(string: "https://image.tmdb.org/t/p/w342" + $0) } }
    var progress: Double {
        queue?.overallProgress ?? episodes.reduce(0) { $0 + $1.progress } / Double(max(1, episodes.count))
    }
    var summary: String {
        if let current = queue?.currentEpisodeCode {
            return "\(current) · \(Int((queue?.currentProgress ?? 0) * 100))%"
        }
        if let queue, queue.failedEpisodes > 0 && !queue.active { return "\(queue.failedEpisodes) failed" }
        if isTV { return "\(episodes.filter { $0.status == "completed" }.count) of \(episodes.count) episodes" }
        return "Downloading · \(Int(progress * 100))%"
    }

    private static func key(_ title: String) -> String {
        title.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    static func group(queues: [TVDownloadQueue], sources: [Source]) -> [Self] {
        var result = queues.map { q in
            Self(id: "queue-\(q.seriesId)", tmdbId: q.tmdbId, title: q.title, isTV: true,
                 posterPath: q.posterPath, queue: q, episodes: q.episodes)
        }
        let hashes = Set(queues.flatMap { $0.episodes.compactMap(\.hash) })
        for source in sources {
            let item = source.item
            if let hash = item?.hash, hashes.contains(hash) { continue }
            let raw = source.release.replacingOccurrences(of: "_", with: " ")
            // Unicode word boundaries can join dotted release names into one word.
            let match = raw.firstMatch(of: #/(?i)\bS(\d{1,3})(?:E(\d{1,4}))?\b/#.wordBoundaryKind(.simple))
            let season = match.flatMap { Int($0.output.1) } ?? 0
            let number = match?.output.2.flatMap { Int($0) } ?? 0
            let code = number > 0 ? String(format: "S%02dE%02d", season, number) : match.map { $0.output.0.uppercased() } ?? ""
            let tv = source.isTV || match != nil
            let title = match.map {
                String(raw[..<$0.range.lowerBound])
                    .replacingOccurrences(of: #"[ .\-]+(?:\(?(19|20)\d{2}\)?[ .\-]+)?$"#, with: "", options: .regularExpression)
                    .replacingOccurrences(of: ".", with: " ")
            } ?? source.title
            let name = match != nil && !title.isEmpty ? title : source.title
            let index = result.firstIndex { group in
                if let id = source.tmdbId, let other = group.tmdbId, id > 0, other > 0 {
                    return group.isTV == tv && id == other
                }
                return (tv == group.isTV || source.tmdbId == nil) && [key(name), key(title)].contains(key(group.title))
            }
            let ep = TVDownloadEpisode(seasonNumber: season, episodeNumber: number, code: code.isEmpty ? (item?.hash ?? source.release) : code,
                title: nil, status: source.progress >= 1 ? "completed" : "downloading", progress: source.progress,
                dlspeed: item?.dlspeed, eta: item?.eta, readyToStart: item?.readyToStart == true,
                streamPath: item?.streamPath, hash: item?.hash)
            if let index {
                if result[index].posterPath == nil { result[index].posterPath = source.posterPath }
                guard result[index].queue == nil else { continue }
                if let existing = result[index].episodes.firstIndex(where: { !tv || $0.code == ep.code }) {
                    let previous = result[index].episodes[existing]
                    if ep.readyToStart && !previous.readyToStart || ep.readyToStart == previous.readyToStart && ep.progress > previous.progress {
                        result[index].episodes[existing] = ep
                    }
                } else { result[index].episodes.append(ep) }
            } else {
                let id = (tv ? "tv-" : "movie-") + (source.tmdbId.map(String.init) ?? key(name))
                result.append(Self(id: id, tmdbId: source.tmdbId, title: name, isTV: tv,
                                   posterPath: source.posterPath, queue: nil, episodes: [ep]))
            }
        }
        for i in result.indices where result[i].queue == nil {
            result[i].episodes.sort { $0.code.localizedStandardCompare($1.code) == .orderedAscending }
        }
        return result.filter { group in
            guard let queue = group.queue else { return true }
            return queue.completedEpisodes < queue.totalEpisodes
        }
    }
}
