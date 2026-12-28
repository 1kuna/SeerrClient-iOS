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
    var isGuestPlayback: Bool = false
    @Environment(\.dismiss) private var dismiss

    @State private var player: AVPlayer?
    @State private var playSessionId = UUID().uuidString
    @State private var progressTask: Task<Void, Never>?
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
            let avPlayer = AVPlayer(playerItem: playerItem)
            avPlayer.allowsExternalPlayback = true
            avPlayer.automaticallyWaitsToMinimizeStalling = true

            PlayNowService.shared.logTelemetry(
                jellyfin: jellyfin,
                event: "play_start",
                title: item.name,
                positionSeconds: item.hasResumePosition ? item.resumeSeconds : 0
            )

            if let groupSession {
                avPlayer.playbackCoordinator.coordinateWithSession(groupSession)
                self.player = avPlayer
                avPlayer.play()
            } else if overrideDirectHLSURL == nil && item.hasResumePosition {
                let target = CMTime(seconds: item.resumeSeconds, preferredTimescale: 600)
                self.player = avPlayer
                avPlayer.seek(to: target, toleranceBefore: .positiveInfinity, toleranceAfter: .positiveInfinity) { _ in
                    Task { @MainActor in
                        avPlayer.play()
                    }
                }
            } else {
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
        progressTask?.cancel()
        progressTask = nil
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

        Task {
            if seconds.isFinite, seconds > 0 {
                await jellyfin.reportPlaybackStopped(
                    itemId: itemId,
                    mediaSourceId: sourceId,
                    playSessionId: sessionId,
                    positionSeconds: seconds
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
