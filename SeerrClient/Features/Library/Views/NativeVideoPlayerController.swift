import AVFoundation
import AVKit
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

#if os(macOS)
struct NativeVideoPlayerController: NSViewRepresentable {
    let player: AVPlayer
    let fallbackSubTracks: [JellyfinService.ExternalSubtitleTrack]
    let selectedFallbackSubId: Int?
    let onSelectFallbackSub: (Int?) -> Void

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .floating
        view.showsFullScreenToggleButton = true
        view.allowsPictureInPicturePlayback = true
        view.showsSharingServiceButton = false
        view.updatesNowPlayingInfoCenter = true
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player {
            nsView.player = player
        }
    }
}
#else
struct NativeVideoPlayerController: UIViewControllerRepresentable {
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
#endif
