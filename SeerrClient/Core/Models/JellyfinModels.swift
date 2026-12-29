// JellyfinModels.swift
// SeerrClient
//
// Codable models for Jellyfin authentication, library browsing (Movies, TV Shows,
// Seasons, Episodes, Continue Watching), and native HLS video streaming.

import Foundation

// MARK: - JellyfinAuthResponse

public struct JellyfinAuthResponse: Codable, Sendable {
    public let user: JellyfinUser
    public let accessToken: String
    public let serverId: String?

    enum CodingKeys: String, CodingKey {
        case user = "User"
        case accessToken = "AccessToken"
        case serverId = "ServerId"
    }
}

public struct JellyfinUser: Codable, Sendable {
    public let id: String
    public let name: String?

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
    }
}

// MARK: - JellyfinItemsResponse

public struct JellyfinItemsResponse: Codable, Sendable {
    public let items: [JellyfinItem]
    public let totalRecordCount: Int?

    enum CodingKeys: String, CodingKey {
        case items = "Items"
        case totalRecordCount = "TotalRecordCount"
    }
}

// MARK: - JellyfinItem

public struct JellyfinChapter: Codable, Sendable, Hashable {
    public let startPositionTicks: Int64?
    public let name: String?

    enum CodingKeys: String, CodingKey {
        case startPositionTicks = "StartPositionTicks"
        case name = "Name"
    }

    public init(startPositionTicks: Int64? = nil, name: String? = nil) {
        self.startPositionTicks = startPositionTicks
        self.name = name
    }

    public var startSeconds: Double {
        Double(startPositionTicks ?? 0) / 10_000_000.0
    }
}

public struct JellyfinItem: Codable, Sendable, Identifiable, Hashable {
    public let id: String
    public let name: String
    public let type: String
    public let productionYear: Int?
    public let overview: String?
    public let runTimeTicks: Int64?
    public let communityRating: Double?
    public let officialRating: String?
    public let seriesId: String?
    public let seriesName: String?
    public let seasonId: String?
    public let parentIndexNumber: Int?
    public let indexNumber: Int?
    public let providerIds: [String: String]?
    public let userData: JellyfinUserData?
    public let mediaSources: [JellyfinMediaSource]?
    public let chapters: [JellyfinChapter]?
    public let imageTags: [String: String]?
    public let backdropImageTags: [String]?

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case type = "Type"
        case productionYear = "ProductionYear"
        case overview = "Overview"
        case runTimeTicks = "RunTimeTicks"
        case communityRating = "CommunityRating"
        case officialRating = "OfficialRating"
        case seriesId = "SeriesId"
        case seriesName = "SeriesName"
        case seasonId = "SeasonId"
        case parentIndexNumber = "ParentIndexNumber"
        case indexNumber = "IndexNumber"
        case providerIds = "ProviderIds"
        case userData = "UserData"
        case mediaSources = "MediaSources"
        case chapters = "Chapters"
        case imageTags = "ImageTags"
        case backdropImageTags = "BackdropImageTags"
    }

    public init(
        id: String,
        name: String,
        type: String,
        productionYear: Int? = nil,
        overview: String? = nil,
        runTimeTicks: Int64? = nil,
        communityRating: Double? = nil,
        officialRating: String? = nil,
        seriesId: String? = nil,
        seriesName: String? = nil,
        seasonId: String? = nil,
        parentIndexNumber: Int? = nil,
        indexNumber: Int? = nil,
        providerIds: [String: String]? = nil,
        userData: JellyfinUserData? = nil,
        mediaSources: [JellyfinMediaSource]? = nil,
        chapters: [JellyfinChapter]? = nil,
        imageTags: [String: String]? = nil,
        backdropImageTags: [String]? = nil
    ) {
        self.id = id
        self.name = name
        self.type = type
        self.productionYear = productionYear
        self.overview = overview
        self.runTimeTicks = runTimeTicks
        self.communityRating = communityRating
        self.officialRating = officialRating
        self.seriesId = seriesId
        self.seriesName = seriesName
        self.seasonId = seasonId
        self.parentIndexNumber = parentIndexNumber
        self.indexNumber = indexNumber
        self.providerIds = providerIds
        self.userData = userData
        self.mediaSources = mediaSources
        self.chapters = chapters
        self.imageTags = imageTags
        self.backdropImageTags = backdropImageTags
    }

    // MARK: - Computed Metadata

    /// Display title with redundant trailing `(YYYY)` stripped when it matches `productionYear`.
    public var cleanDisplayName: String {
        let base = seriesName ?? name
        if let yr = productionYear {
            let suffix = " (\(yr))"
            if base.hasSuffix(suffix) {
                return String(base.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
            }
        }
        return base
    }

    public var primaryImageTag: String? { imageTags?["Primary"] }
    public var hasBackdropImage: Bool { !(backdropImageTags ?? []).isEmpty }

    public var isMovie: Bool { type == "Movie" }
    public var isSeries: Bool { type == "Series" }
    public var isEpisode: Bool { type == "Episode" }

    public var tmdbId: Int? {
        guard let raw = providerIds?["Tmdb"] ?? providerIds?["tmdb"] else { return nil }
        return Int(raw)
    }

    /// Total runtime in seconds (`1 tick = 100 nanoseconds`).
    public var durationSeconds: Double {
        guard let runTimeTicks, runTimeTicks > 0 else { return 0 }
        return Double(runTimeTicks) / 10_000_000.0
    }

    /// Formatted runtime (e.g. `"3h 48m"` or `"47m"`).
    public var durationText: String? {
        let totalMinutes = Int((durationSeconds / 60.0).rounded())
        guard totalMinutes > 0 else { return nil }
        let hours = totalMinutes / 60
        let mins = totalMinutes % 60
        if hours > 0 {
            return mins > 0 ? "\(hours)h \(mins)m" : "\(hours)h"
        }
        return "\(mins)m"
    }

    /// Resume position in seconds.
    public var resumeSeconds: Double {
        guard let ticks = userData?.playbackPositionTicks, ticks > 0 else { return 0 }
        return Double(ticks) / 10_000_000.0
    }

    /// Resume fraction `0.0...1.0`.
    public var resumeProgress: Double {
        if let pct = userData?.playedPercentage, pct > 0 {
            return min(max(pct / 100.0, 0), 1)
        }
        guard durationSeconds > 0, resumeSeconds > 0 else { return 0 }
        return min(max(resumeSeconds / durationSeconds, 0), 1)
    }

    public var hasResumePosition: Bool {
        resumeSeconds > 15 && resumeProgress < 0.96
    }

    public var textSubtitleStreams: [JellyfinMediaStream] {
        (mediaSources?.first?.mediaStreams ?? []).filter {
            $0.type == "Subtitle" && ($0.isTextSubtitleStream == true || ["subrip", "srt", "vtt", "webvtt", "ass", "ssa", "mov_text", "tx3g"].contains(($0.codec ?? "").lowercased()))
        }
    }

    public var episodeCode: String? {
        guard let s = parentIndexNumber, let e = indexNumber else { return nil }
        return String(format: "S%02dE%02d", s, e)
    }

    public var primaryVideoStream: JellyfinMediaStream? {
        mediaSources?.first?.mediaStreams?.first(where: { $0.type == "Video" })
    }

    public var resolutionBadge: String? {
        guard let width = primaryVideoStream?.width else { return nil }
        if width >= 3800 { return "4K" }
        if width >= 1900 { return "1080p" }
        if width >= 1200 { return "720p" }
        return "SD"
    }

    public var isHDR: Bool {
        let range = (primaryVideoStream?.videoRange ?? "").lowercased()
        let rangeType = (primaryVideoStream?.videoRangeType ?? "").lowercased()
        return range.contains("hdr") || rangeType.contains("hdr") || rangeType.contains("dovi")
    }

    public var primaryMediaSourceId: String {
        mediaSources?.first?.id ?? id
    }

    public var formattedFileSize: String? {
        guard let bytes = mediaSources?.first?.size, bytes > 0 else { return nil }
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useGB, .useMB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }
}

// MARK: - JellyfinUserData

public struct JellyfinUserData: Codable, Sendable, Hashable {
    public let playbackPositionTicks: Int64?
    public let played: Bool?
    public let playedPercentage: Double?

    enum CodingKeys: String, CodingKey {
        case playbackPositionTicks = "PlaybackPositionTicks"
        case played = "Played"
        case playedPercentage = "PlayedPercentage"
    }
}

// MARK: - JellyfinMediaSource

public struct JellyfinMediaSource: Codable, Sendable, Hashable {
    public let id: String?
    public let container: String?
    public let size: Int64?
    public let bitrate: Int?
    public let mediaStreams: [JellyfinMediaStream]?

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case container = "Container"
        case size = "Size"
        case bitrate = "Bitrate"
        case mediaStreams = "MediaStreams"
    }
}

// MARK: - JellyfinMediaStream

public struct JellyfinMediaStream: Codable, Sendable, Hashable {
    public let index: Int?
    public let type: String?
    public let codec: String?
    public let width: Int?
    public let height: Int?
    public let videoRange: String?
    public let videoRangeType: String?
    public let channels: Int?
    public let language: String?
    public let displayTitle: String?
    public let isExternal: Bool?
    public let isTextSubtitleStream: Bool?

    public init(
        index: Int? = nil,
        type: String? = nil,
        codec: String? = nil,
        width: Int? = nil,
        height: Int? = nil,
        videoRange: String? = nil,
        videoRangeType: String? = nil,
        channels: Int? = nil,
        language: String? = nil,
        displayTitle: String? = nil,
        isExternal: Bool? = nil,
        isTextSubtitleStream: Bool? = nil
    ) {
        self.index = index
        self.type = type
        self.codec = codec
        self.width = width
        self.height = height
        self.videoRange = videoRange
        self.videoRangeType = videoRangeType
        self.channels = channels
        self.language = language
        self.displayTitle = displayTitle
        self.isExternal = isExternal
        self.isTextSubtitleStream = isTextSubtitleStream
    }

    enum CodingKeys: String, CodingKey {
        case index = "Index"
        case type = "Type"
        case codec = "Codec"
        case width = "Width"
        case height = "Height"
        case videoRange = "VideoRange"
        case videoRangeType = "VideoRangeType"
        case channels = "Channels"
        case language = "Language"
        case displayTitle = "DisplayTitle"
        case isExternal = "IsExternal"
        case isTextSubtitleStream = "IsTextSubtitleStream"
    }
}
