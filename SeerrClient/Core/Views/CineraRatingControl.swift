import SwiftUI

struct CineraRatingControl: View {
    @Environment(JellyfinService.self) private var jellyfin
    @State private var saveFailed = false

    let tmdbId: Int
    let mediaType: String
    let title: String

    private let history = HandoffManager.shared

    var body: some View {
        if tmdbId > 0, jellyfin.isConnected {
            VStack(alignment: .leading, spacing: 8) {
                #if os(iOS)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) { buttons }
                    VStack(alignment: .leading, spacing: 6) { buttons }
                }
                #else
                HStack(spacing: 10) { buttons }
                #endif

                if saveFailed {
                    Text("Couldn’t save rating. Try again.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Rating")
            .task(id: CineraServerClient.shared.gatewayURL(path: "/api/history", jellyfin: jellyfin)) {
                await history.refreshRatings(jellyfin: jellyfin)
            }
        }
    }

    private var buttons: some View {
        ForEach(CineraRatingTier.allCases, id: \.self) { tier in
            let selected = history.rating(mediaType: mediaType, tmdbId: tmdbId) == tier
            let tint = tier == .dislike
                ? Color(red: 0.88, green: 0.50, blue: 0.49)
                : Color(red: 229.0 / 255, green: 184.0 / 255, blue: 92.0 / 255)

            ratingButton(tier, selected: selected)
                .foregroundStyle(selected ? tint : Color.primary)
                .buttonBorderShape(.capsule)
                .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }

    @ViewBuilder
    private func ratingButton(_ tier: CineraRatingTier, selected: Bool) -> some View {
        if #available(iOS 26.0, macOS 26.0, tvOS 26.0, *) {
            button(tier, selected: selected).buttonStyle(.glass)
        } else {
            button(tier, selected: selected).buttonStyle(.bordered)
        }
    }

    private func button(_ tier: CineraRatingTier, selected: Bool) -> some View {
        Button {
            guard !history.isSavingRating(mediaType: mediaType, tmdbId: tmdbId) else { return }
            saveFailed = false
            Task {
                saveFailed = !(await history.setRating(
                    tmdbId: tmdbId, mediaType: mediaType, title: title, tier: tier, jellyfin: jellyfin
                ))
            }
        } label: {
            Label(tier.label, systemImage: tier.symbol(selected: selected))
                .font(.subheadline.weight(.medium))
                .fixedSize()
                #if os(iOS)
                .frame(minHeight: 36)
                #endif
        }
    }
}

struct LibraryCardActions: View {
    @Environment(JellyfinService.self) private var jellyfin

    let item: JellyfinItem
    let isContinueWatching: Bool
    let onPlay: () -> Void
    let onDetails: (() -> Void)?
    let onFailure: (String) -> Void

    var body: some View {
        Button(action: onPlay) {
            Label(isContinueWatching ? "Resume" : item.isSeries ? "View Episodes" : "Play", systemImage: "play")
        }
        Button {
            onDetails?()
        } label: {
            Label("View Details & Rate", systemImage: "info.circle")
        }
        .disabled(onDetails == nil)
        if let identity = jellyfin.ratingIdentity(for: item) {
            Button {
                Task {
                    let saved = await HandoffManager.shared.setRating(
                        tmdbId: identity.tmdbId, mediaType: identity.mediaType,
                        title: identity.displayTitle, tier: .dislike, jellyfin: jellyfin, toggle: false
                    )
                    if !saved { onFailure("Couldn’t save rating. Try again.") }
                }
            } label: {
                Label("Not for me", systemImage: "hand.thumbsdown")
            }
        }
        if isContinueWatching {
            Button {
                Task {
                    do {
                        try await CineraServerClient.shared.removeFromContinueWatching(item: item, jellyfin: jellyfin)
                    } catch {
                        onFailure("Couldn’t clear resume position. Try again.")
                    }
                }
            } label: {
                Label("Remove from Continue Watching", systemImage: "xmark.circle")
            }
        }
    }
}

extension View {
    func libraryActionAlert(message: Binding<String?>) -> some View {
        alert("Library", isPresented: Binding(
            get: { message.wrappedValue != nil },
            set: { if !$0 { message.wrappedValue = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(message.wrappedValue ?? "")
        }
    }
}
