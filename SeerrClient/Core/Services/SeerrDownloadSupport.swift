import Foundation

enum QualityPreset: String, CaseIterable, Identifiable {
    case fourKCompact = "4k_compact"
    case hd1080p = "1080p"
    case fourKMax = "4k_max"

    var id: String { rawValue }

    private static let defaultsKey = "Cinera.preferredQualityPreset"
    private static let preferHDRKey = "Cinera.preferHDR"

    static var preferred: QualityPreset {
        get {
            guard let raw = UserDefaults.standard.string(forKey: defaultsKey),
                  let preset = QualityPreset(rawValue: raw) else {
                return .fourKCompact
            }
            return preset
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey)
        }
    }

    static var preferHDR: Bool {
        get {
            if UserDefaults.standard.object(forKey: preferHDRKey) != nil {
                return UserDefaults.standard.bool(forKey: preferHDRKey)
            }
            return false
        }
        set {
            UserDefaults.standard.set(newValue, forKey: preferHDRKey)
        }
    }

    var label: String {
        switch self {
        case .fourKCompact: return "Balanced (4K)"
        case .hd1080p: return "1080p HD"
        case .fourKMax: return "Best Available (4K HDR)"
        }
    }

    var next: QualityPreset {
        switch self {
        case .fourKCompact: return .hd1080p
        case .hd1080p: return .fourKMax
        case .fourKMax: return .fourKCompact
        }
    }

    func resolveProfileId(from profiles: [TVQualityProfile]) -> Int? {
        switch self {
        case .fourKCompact:
            return profiles.first(where: { $0.name.lowercased().contains("compact") })?.id
        case .hd1080p:
            return profiles.first(where: { $0.name.lowercased() == "hd-1080p" })?.id
                ?? profiles.first(where: { $0.name.lowercased().contains("1080") })?.id
        case .fourKMax:
            return profiles.first(where: { $0.name.lowercased() == "ultra-hd" })?.id
                ?? profiles.first(where: { $0.name.lowercased().contains("ultra") })?.id
        }
    }
}

struct UnifiedDownload: Identifiable {
    let id: String
    let title: String
    let progress: Double
    let speedBytesPerSec: Double?
    let etaSeconds: Int?
    let playNow: PlayNowItem?
    var tmdbId: Int? = nil
    var mediaType: String? = nil

    var formattedSpeed: String? {
        guard let bps = speedBytesPerSec, bps > 1024 else { return nil }
        let mb = bps / 1_048_576.0
        return mb >= 1 ? String(format: "%.1f MB/s", mb) : String(format: "%.0f KB/s", bps / 1024.0)
    }

    var formattedETA: String? {
        guard let secs = etaSeconds, secs > 0, secs < 86400 else { return nil }
        if secs < 60 { return "\(secs)s left" }
        let m = secs / 60
        let r = secs % 60
        return m < 10 && r > 0 ? "\(m)m \(r)s left" : "\(m)m left"
    }

    @MainActor
    static func merge(_ activeDownloads: [TVDownloadItem]) -> [UnifiedDownload] {
        var result: [UnifiedDownload] = []
        var matchedHashes = Set<String>()

        for dl in activeDownloads {
            let cleanTitle = PlayNowService.cleanDisplayTitle(dl.title)
            let pn = PlayNowService.shared.match(releaseTitle: dl.title, mediaTitle: cleanTitle, size: dl.size)
            if let pn { matchedHashes.insert(pn.hash) }
            result.append(UnifiedDownload(
                id: dl.id,
                title: cleanTitle,
                progress: pn?.progress ?? dl.progress,
                speedBytesPerSec: pn?.dlspeed,
                etaSeconds: pn?.eta,
                playNow: pn,
                tmdbId: dl.tmdbId,
                mediaType: dl.mediaType
            ))
        }

        // Show new Play Now downloads before Seerr’s next poll.
        for pn in PlayNowService.shared.items where matchedHashes.insert(pn.hash).inserted {
            result.append(UnifiedDownload(
                id: "pn-\(pn.hash)",
                title: PlayNowService.cleanDisplayTitle(pn.displayTitle ?? pn.name),
                progress: pn.progress,
                speedBytesPerSec: pn.dlspeed,
                etaSeconds: pn.eta,
                playNow: pn
            ))
        }
        return result
    }
}

extension TVSeerrService {
    var groupedDownloads: [GroupedDownload] {
        let catalog = trending + popularMovies + popularTV + watchlist + searchResults
        let sources = UnifiedDownload.merge(activeDownloads).map { row in
            let tv = row.mediaType == "tv"
            let media = catalog.first { $0.id == row.tmdbId && $0.isTV == tv }
            return GroupedDownload.Source(title: media?.displayTitle ?? row.title,
                release: row.playNow?.name ?? row.title, tmdbId: row.tmdbId, isTV: tv,
                posterPath: media?.posterPath, progress: row.progress, item: row.playNow)
        }
        return GroupedDownload.group(queues: PlayNowService.shared.tvQueues, sources: sources)
    }
}
