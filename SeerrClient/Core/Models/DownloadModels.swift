// DownloadModels.swift
// SeerrClient
//
// Models for live download queue progress returned by Seerr (from Radarr/Sonarr)
// plus resolution/quality profile presets and user request preferences.

import Foundation
import Observation

// MARK: - DownloadingEpisode

/// Episode info attached to an active TV download from Sonarr via Seerr.
public struct DownloadingEpisode: Codable, Sendable, Hashable {
    public let id: Int?
    public let name: String?
    public let seasonNumber: Int?
    public let episodeNumber: Int?

    public init(id: Int? = nil, name: String? = nil, seasonNumber: Int? = nil, episodeNumber: Int? = nil) {
        self.id = id
        self.name = name
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
    }

    public var shortCode: String? {
        guard let s = seasonNumber, let e = episodeNumber else { return nil }
        return String(format: "S%02dE%02d", s, e)
    }
}

// MARK: - DownloadingItem

/// A single active download item inside `MediaInfo.downloadStatus` or `downloadStatus4k`.
public struct DownloadingItem: Codable, Sendable, Hashable, Identifiable {
    public let mediaType: String?
    public let size: Double?
    public let sizeLeft: Double?
    public let status: String?
    public let timeLeft: String?
    public let title: String?
    public let estimatedCompletionTime: String?
    public let externalId: Int?
    public let episode: DownloadingEpisode?

    public var id: String {
        let ext = externalId.map(String.init) ?? "none"
        let ep = episode?.shortCode ?? ""
        return "\(ext)-\(title ?? "item")-\(ep)"
    }

    public init(
        mediaType: String? = nil,
        size: Double? = nil,
        sizeLeft: Double? = nil,
        status: String? = nil,
        timeLeft: String? = nil,
        title: String? = nil,
        estimatedCompletionTime: String? = nil,
        externalId: Int? = nil,
        episode: DownloadingEpisode? = nil
    ) {
        self.mediaType = mediaType
        self.size = size
        self.sizeLeft = sizeLeft
        self.status = status
        self.timeLeft = timeLeft
        self.title = title
        self.estimatedCompletionTime = estimatedCompletionTime
        self.externalId = externalId
        self.episode = episode
    }

    /// Completion fraction in `0.0...1.0`.
    public var progress: Double {
        guard let size, size > 0 else { return 0 }
        let remaining = sizeLeft ?? size
        let fraction = (size - remaining) / size
        return min(max(fraction, 0), 1)
    }

    /// Rounded percentage label (e.g. `"64%"`).
    public var percentageText: String {
        "\(Int((progress * 100).rounded()))%"
    }

    /// Formatted transferred / total bytes (e.g. `"6.4 GB / 10.2 GB"`).
    public var formattedSizeProgress: String? {
        guard let size, size > 0 else { return nil }
        let downloaded = max(size - (sizeLeft ?? size), 0)
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useGB, .useMB]
        formatter.countStyle = .file
        let downStr = formatter.string(fromByteCount: Int64(downloaded))
        let totalStr = formatter.string(fromByteCount: Int64(size))
        return "\(downStr) / \(totalStr)"
    }

    /// Human-readable status label.
    public var friendlyStatus: String {
        let lower = (status ?? "").lowercased()
        if lower.contains("import") { return "Importing" }
        if lower.contains("queue") { return "Queued" }
        if lower.contains("pause") { return "Paused" }
        if lower.contains("warn") || lower.contains("fail") { return "Attention" }
        if progress >= 0.999 { return "Finalizing" }
        return "Downloading"
    }

    /// Concise ETA label parsed from `timeLeft` (e.g. `"00:14:22"` -> `"14m left"`).
    public var formattedTimeLeft: String? {
        guard let raw = timeLeft?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return progress >= 0.999 ? "Importing…" : nil
        }

        // Format from Radarr/Sonarr is usually "HH:MM:SS" or "d.HH:MM:SS"
        let daySplit = raw.split(separator: ".")
        let days: Int
        let hmsString: Substring
        if daySplit.count == 2, let parsedDays = Int(daySplit[0]) {
            days = parsedDays
            hmsString = daySplit[1]
        } else {
            days = 0
            hmsString = Substring(raw)
        }

        let parts = hmsString.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 3 else { return raw }
        let hours = parts[0] + days * 24
        let minutes = parts[1]
        let seconds = parts[2]

        if hours == 0 && minutes == 0 && seconds == 0 {
            return progress >= 0.99 ? "Finishing…" : nil
        }
        if hours > 0 {
            return "\(hours)h \(minutes)m left"
        }
        if minutes > 0 {
            return "\(minutes)m left"
        }
        return "\(seconds)s left"
    }
}

// MARK: - MediaInfo Convenience Extensions

public extension MediaInfo {
    /// Combined active downloads across both standard and 4K queues.
    var activeDownloads: [DownloadingItem] {
        (downloadStatus ?? []) + (downloadStatus4k ?? [])
    }

    /// Aggregate download progress across all active items for this title.
    var aggregateDownloadProgress: Double? {
        let items = activeDownloads
        guard !items.isEmpty else { return nil }
        let totalSize = items.compactMap(\.size).reduce(0, +)
        if totalSize > 0 {
            let totalLeft = items.compactMap { $0.sizeLeft ?? $0.size }.reduce(0, +)
            return min(max((totalSize - totalLeft) / totalSize, 0), 1)
        }
        let avg = items.map(\.progress).reduce(0, +) / Double(items.count)
        return avg
    }
}

// MARK: - Resolution Preset

/// High-level resolution/quality preference shown as quick pills in the Request sheet
/// and Settings. Maps dynamically onto the server's actual Radarr/Sonarr quality profiles.
public enum QualityResolutionPreset: String, CaseIterable, Codable, Sendable, Identifiable {
    case fourKCompact = "4k_compact"
    case hd1080p = "1080p"
    case fourKFull = "4k_full"
    case serverDefault = "server_default"

    public var id: String { rawValue }

    public var shortTitle: String {
        switch self {
        case .fourKCompact: return "4K Compact"
        case .hd1080p: return "1080p HD"
        case .fourKFull: return "4K Full"
        case .serverDefault: return "Default"
        }
    }

    public var subtitle: String {
        switch self {
        case .fourKCompact: return "2–20 GB · HDR Preferred · Auto 1080p Fallback"
        case .hd1080p: return "2–6 GB · Fast download · 1080p"
        case .fourKFull: return "Unrestricted Ultra-HD · Large files"
        case .serverDefault: return "Use Seerr's configured default profile"
        }
    }

    public var badgeText: String {
        switch self {
        case .fourKCompact: return "4K · 2–20GB"
        case .hd1080p: return "1080p"
        case .fourKFull: return "4K MAX"
        case .serverDefault: return "AUTO"
        }
    }

    public var systemImage: String {
        switch self {
        case .fourKCompact: return "4k.tv.fill"
        case .hd1080p: return "sparkles.tv"
        case .fourKFull: return "film.stack.fill"
        case .serverDefault: return "wand.and.stars"
        }
    }

    /// Finds the best matching `ServiceProfile` from a Radarr or Sonarr server.
    public func matchingProfile(in profiles: [ServiceProfile]) -> ServiceProfile? {
        switch self {
        case .serverDefault:
            return nil
        case .fourKCompact:
            // Prefer explicit "4K Compact" profile first, then any compact/web 2160p/4K profile
            return profiles.first { name($0).contains("4k compact") || name($0).contains("compact") }
                ?? profiles.first { name($0).contains("2160") && name($0).contains("web") }
                ?? profiles.first { name($0).contains("4k") || name($0).contains("ultra-hd") || name($0).contains("uhd") }
        case .hd1080p:
            return profiles.first { name($0) == "hd-1080p" }
                ?? profiles.first { name($0).contains("1080") && !name($0).contains("720") }
                ?? profiles.first { name($0).contains("1080") }
        case .fourKFull:
            return profiles.first { name($0) == "ultra-hd" }
                ?? profiles.first { (name($0).contains("ultra") || name($0).contains("4k") || name($0).contains("2160")) && !name($0).contains("compact") }
        }
    }

    private func name(_ profile: ServiceProfile) -> String {
        (profile.name ?? "").lowercased()
    }
}

// MARK: - RequestPreferencesStore

/// Persists user preferences for default request resolution and notification alerts.
@Observable
@MainActor
public final class RequestPreferencesStore {
    public static let shared = RequestPreferencesStore()

    private enum Keys {
        static let defaultPreset = "SeerrClient.defaultQualityPreset"
        static let preferHDR = "Cinera.preferHDR"
        static let notificationsEnabled = "SeerrClient.notificationsEnabled"
        static let notifyOnDownloadStart = "SeerrClient.notifyOnDownloadStart"
        static let notifyOnAvailable = "SeerrClient.notifyOnAvailable"
    }

    public var defaultPreset: QualityResolutionPreset {
        didSet {
            UserDefaults.standard.set(defaultPreset.rawValue, forKey: Keys.defaultPreset)
        }
    }

    public var preferHDR: Bool {
        didSet {
            UserDefaults.standard.set(preferHDR, forKey: Keys.preferHDR)
        }
    }

    public var notificationsEnabled: Bool {
        didSet {
            UserDefaults.standard.set(notificationsEnabled, forKey: Keys.notificationsEnabled)
        }
    }

    public var notifyOnDownloadStart: Bool {
        didSet {
            UserDefaults.standard.set(notifyOnDownloadStart, forKey: Keys.notifyOnDownloadStart)
        }
    }

    public var notifyOnAvailable: Bool {
        didSet {
            UserDefaults.standard.set(notifyOnAvailable, forKey: Keys.notifyOnAvailable)
        }
    }

    public init() {
        let savedPreset = UserDefaults.standard.string(forKey: Keys.defaultPreset)
            .flatMap(QualityResolutionPreset.init(rawValue:))
        self.defaultPreset = savedPreset ?? .fourKCompact

        if UserDefaults.standard.object(forKey: Keys.preferHDR) != nil {
            self.preferHDR = UserDefaults.standard.bool(forKey: Keys.preferHDR)
        } else {
            self.preferHDR = true
        }

        if UserDefaults.standard.object(forKey: Keys.notificationsEnabled) != nil {
            self.notificationsEnabled = UserDefaults.standard.bool(forKey: Keys.notificationsEnabled)
        } else {
            self.notificationsEnabled = true
        }

        if UserDefaults.standard.object(forKey: Keys.notifyOnDownloadStart) != nil {
            self.notifyOnDownloadStart = UserDefaults.standard.bool(forKey: Keys.notifyOnDownloadStart)
        } else {
            self.notifyOnDownloadStart = true
        }

        if UserDefaults.standard.object(forKey: Keys.notifyOnAvailable) != nil {
            self.notifyOnAvailable = UserDefaults.standard.bool(forKey: Keys.notifyOnAvailable)
        } else {
            self.notifyOnAvailable = true
        }
    }
}
