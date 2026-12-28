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

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let player {
                NativeVideoPlayerController(player: player)
                    .ignoresSafeArea()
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

    private func stopPlayback() {
        guard !didStop else { return }
        didStop = true
        progressTask?.cancel()
        progressTask = nil
        handoffTask?.cancel()
        handoffTask = nil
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

// MARK: - NativeVideoPlayerController

private struct NativeVideoPlayerController: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.allowsPictureInPicturePlayback = true
#if !os(tvOS)
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        controller.entersFullScreenWhenPlaybackBegins = false
        controller.exitsFullScreenWhenPlaybackEnds = false
#endif
        return controller
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {
        if uiViewController.player !== player {
            uiViewController.player = player
        }
    }
}
