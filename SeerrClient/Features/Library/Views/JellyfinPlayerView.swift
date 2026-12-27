// JellyfinPlayerView.swift
// SeerrClient
//
// Full-screen native AVPlayerViewController streaming Jellyfin HLS with
// Picture-in-Picture, AirPlay, subtitles/audio tracks, and resume position sync.

import AVFoundation
import AVKit
import GroupActivities
import SwiftUI

// MARK: - JellyfinPlayerSheet

struct JellyfinPlayerSheet: View {
    let item: JellyfinItem
    let jellyfin: JellyfinService
    var groupSession: GroupSession<WatchTogetherActivity>? = nil
    var overrideStreamURL: URL? = nil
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
        .onAppear {
            startPlayback()
        }
        .onDisappear {
            stopPlayback()
        }
    }

    private func startPlayback() {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            AppLogger.warning("JellyfinPlayerSheet: AVAudioSession error — \(error)")
        }

        guard let streamURL = overrideStreamURL ?? jellyfin.hlsStreamURL(for: item, playSessionId: playSessionId) else {
            errorMessage = "Could not build stream URL. Check your Jellyfin connection in Library."
            return
        }

        let playerItem = AVPlayerItem(url: streamURL)
        let avPlayer = AVPlayer(playerItem: playerItem)
        avPlayer.allowsExternalPlayback = true

        if let groupSession {
            avPlayer.playbackCoordinator.coordinateWithSession(groupSession)
        } else if item.hasResumePosition {
            let target = CMTime(seconds: item.resumeSeconds, preferredTimescale: 600)
            avPlayer.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        }

        self.player = avPlayer
        avPlayer.play()

        guard !isGuestPlayback, jellyfin.isConnected else { return }

        guard !isGuestPlayback, jellyfin.isConnected else { return }
        let sessionId = playSessionId
        let itemId = item.id
        let sourceId = item.primaryMediaSourceId

        Task {
            await jellyfin.reportPlaybackStart(
                itemId: itemId,
                mediaSourceId: sourceId,
                playSessionId: sessionId
            )
        }

        progressTask = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard let currentPlayer = self.player else { break }
                let seconds = currentPlayer.currentTime().seconds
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
    }

    private func stopPlayback() {
        progressTask?.cancel()
        progressTask = nil
        let seconds = player?.currentTime().seconds ?? 0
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
