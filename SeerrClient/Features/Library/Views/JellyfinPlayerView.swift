// JellyfinPlayerView.swift
// SeerrClient
//
// Full-screen native AVPlayerViewController streaming Jellyfin HLS (via
// PlaybackInfo) with Picture-in-Picture, AirPlay, SharePlay AVPlaybackCoordinator,
// subtitles/audio tracks, and resume position sync.

import AVFoundation
import GroupActivities
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// MARK: - JellyfinPlayerSheet

struct JellyfinPlayerSheet: View {
    let item: JellyfinItem
    let jellyfin: JellyfinService
    var groupSession: GroupSession<WatchTogetherActivity>? = nil
    var overrideBaseURL: String? = nil
    var overrideToken: String? = nil
    var overrideUserId: String? = nil
    var overrideDirectHLSURL: URL? = nil
    var initialResumeSeconds: Double? = nil
    var overrideHotStreamURL: URL? = nil
    var playNowHash: String? = nil
    var playNowTmdbId: Int? = nil
    var playNowMediaType: String = "movie"
    var isGuestPlayback: Bool = false
    var syncLeaderDeviceId: String? = nil
    var syncLeaderDeviceName: String? = nil
    var onClose: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
#if os(iOS)
    @Environment(AppState.self) private var appState
#else
    @Environment(TVSeerrService.self) private var seerr
#endif

    @State private var activeItem: JellyfinItem?
    @State private var nextEpisode: JellyfinItem?
    @State private var upNextCountdown: Int? = nil
    @State private var upNextDismissed = false
    @State private var upNextTask: Task<Void, Never>?
    @State private var player: AVPlayer?
    @State private var playSessionId = UUID().uuidString
    @State private var syncTask: Task<Void, Never>?
    @State private var bufferUpgradeTask: Task<Void, Never>?
    @State private var activeStreamURLString: String?
    @State private var handedOffPreserveEncoding = false
    @State private var didStop = false
    @State private var lastValidPositionSeconds: Double = 0
    @State private var errorMessage: String?
    @State private var fallbackSubTracks: [JellyfinService.ExternalSubtitleTrack] = []
    @State private var selectedFallbackSubId: Int? = nil
    @State private var parsedVTTCues: [VTTCue] = []
    @State private var activeCaptionText: String = ""
    @State private var captionTask: Task<Void, Never>?
    @State private var isSyncFollowing: Bool = false
    @State private var syncLeaderPaused: Bool = false
    @State private var syncLeaderEnded: Bool = false
    @State private var lastSyncSeekAt: Date = .distantPast

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let player {
                NativeVideoPlayerController(
                    player: player,
                    fallbackSubTracks: fallbackSubTracks,
                    selectedFallbackSubId: selectedFallbackSubId,
                    onSelectFallbackSub: { trackId in
                        selectFallbackSubtitle(trackId)
                    }
                )
                .ignoresSafeArea()

                if !activeCaptionText.isEmpty {
                    VStack {
                        Spacer()
                        Text(activeCaptionText)
                            .font(.system(size: captionFontSize, weight: .semibold))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 22)
                            .padding(.vertical, 10)
                            .background(.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .shadow(color: .black.opacity(0.9), radius: 6, y: 2)
                            .padding(.horizontal, 80)
                            .padding(.bottom, captionBottomPadding)
                    }
                    .allowsHitTesting(false)
                }

                if isSyncFollowing {
                    VStack {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(syncLeaderEnded ? .orange : (syncLeaderPaused ? .yellow : .green))
                                .frame(width: 7, height: 7)
                            Text(
                                syncLeaderEnded
                                    ? "\(syncLeaderDeviceName ?? "PC") stopped"
                                    : (syncLeaderPaused
                                        ? "Paused · \(syncLeaderDeviceName ?? "PC")"
                                        : "Synced · \(syncLeaderDeviceName ?? "PC")")
                            )
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)

                            if !syncLeaderEnded {
                                Button {
                                    Task { await forceResyncWithLeader() }
                                } label: {
                                    Image(systemName: "arrow.triangle.2.circlepath")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(.white)
                                        .padding(6)
                                        .background(.white.opacity(0.14), in: Circle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Resync")

                                Button {
                                    Task { await promoteSyncToTakeover() }
                                } label: {
                                    Text("Take Over")
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(.blue, in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.leading, 12)
                        .padding(.trailing, 8)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().stroke(.white.opacity(0.16), lineWidth: 1))
                        .padding(.top, 54)
                        Spacer()
                    }
                }

                if let nextEp = nextEpisode, let countdown = upNextCountdown, !upNextDismissed {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            VStack(alignment: .leading, spacing: 8) {
                                Text("UP NEXT · \(countdown)s")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.blue)
                                let epPrefix: String = {
                                    if let s = nextEp.parentIndexNumber, let e = nextEp.indexNumber {
                                        return String(format: "S%02dE%02d · ", s, e)
                                    }
                                    return ""
                                }()
                                Text("\(epPrefix)\(nextEp.name)")
                                    .font(.headline)
                                    .foregroundStyle(.white)
                                    .lineLimit(2)
                                HStack(spacing: 10) {
                                    Button {
                                        playNextEpisode(nextEp)
                                    } label: {
                                        Label("Play Next", systemImage: "play.fill")
                                            .font(.subheadline.weight(.bold))
                                    }
                                    .buttonStyle(.borderedProminent)
                                    Button("Cancel") {
                                        upNextDismissed = true
                                        upNextCountdown = nil
                                    }
                                    .buttonStyle(.bordered)
                                }
                            }
                            .padding(16)
                            .frame(maxWidth: 320, alignment: .leading)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .padding(.trailing, 24)
                            .padding(.bottom, 76)
                        }
                    }
                }
            } else if let errorMessage {
                VStack(spacing: 16) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.largeTitle)
                        .foregroundStyle(.orange)
                    Text("Unable to Play")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text(errorMessage)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.75))
                        .multilineTextAlignment(.center)
                    Button("Close") {
                        if let onClose { onClose() } else { dismiss() }
                    }
                        .buttonStyle(.borderedProminent)
                }
                .padding()
            } else {
                ProgressView("Loading \(item.name)…")
                    .tint(.white)
                    .foregroundStyle(.white)
            }
        }
        .task {
            await startPlayback()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .inactive || newPhase == .background {
                flushProgressInBackground(isPaused: player?.timeControlStatus != .playing)
            }
        }
#if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            flushProgressInBackground(isPaused: true)
        }
#else
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willTerminateNotification)) { _ in
            flushProgressInBackground(isPaused: true)
        }
#endif
        .onDisappear {
            stopPlayback()
        }
    }

    private var currentPlayingItem: JellyfinItem {
        activeItem ?? item
    }

    nonisolated static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    private func startPlayback() async {
        await startPlayback(for: currentPlayingItem, isNextTransition: false)
    }

    private func playNextEpisode(_ nextEp: JellyfinItem) {
        upNextTask?.cancel()
        upNextTask = nil
        syncTask?.cancel()
        syncTask = nil
        bufferUpgradeTask?.cancel()
        bufferUpgradeTask = nil
        captionTask?.cancel()
        captionTask = nil
        let prev = currentPlayingItem
        let prevSecs = player?.currentTime().seconds ?? lastValidPositionSeconds
        let prevSession = playSessionId
        let prevDuration = player?.currentItem?.duration.seconds
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        upNextCountdown = nil
        upNextDismissed = false
        nextEpisode = nil
        activeItem = nextEp
        lastValidPositionSeconds = 0
        Task {
            if !isGuestPlayback, jellyfin.isConnected, prevSecs.isFinite, prevSecs > 0 {
                await jellyfin.reportPlaybackStopped(
                    itemId: prev.id,
                    mediaSourceId: prev.primaryMediaSourceId,
                    playSessionId: prevSession,
                    positionSeconds: prevSecs,
                    preserveEncoding: false
                )
                await reportCompletion(item: prev, seconds: prevSecs, duration: prevDuration, sessionId: prevSession)
            }
            await startPlayback(for: nextEp, isNextTransition: true)
        }
    }

    private func startPlayback(for targetItem: JellyfinItem, isNextTransition: Bool) async {
        let item = targetItem
        jellyfin.isFullscreenPlaybackActive = true

#if !os(macOS)
        // Activate audio session off the critical startup path so it never adds ~100ms before fetching video
        Task.detached(priority: .userInitiated) {
            do {
                try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
                try AVAudioSession.sharedInstance().setActive(true)
            } catch {
                await MainActor.run {
                    AppLogger.warning("JellyfinPlayerSheet: AVAudioSession error — \(error)")
                }
            }
        }
#endif

        do {
            let streamURL: URL
            let authHeader: String?
            let resolvedSessionId: String
            var prewarmedAsset: AVURLAsset? = nil
            let startingInSyncMode = !isNextTransition && syncLeaderDeviceId != nil
            if startingInSyncMode {
                isSyncFollowing = true
                syncLeaderEnded = false
                syncLeaderPaused = false
            }

            if let directHLS = overrideDirectHLSURL {
                streamURL = directHLS
                authHeader = nil
                resolvedSessionId = UUID().uuidString
            } else if !startingInSyncMode, let hotURL = overrideHotStreamURL {
                // Fast-path Handoff: reuse pre-warmed Direct Play asset if available, else hot stream URL
                if let warm = jellyfin.consumePrewarmedPlayback(itemId: item.id), warm.isDirectPlay {
                    streamURL = warm.url
                    authHeader = warm.authHeader
                    resolvedSessionId = warm.playSessionId
                    prewarmedAsset = warm.asset
                } else {
                    streamURL = hotURL
                    authHeader = jellyfin.accessToken.map { jellyfin.authorizationHeader(token: $0) }
                    resolvedSessionId = UUID().uuidString
                }
            } else if overrideBaseURL == nil, let warm = jellyfin.consumePrewarmedPlayback(itemId: item.id) {
                streamURL = warm.url
                authHeader = warm.authHeader
                resolvedSessionId = warm.playSessionId
                prewarmedAsset = warm.asset
            } else {
                let resolved = try await jellyfin.resolvePlayback(
                    itemId: item.id,
                    mediaSourceId: item.primaryMediaSourceId,
                    overrideBaseURL: overrideBaseURL,
                    overrideToken: overrideToken,
                    overrideUserId: overrideUserId
                )
                streamURL = resolved.url
                authHeader = resolved.authHeader
                resolvedSessionId = resolved.playSessionId
            }
            self.playSessionId = resolvedSessionId
            self.activeStreamURLString = streamURL.absoluteString

            let asset: AVURLAsset
            if let prewarmedAsset {
                asset = prewarmedAsset
            } else if let authHeader, !streamURL.absoluteString.contains("ApiKey=") {
                asset = AVURLAsset(
                    url: streamURL,
                    options: ["AVURLAssetHTTPHeaderFieldsKey": ["Authorization": authHeader]]
                )
            } else {
                // Fast-path: ApiKey is already in URL -> nil options enables AVFoundation's native range pipeline
                asset = AVURLAsset(url: streamURL)
            }
            let playerItem = AVPlayerItem(asset: asset)
            playerItem.audioTimePitchAlgorithm = .timeDomain
            // Start with tiny 3s buffer for sub-500ms first frame, then expand to 60s burst-and-sleep once playing!
            playerItem.preferredForwardBufferDuration = 3
#if os(iOS)
            if jellyfin.shouldUseLowPowerProfile {
                playerItem.preferredPeakBitRate = 12_000_000
                playerItem.preferredMaximumResolution = CGSize(width: 1920, height: 1080)
                playerItem.appliesPerFrameHDRDisplayMetadata = false
            }
#endif

            let freshestItem = jellyfin.continueWatching.first(where: { $0.id == item.id })
                ?? jellyfin.movies.first(where: { $0.id == item.id })
                ?? item
            let savedPlayNowPos: Double? = {
                guard overrideDirectHLSURL == nil && !freshestItem.hasResumePosition else { return nil }
                let tmdbInt = freshestItem.tmdbId
                let saved = PlayNowService.shared.savedProgressFor(tmdbId: tmdbInt, title: freshestItem.name)
                return (saved?.positionSeconds ?? 0) > 15 ? saved?.positionSeconds : nil
            }()
            let startSeconds: Double? = {
                if !isNextTransition, let explicit = initialResumeSeconds, explicit > 1 { return explicit }
                if overrideDirectHLSURL == nil && freshestItem.hasResumePosition { return freshestItem.resumeSeconds }
                if let savedPlayNowPos { return savedPlayNowPos }
                return nil
            }()

            // Create AVPlayer empty and seek BEFORE attaching/playing so AVPlayer never fetches segment 0 (00:00:00) on resume/handoff!
            let avPlayer = AVPlayer()
            avPlayer.allowsExternalPlayback = true
            // Let first frame render immediately instead of waiting for 5-6s of pre-buffer
            avPlayer.automaticallyWaitsToMinimizeStalling = false

            if let groupSession {
                avPlayer.automaticallyWaitsToMinimizeStalling = true
                playerItem.preferredForwardBufferDuration = 45
                avPlayer.replaceCurrentItem(with: playerItem)
                avPlayer.playbackCoordinator.coordinateWithSession(groupSession)
                self.player = avPlayer
                avPlayer.play()
            } else if let startSeconds {
                let target = CMTime(seconds: startSeconds, preferredTimescale: 600)
                playerItem.seek(to: target, toleranceBefore: .positiveInfinity, toleranceAfter: .positiveInfinity, completionHandler: nil)
                avPlayer.replaceCurrentItem(with: playerItem)
                self.player = avPlayer
                avPlayer.playImmediately(atRate: 1.0)
            } else {
                avPlayer.replaceCurrentItem(with: playerItem)
                self.player = avPlayer
                avPlayer.playImmediately(atRate: 1.0)
            }

            let path = streamURL.path.lowercased()
            let hls = path.contains("/hls/") || path.hasSuffix(".m3u8")
            bufferUpgradeTask = Task { @MainActor in
                for _ in 0..<60 {
                    try? await Task.sleep(for: .milliseconds(500))
                    guard !Task.isCancelled, self.player === avPlayer, avPlayer.currentItem === playerItem else { return }
                    guard avPlayer.timeControlStatus == .playing, avPlayer.currentTime().seconds > 0.5 else { continue }
                    let remote = NetworkRouteManager.shared.activeRoute == .remote
                    playerItem.preferredForwardBufferDuration = hls ? (remote ? 45 : 30) : (remote ? 300 : 180)
                    avPlayer.automaticallyWaitsToMinimizeStalling = true
                    return
                }
            }

            // Check if the asset already provides native AVFoundation legible subtitles (embedded tx3g or HLS VTT).
            // Only expose external Jellyfin VTT fallback menu if native legible tracks are absent.
            let candidateSubs = jellyfin.externalSubtitleTracks(
                for: item,
                overrideBaseURL: overrideBaseURL,
                overrideToken: overrideToken
            )
            if !candidateSubs.isEmpty {
                Task { @MainActor in
                    let nativeGroup = try? await asset.loadMediaSelectionGroup(for: .legible)
                    let nativeOptions = (nativeGroup?.options ?? []).filter { !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) }
                    if nativeOptions.isEmpty {
                        self.fallbackSubTracks = candidateSubs
                    }
                }
            }

            if overrideDirectHLSURL != nil {
                // Save Play Now progress every 10s so closing mid-download preserves Continue Watching spot!
                let pnHash = playNowHash ?? ""
                let pnTmdb = playNowTmdbId
                let pnTitle = item.name
                let knownDur = item.runTimeTicks.map { Double($0) / 10_000_000.0 }
                syncTask = Task { @MainActor in
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(10))
                        guard let currentPlayer = self.player else { break }
                        let secs = currentPlayer.currentTime().seconds
                        if secs.isFinite, secs > 5 {
                            lastValidPositionSeconds = secs
                            let dur = currentPlayer.currentItem?.duration.seconds
                            await PlayNowService.shared.savePlayNowProgress(
                                hash: pnHash,
                                tmdbId: pnTmdb,
                                title: pnTitle,
                                positionSeconds: secs,
                                durationSeconds: knownDur ?? ((dur?.isFinite == true) ? dur : nil),
                                mediaType: playNowMediaType,
                                sessionId: playSessionId,
                                jellyfin: jellyfin
                            )
                        }
                    }
                }
                return
            }

            guard !isGuestPlayback, jellyfin.isConnected else { return }

            if isSyncFollowing {
                startSyncFollowerLoop(itemId: item.id)
                return
            }

            // Resolve Next Episode + Credits chapter marker for Netflix-style Up Next auto-play
            if item.type == "Episode", let sid = item.seriesId {
                upNextTask?.cancel()
                upNextTask = Task { @MainActor in
                    let eps = (try? await jellyfin.fetchEpisodes(seriesId: sid)) ?? []
                    guard !Task.isCancelled, let idx = eps.firstIndex(where: { $0.id == item.id }) else { return }
                    let fullCurrent = eps[idx]
                    guard idx + 1 < eps.count else { return }
                    let nxt = eps[idx + 1]
                    self.nextEpisode = nxt
                    jellyfin.prewarmPlayback(for: nxt)

                    while !Task.isCancelled, !self.upNextDismissed {
                        try? await Task.sleep(for: .seconds(1))
                        guard let p = self.player else { break }
                        let dur = p.currentItem?.duration.seconds ?? (fullCurrent.runTimeTicks.map { Double($0) / 10_000_000.0 } ?? 0)
                        let cur = p.currentTime().seconds
                        guard dur.isFinite, dur > 120, cur.isFinite else { continue }
                        let creditsStart: Double = {
                            if let ch = (fullCurrent.chapters ?? item.chapters)?.first(where: { c in
                                let n = (c.name ?? "").lowercased()
                                return c.startSeconds > dur * 0.7 && (n.contains("credit") || n.contains("outro") || n == "end")
                            }) {
                                return ch.startSeconds
                            }
                            return max(dur - 45.0, dur * 0.85)
                        }()
                        if cur >= creditsStart || cur >= dur - 1.5 {
                            if self.upNextCountdown == nil {
                                self.upNextCountdown = 10
                            } else if let c = self.upNextCountdown {
                                if c <= 1 || cur >= dur - 1.0 {
                                    self.playNextEpisode(nxt)
                                    break
                                } else if p.timeControlStatus == .playing {
                                    self.upNextCountdown = c - 1
                                }
                            }
                        }
                    }
                }
            }

            let sessionId = resolvedSessionId
            let itemId = item.id
            let sourceId = item.primaryMediaSourceId

            await jellyfin.reportPlaybackStart(
                itemId: itemId,
                mediaSourceId: sourceId,
                playSessionId: sessionId
            )

            startOwnedHandoffLoop(item: item, itemId: itemId, sourceId: sourceId, sessionId: sessionId, startSeconds: startSeconds)
        } catch {
            guard !Task.isCancelled, !Self.isCancellation(error) else { return }
            errorMessage = error.localizedDescription
            PlayNowService.shared.logTelemetry(
                jellyfin: jellyfin,
                event: "play_error",
                title: item.name,
                extra: ["error": error.localizedDescription]
            )
            AppLogger.warning("JellyfinPlayerSheet: resolvePlayback failed — \(error)")
        }
    }

    private var captionFontSize: CGFloat {
#if os(tvOS)
        return 42
#else
        return 19
#endif
    }

    private var captionBottomPadding: CGFloat {
#if os(tvOS)
        return 72
#else
        return 36
#endif
    }

    private func selectFallbackSubtitle(_ trackId: Int?) {
        selectedFallbackSubId = trackId
        captionTask?.cancel()
        captionTask = nil
        parsedVTTCues = []
        activeCaptionText = ""

        guard let trackId, let track = fallbackSubTracks.first(where: { $0.id == trackId }) else {
            return
        }
        captionTask = Task { @MainActor in
            do {
                let (data, _) = try await URLSession.shared.data(from: track.vttURL)
                guard !Task.isCancelled, let raw = String(data: data, encoding: .utf8) else { return }
                let cues = VTTCue.parse(raw).sorted { $0.start < $1.start }
                self.parsedVTTCues = cues
                while !Task.isCancelled {
                    if let t = self.player?.currentTime().seconds, t.isFinite {
                        let matching = VTTCue.activeText(in: cues, at: t)
                        if self.activeCaptionText != matching {
                            self.activeCaptionText = matching
                        }
                    }
                    try? await Task.sleep(for: .milliseconds(250))
                }
            } catch {
                AppLogger.warning("JellyfinPlayerSheet: failed loading VTT subtitles — \(error)")
            }
        }
    }

    private func startOwnedHandoffLoop(
        item: JellyfinItem,
        itemId: String,
        sourceId: String,
        sessionId: String,
        startSeconds: Double?
    ) {
        syncTask?.cancel()
        let handoffStreamURL = activeStreamURLString
        syncTask = Task { @MainActor in
            var beatCount = 0
            while !Task.isCancelled {
                guard let currentPlayer = self.player else { break }
                let secs = currentPlayer.currentTime().seconds
                if secs.isFinite, secs > 0 {
                    lastValidPositionSeconds = secs
                }
                let pos = (secs.isFinite && secs > 0) ? secs : (lastValidPositionSeconds > 0 ? lastValidPositionSeconds : (startSeconds ?? 0))
                let dur = currentPlayer.currentItem?.duration.seconds
                let isPlaying = currentPlayer.timeControlStatus == .playing

                async let handoffReq = HandoffManager.shared.sendHeartbeat(
                    jellyfin: jellyfin,
                    itemId: itemId,
                    mediaSourceId: sourceId,
                    title: item.name,
                    seriesName: item.seriesName,
                    positionSeconds: pos,
                    durationSeconds: (dur?.isFinite == true) ? dur : nil,
                    isPlaying: isPlaying,
                    streamURL: handoffStreamURL,
                    streamCodec: "hevc",
                    force: beatCount == 0,
                    tmdbId: item.isEpisode ? nil : item.tmdbId,
                    playSessionId: sessionId
                )
                if beatCount > 0, beatCount % 5 == 0, pos > 0 {
                    await jellyfin.reportPlaybackProgress(
                        itemId: itemId,
                        mediaSourceId: sourceId,
                        playSessionId: sessionId,
                        positionSeconds: pos,
                        isPaused: !isPlaying
                    )
                }
                let res = await handoffReq
                beatCount += 1
                if res.shouldPause {
                    handedOffPreserveEncoding = res.preserveEncoding
                    currentPlayer.pause()
                    currentPlayer.replaceCurrentItem(with: nil)
                    if let onClose { onClose() } else { dismiss() }
                    break
                }
                try? await Task.sleep(for: .seconds(1.5))
            }
        }
    }

    private func startSyncFollowerLoop(itemId: String) {
        syncTask?.cancel()
        syncTask = Task { @MainActor in
            while !Task.isCancelled, isSyncFollowing {
                guard let currentPlayer = self.player else { break }
                if let fetched = await HandoffManager.shared.fetchActiveSession(jellyfin: jellyfin) {
                    guard let leader = fetched.session, leader.itemId == itemId else {
                        syncLeaderEnded = true
                        currentPlayer.rate = 0
                        currentPlayer.pause()
                        try? await Task.sleep(for: .seconds(2.0))
                        continue
                    }
                    syncLeaderEnded = false
                    syncLeaderPaused = !leader.isPlaying

                    let targetPos = leader.isPlaying
                        ? leader.positionSeconds + (fetched.rttSeconds / 2.0)
                        : leader.positionSeconds
                    let localPos = currentPlayer.currentTime().seconds
                    let localPlaying = currentPlayer.timeControlStatus == .playing
                    if localPos.isFinite {
                        let correction = HandoffManager.computeSyncCorrection(
                            leaderPosition: targetPos,
                            leaderIsPlaying: leader.isPlaying,
                            localPosition: localPos,
                            localIsPlaying: localPlaying
                        )
                        applySyncCorrection(correction, to: currentPlayer)
                    }
                }
                try? await Task.sleep(for: .seconds(1.0))
            }
        }
    }

    private func applySyncCorrection(_ correction: SyncCorrection, to avPlayer: AVPlayer) {
        let now = Date()
        switch correction {
        case .pause(let seekTo):
            if avPlayer.timeControlStatus != .paused {
                avPlayer.pause()
            }
            if let seekTo, now.timeIntervalSince(lastSyncSeekAt) > 1.2 {
                lastSyncSeekAt = now
                let t = CMTime(seconds: seekTo, preferredTimescale: 600)
                avPlayer.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero)
            }
        case .play(let seekTo, let rate):
            if let seekTo, now.timeIntervalSince(lastSyncSeekAt) > 2.2 {
                lastSyncSeekAt = now
                let t = CMTime(seconds: seekTo, preferredTimescale: 600)
                avPlayer.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero) { _ in
                    Task { @MainActor in
                        if self.isSyncFollowing, !self.syncLeaderPaused {
                            avPlayer.playImmediately(atRate: 1.0)
                        }
                    }
                }
            } else if avPlayer.timeControlStatus == .paused {
                avPlayer.playImmediately(atRate: rate)
            } else if abs(avPlayer.rate - rate) > 0.01 {
                avPlayer.rate = rate
            }
        }
    }

    private func forceResyncWithLeader() async {
        guard let currentPlayer = player,
              let fetched = await HandoffManager.shared.fetchActiveSession(jellyfin: jellyfin),
              let leader = fetched.session else { return }
        let targetPos = leader.isPlaying ? leader.positionSeconds + (fetched.rttSeconds / 2.0) : leader.positionSeconds
        lastSyncSeekAt = Date()
        let t = CMTime(seconds: max(0, targetPos), preferredTimescale: 600)
        await currentPlayer.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero)
        if leader.isPlaying {
            currentPlayer.playImmediately(atRate: 1.0)
        } else {
            currentPlayer.pause()
        }
    }

    private func promoteSyncToTakeover() async {
        guard isSyncFollowing else { return }
        let claimed = await HandoffManager.shared.takeover(jellyfin: jellyfin, reuseStream: false)
        isSyncFollowing = false
        syncLeaderPaused = false
        syncLeaderEnded = false
        if let currentPlayer = player {
            currentPlayer.rate = 1.0
            if currentPlayer.timeControlStatus != .playing {
                currentPlayer.playImmediately(atRate: 1.0)
            }
        }
        let targetItem = currentPlayingItem
        let pos = claimed?.positionSeconds ?? player?.currentTime().seconds
        await jellyfin.reportPlaybackStart(
            itemId: targetItem.id,
            mediaSourceId: targetItem.primaryMediaSourceId,
            playSessionId: playSessionId
        )
        startOwnedHandoffLoop(
            item: targetItem,
            itemId: targetItem.id,
            sourceId: targetItem.primaryMediaSourceId,
            sessionId: playSessionId,
            startSeconds: pos
        )
    }

    private func flushProgressInBackground(isPaused: Bool) {
        guard !didStop, !isSyncFollowing, jellyfin.isConnected else { return }
        let liveSecs = player?.currentTime().seconds ?? 0
        let liveDuration = player?.currentItem?.duration.seconds
        let pos = (liveSecs.isFinite && liveSecs > 0) ? liveSecs : lastValidPositionSeconds
        guard pos > 0 else { return }
        lastValidPositionSeconds = pos

        if overrideDirectHLSURL != nil {
            let pnHash = playNowHash ?? ""
            let pnTmdb = playNowTmdbId
            let pnTitle = currentPlayingItem.name
            let progressSession = playSessionId
            let knownDur = currentPlayingItem.runTimeTicks.map { Double($0) / 10_000_000.0 } ?? liveDuration
            Task {
                await PlayNowService.shared.savePlayNowProgress(
                    hash: pnHash,
                    tmdbId: pnTmdb,
                    title: pnTitle,
                    positionSeconds: pos,
                    durationSeconds: knownDur,
                    mediaType: playNowMediaType,
                    sessionId: progressSession,
                    jellyfin: jellyfin
                )
            }
            return
        }
        guard !isGuestPlayback else { return }

        let sessionId = playSessionId
        let itemId = currentPlayingItem.id
        let sourceId = currentPlayingItem.primaryMediaSourceId

#if os(macOS)
        Task {
            await jellyfin.reportPlaybackProgress(
                itemId: itemId,
                mediaSourceId: sourceId,
                playSessionId: sessionId,
                positionSeconds: pos,
                isPaused: isPaused
            )
            await jellyfin.refreshLibrary()
        }
#else
        var bgTask: UIBackgroundTaskIdentifier = .invalid
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "SavePlaybackProgress") {
            if bgTask != .invalid {
                UIApplication.shared.endBackgroundTask(bgTask)
                bgTask = .invalid
            }
        }
        Task {
            await jellyfin.reportPlaybackProgress(
                itemId: itemId,
                mediaSourceId: sourceId,
                playSessionId: sessionId,
                positionSeconds: pos,
                isPaused: isPaused
            )
            await jellyfin.refreshLibrary()
            if bgTask != .invalid {
                UIApplication.shared.endBackgroundTask(bgTask)
                bgTask = .invalid
            }
        }
#endif
    }

    private func reportCompletion(item: JellyfinItem, seconds: Double, duration: Double?, sessionId: String) async {
        let duration = (duration?.isFinite == true && (duration ?? 0) > 0) ? duration
            : item.runTimeTicks.map { Double($0) / 10_000_000 }
        guard let duration, duration > 60, seconds.isFinite, seconds / duration >= 0.85 else { return }
        _ = await HandoffManager.shared.sendHeartbeat(
            jellyfin: jellyfin,
            itemId: item.id,
            mediaSourceId: item.primaryMediaSourceId,
            title: item.name,
            seriesName: item.seriesName,
            positionSeconds: seconds,
            durationSeconds: duration,
            isPlaying: false,
            streamURL: nil,
            tmdbId: item.isEpisode ? nil : item.tmdbId,
            playSessionId: sessionId,
            completionOnly: true
        )
    }

    private func refreshWatchedAndWatchlist() async {
        async let watched: Void = HandoffManager.shared.refreshWatchedHistory(jellyfin: jellyfin)
#if os(iOS)
        async let watchlist: Void = appState.loadWatchlistCache()
#else
        async let watchlist: Void = seerr.refreshWatchlist()
#endif
        _ = await (watched, watchlist)
    }

    private func stopPlayback() {
        guard !didStop else { return }
        didStop = true
        jellyfin.isFullscreenPlaybackActive = false
        syncTask?.cancel()
        syncTask = nil
        upNextTask?.cancel()
        upNextTask = nil
        bufferUpgradeTask?.cancel()
        bufferUpgradeTask = nil
        captionTask?.cancel()
        captionTask = nil
        activeCaptionText = ""
        let liveSecs = player?.currentTime().seconds ?? 0
        let liveDuration = player?.currentItem?.duration.seconds
        let seconds = (liveSecs.isFinite && liveSecs > 0) ? liveSecs : lastValidPositionSeconds
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil

        if overrideDirectHLSURL != nil, seconds.isFinite, seconds > 5 {
            let pnHash = playNowHash ?? ""
            let pnTmdb = playNowTmdbId
            let pnTitle = currentPlayingItem.name
            let progressSession = playSessionId
            let knownDur = currentPlayingItem.runTimeTicks.map { Double($0) / 10_000_000.0 } ?? liveDuration
            Task {
                await PlayNowService.shared.savePlayNowProgress(
                    hash: pnHash,
                    tmdbId: pnTmdb,
                    title: pnTitle,
                    positionSeconds: seconds,
                    durationSeconds: knownDur,
                    mediaType: playNowMediaType,
                    sessionId: progressSession,
                    jellyfin: jellyfin
                )
                await PlayNowService.shared.refresh(jellyfin: jellyfin)
                await refreshWatchedAndWatchlist()
            }
            return
        }

        guard !isGuestPlayback, !isSyncFollowing, jellyfin.isConnected else { return }
        let sessionId = playSessionId
        let playedItem = currentPlayingItem
        let itemId = playedItem.id
        let sourceId = playedItem.primaryMediaSourceId
        let preserve = handedOffPreserveEncoding

#if os(macOS)
        Task {
            if !preserve {
                await HandoffManager.shared.clear(jellyfin: jellyfin)
                if seconds.isFinite, seconds > 0 {
                    await jellyfin.reportPlaybackStopped(
                        itemId: itemId,
                        mediaSourceId: sourceId,
                        playSessionId: sessionId,
                        positionSeconds: seconds,
                        preserveEncoding: false
                    )
                }
            } else if seconds.isFinite, seconds > 0 {
                // Keep Jellyfin's hot HLS segments alive when handing off to another device
                await jellyfin.reportPlaybackProgress(
                    itemId: itemId,
                    mediaSourceId: sourceId,
                    playSessionId: sessionId,
                    positionSeconds: seconds,
                    isPaused: true
                )
            }
            if !preserve {
                await reportCompletion(item: playedItem, seconds: seconds, duration: liveDuration, sessionId: sessionId)
            }
            async let library: Void = jellyfin.refreshLibrary()
            await refreshWatchedAndWatchlist()
            await library
        }
#else
        var bgTask: UIBackgroundTaskIdentifier = .invalid
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "StopPlaybackSync") {
            if bgTask != .invalid {
                UIApplication.shared.endBackgroundTask(bgTask)
                bgTask = .invalid
            }
        }
        Task {
            if !preserve {
                await HandoffManager.shared.clear(jellyfin: jellyfin)
                if seconds.isFinite, seconds > 0 {
                    await jellyfin.reportPlaybackStopped(
                        itemId: itemId,
                        mediaSourceId: sourceId,
                        playSessionId: sessionId,
                        positionSeconds: seconds,
                        preserveEncoding: false
                    )
                }
            } else if seconds.isFinite, seconds > 0 {
                // Keep Jellyfin's hot HLS segments alive when handing off to another device
                await jellyfin.reportPlaybackProgress(
                    itemId: itemId,
                    mediaSourceId: sourceId,
                    playSessionId: sessionId,
                    positionSeconds: seconds,
                    isPaused: true
                )
            }
            if !preserve {
                await reportCompletion(item: playedItem, seconds: seconds, duration: liveDuration, sessionId: sessionId)
            }
            async let library: Void = jellyfin.refreshLibrary()
            await refreshWatchedAndWatchlist()
            await library
            if bgTask != .invalid {
                UIApplication.shared.endBackgroundTask(bgTask)
                bgTask = .invalid
            }
        }
#endif
    }
}
