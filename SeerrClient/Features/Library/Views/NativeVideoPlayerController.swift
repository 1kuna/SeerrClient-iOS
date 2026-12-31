import AVFoundation
import AVKit
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#if os(iOS)
import UIKit.UIGestureRecognizerSubclass
#endif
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
#if os(iOS)
        controller.view.addGestureRecognizer(PlaybackSurfaceTapGesture())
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

#if os(iOS)
private final class PlaybackSurfaceTapGesture: UITapGestureRecognizer {
    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
    }

    // AVKit has a separate center-tap shortcut that toggles playback even while
    // the controls are hidden. Give single taps priority over that shortcut so
    // AVKit's own reveal gesture and the visible controls handle them normally.
    override func shouldBeRequiredToFail(by otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        NSStringFromClass(type(of: otherGestureRecognizer)) == "AVCenterTapGestureRecognizer"
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}
#endif
