// JellyfinPlayerView.swift
// SeerrClient
//
// Full-screen native AVPlayerViewController streaming Jellyfin HLS (via
// PlaybackInfo) with Picture-in-Picture, AirPlay, SharePlay AVPlaybackCoordinator,
// subtitles/audio tracks, and resume position sync.

import AVFoundation
import AVKit
import GroupActivities
import SwiftUI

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
    var isGuestPlayback: Bool = false
    @Environment(\.dismiss) private var dismiss

    @State private var player: AVPlayer?
    @State private var playSessionId = UUID().uuidString
    @State private var progressTask: Task<Void, Never>?
    @State private var handoffTask: Task<Void, Never>?
    @State private var activeStreamURLString: String?
    @State private var handedOffPreserveEncoding = false
    @State private var didStop = false
    @State private var errorMessage: String?
    @State private var fallbackSubTracks: [JellyfinService.ExternalSubtitleTrack] = []
    @State private var selectedFallbackSubId: Int? = nil
    @State private var parsedVTTCues: [VTTCue] = []
    @State private var activeCaptionText: String = ""
    @State private var captionTask: Task<Void, Never>?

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
                    Button("Close") { dismiss() }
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
        .onDisappear {
            stopPlayback()
        }
    }

    private func startPlayback() async {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            AppLogger.warning("JellyfinPlayerSheet: AVAudioSession error — \(error)")
        }

        do {
            let streamURL: URL
            let authHeader: String?
            let resolvedSessionId: String

            if let directHLS = overrideDirectHLSURL {
                streamURL = directHLS
                authHeader = nil
                resolvedSessionId = UUID().uuidString
            } else if let hotURL = overrideHotStreamURL {
                // Fast-path Handoff: reuse the already-hot HLS stream from the previous device!
                streamURL = hotURL
                authHeader = jellyfin.accessToken.map { jellyfin.authorizationHeader(token: $0) }
                resolvedSessionId = UUID().uuidString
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
            if let authHeader {
                asset = AVURLAsset(
                    url: streamURL,
                    options: [
                        "AVURLAssetHTTPHeaderFieldsKey": [
                            "Authorization": authHeader
                        ]
                    ]
                )
            } else {
                asset = AVURLAsset(url: streamURL)
            }
            let playerItem = AVPlayerItem(asset: asset)
            playerItem.preferredForwardBufferDuration = 15

            let startSeconds: Double? = {
                if let explicit = initialResumeSeconds, explicit > 1 { return explicit }
                if overrideDirectHLSURL == nil && item.hasResumePosition { return item.resumeSeconds }
                return nil
            }()

            // Create AVPlayer empty and seek BEFORE attaching/playing so AVPlayer never fetches segment 0 (00:00:00) on resume/handoff!
            let avPlayer = AVPlayer()
            avPlayer.allowsExternalPlayback = true
            avPlayer.automaticallyWaitsToMinimizeStalling = true

            PlayNowService.shared.logTelemetry(
                jellyfin: jellyfin,
                event: "play_start",
                title: item.name,
                positionSeconds: startSeconds ?? 0
            )

            if let groupSession {
                avPlayer.replaceCurrentItem(with: playerItem)
                avPlayer.playbackCoordinator.coordinateWithSession(groupSession)
                self.player = avPlayer
                avPlayer.play()
            } else if let startSeconds {
                let target = CMTime(seconds: startSeconds, preferredTimescale: 600)
                playerItem.seek(to: target, toleranceBefore: .positiveInfinity, toleranceAfter: .positiveInfinity, completionHandler: nil)
                avPlayer.replaceCurrentItem(with: playerItem)
                self.player = avPlayer
                avPlayer.play()
            } else {
                avPlayer.replaceCurrentItem(with: playerItem)
                self.player = avPlayer
                avPlayer.play()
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

            guard overrideDirectHLSURL == nil, !isGuestPlayback, jellyfin.isConnected else { return }

            let sessionId = resolvedSessionId
            let itemId = item.id
            let sourceId = item.primaryMediaSourceId

            await jellyfin.reportPlaybackStart(
                itemId: itemId,
                mediaSourceId: sourceId,
                playSessionId: sessionId
            )

            // Live 2-second Handoff heartbeat + auto-pause when another device takes over
            let handoffStreamURL = activeStreamURLString
            handoffTask = Task { @MainActor in
                var firstBeat = true
                while !Task.isCancelled {
                    guard let currentPlayer = self.player else { break }
                    let secs = currentPlayer.currentTime().seconds
                    let pos = (secs.isFinite && secs > 0) ? secs : (startSeconds ?? 0)
                    let dur = currentPlayer.currentItem?.duration.seconds
                    let res = await HandoffManager.shared.sendHeartbeat(
                        jellyfin: jellyfin,
                        itemId: itemId,
                        mediaSourceId: sourceId,
                        title: item.name,
                        seriesName: item.seriesName,
                        positionSeconds: pos,
                        durationSeconds: (dur?.isFinite == true) ? dur : nil,
                        isPlaying: currentPlayer.timeControlStatus == .playing,
                        streamURL: handoffStreamURL,
                        streamCodec: "hevc",
                        force: firstBeat
                    )
                    firstBeat = false
                    if res.shouldPause {
                        handedOffPreserveEncoding = res.preserveEncoding
                        currentPlayer.pause()
                        dismiss()
                        break
                    }
                    try? await Task.sleep(for: .seconds(2))
                }
            }

            progressTask = Task { @MainActor in
                var wasWaiting = false
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(10))
                    guard let currentPlayer = self.player else { break }
                    let seconds = currentPlayer.currentTime().seconds
                    let isWaiting = currentPlayer.timeControlStatus == .waitingToPlayAtSpecifiedRate
                    if isWaiting && !wasWaiting {
                        PlayNowService.shared.logTelemetry(
                            jellyfin: jellyfin,
                            event: "stall",
                            title: item.name,
                            positionSeconds: seconds,
                            extra: ["reason": currentPlayer.reasonForWaitingToPlay?.rawValue ?? "unknown"]
                        )
                    } else if !isWaiting && wasWaiting {
                        PlayNowService.shared.logTelemetry(
                            jellyfin: jellyfin,
                            event: "stall_recovered",
                            title: item.name,
                            positionSeconds: seconds
                        )
                    }
                    wasWaiting = isWaiting
                    guard seconds.isFinite, seconds > 0 else { continue }
                    await jellyfin.reportPlaybackProgress(
                        itemId: itemId,
                        mediaSourceId: sourceId,
                        playSessionId: sessionId,
                        positionSeconds: seconds,
                        isPaused: currentPlayer.timeControlStatus != .playing
                    )
                }
            }
        } catch {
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
                let cues = VTTCue.parse(raw)
                self.parsedVTTCues = cues
                while !Task.isCancelled {
                    if let t = self.player?.currentTime().seconds, t.isFinite {
                        let matching = cues.filter { t >= $0.start && t <= $0.end }.map(\.text).joined(separator: "\n")
                        if self.activeCaptionText != matching {
                            self.activeCaptionText = matching
                        }
                    }
                    try? await Task.sleep(for: .milliseconds(120))
                }
            } catch {
                AppLogger.warning("JellyfinPlayerSheet: failed loading VTT subtitles — \(error)")
            }
        }
    }

    private func stopPlayback() {
        guard !didStop else { return }
        didStop = true
        progressTask?.cancel()
        progressTask = nil
        handoffTask?.cancel()
        handoffTask = nil
        captionTask?.cancel()
        captionTask = nil
        activeCaptionText = ""
        let seconds = player?.currentTime().seconds ?? 0
        PlayNowService.shared.logTelemetry(
            jellyfin: jellyfin,
            event: "play_stop",
            title: item.name,
            positionSeconds: seconds
        )
        player?.pause()
        player = nil

        guard !isGuestPlayback, jellyfin.isConnected else { return }
        let sessionId = playSessionId
        let itemId = item.id
        let sourceId = item.primaryMediaSourceId
        let preserve = handedOffPreserveEncoding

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
            await jellyfin.refreshLibrary()
        }
    }
}

// MARK: - VTTCue Parser (Fallback External Subtitles)

private struct VTTCue: Sendable {
    let start: Double
    let end: Double
    let text: String

    static func parse(_ raw: String) -> [VTTCue] {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let blocks = normalized.components(separatedBy: "\n\n")
        var cues: [VTTCue] = []
        cues.reserveCapacity(blocks.count)
        for block in blocks {
            let lines = block.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            guard let arrowIdx = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let timing = lines[arrowIdx].components(separatedBy: "-->")
            guard timing.count >= 2,
                  let start = parseTimestamp(timing[0]),
                  let end = parseTimestamp(timing[1].split(separator: " ").first.map(String.init) ?? timing[1]) else {
                continue
            }
            let bodyLines = lines[(arrowIdx + 1)...].map { stripTags($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard !bodyLines.isEmpty else { continue }
            cues.append(VTTCue(start: start, end: end, text: bodyLines.joined(separator: "\n")))
        }
        return cues
    }

    private static func parseTimestamp(_ raw: String) -> Double? {
        let cleaned = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let parts = cleaned.split(separator: ":").map(String.init)
        if parts.count == 3, let h = Double(parts[0]), let m = Double(parts[1]), let s = Double(parts[2]) {
            return h * 3600 + m * 60 + s
        }
        if parts.count == 2, let m = Double(parts[0]), let s = Double(parts[1]) {
            return m * 60 + s
        }
        return nil
    }

    private static func stripTags(_ text: String) -> String {
        text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
    }
}

// MARK: - NativeVideoPlayerController

private struct NativeVideoPlayerController: UIViewControllerRepresentable {
    let player: AVPlayer
    let fallbackSubTracks: [JellyfinService.ExternalSubtitleTrack]
    let selectedFallbackSubId: Int?
    let onSelectFallbackSub: (Int?) -> Void

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.allowsPictureInPicturePlayback = true
#if !os(tvOS)
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        controller.entersFullScreenWhenPlaybackBegins = false
        controller.exitsFullScreenWhenPlaybackEnds = false
#endif
        applySubtitleMenu(to: controller)
        return controller
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {
        if uiViewController.player !== player {
            uiViewController.player = player
        }
        applySubtitleMenu(to: uiViewController)
    }

    private func applySubtitleMenu(to controller: AVPlayerViewController) {
#if os(tvOS)
        guard !fallbackSubTracks.isEmpty else {
            if !controller.transportBarCustomMenuItems.isEmpty {
                controller.transportBarCustomMenuItems = []
            }
            return
        }
        var actions: [UIAction] = [
            UIAction(
                title: "Off",
                state: selectedFallbackSubId == nil ? .on : .off
            ) { _ in
                onSelectFallbackSub(nil)
            }
        ]
        for track in fallbackSubTracks {
            actions.append(
                UIAction(
                    title: track.title,
                    state: selectedFallbackSubId == track.id ? .on : .off
                ) { _ in
                    onSelectFallbackSub(track.id)
                }
            )
        }
        let menu = UIMenu(
            title: "Subtitles",
            image: UIImage(systemName: selectedFallbackSubId != nil ? "captions.bubble.fill" : "captions.bubble"),
            children: actions
        )
        controller.transportBarCustomMenuItems = [menu]
#endif
    }
}
