import SwiftUI

// MARK: - Full-Screen Cinema Detail View (Discover / Search / Watchlist)

struct TVSeerrDetailSheet: View {
    @Environment(TVSeerrService.self) private var seerr
    @Environment(JellyfinService.self) private var jellyfin
    @Environment(\.dismiss) private var dismiss

    let item: TVMediaItem
    let onPlay: (JellyfinItem) -> Void
    let onSelectSimilar: (TVMediaItem) -> Void

    @State private var isSubmitting = false
    @State private var statusMessage: String?
    @State private var similarItems: [TVMediaItem] = []

    private var profiles: [TVQualityProfile] {
        item.isTV ? seerr.tvProfiles : seerr.movieProfiles
    }

    private var jellyfinMatch: JellyfinItem? {
        if item.isTV {
            return jellyfin.tvShows.first { $0.tmdbId == item.id }
        }
        return jellyfin.movies.first { $0.tmdbId == item.id }
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Color(red: 0.03, green: 0.04, blue: 0.06)
                .ignoresSafeArea()

            // Full-bleed Apple TV+ style backdrop artwork
            AsyncImage(url: item.backdropURL ?? item.posterURL) { phase in
                if case .success(let image) = phase {
                    image
                        .resizable()
                        .scaledToFill()
                } else {
                    Color(red: 0.05, green: 0.06, blue: 0.09)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .ignoresSafeArea()

            // Cinema vignette gradients for razor-sharp typography
            LinearGradient(
                colors: [
                    .clear,
                    Color(red: 0.03, green: 0.04, blue: 0.06).opacity(0.45),
                    Color(red: 0.03, green: 0.04, blue: 0.06).opacity(0.95)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            LinearGradient(
                colors: [
                    Color(red: 0.03, green: 0.04, blue: 0.06).opacity(0.92),
                    Color(red: 0.03, green: 0.04, blue: 0.06).opacity(0.45),
                    .clear
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
            .ignoresSafeArea()

            // Lower-left editorial stack
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 12) {
                    if let year = item.year {
                        Text(year)
                    }
                    Text("·")
                    Text(item.isTV ? "TV Show" : "Movie")
                    if let rating = item.voteAverage, rating > 0 {
                        Text("·")
                        Text(String(format: "★ %.1f", rating))
                    }
                }
                .font(.callout.weight(.semibold))
                .foregroundStyle(.white.opacity(0.75))

                Text(item.displayTitle)
                    .font(.system(size: 58, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(2)

                if let overview = item.overview, !overview.isEmpty {
                    Text(overview)
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.84))
                        .lineLimit(3)
                        .frame(maxWidth: 820, alignment: .leading)
                }

                HStack(spacing: 20) {
                    if let match = jellyfinMatch, !match.isSeries {
                        Button {
                            onPlay(match)
                        } label: {
                            Label(match.hasResumePosition ? "Resume" : "Play", systemImage: "play.fill")
                        }
                        .buttonStyle(.borderedProminent)
                    } else {
                        Button {
                            Task { await submitRequest() }
                        } label: {
                            if isSubmitting {
                                ProgressView()
                            } else {
                                Label(item.isTV ? "Add Show" : "Add to Library", systemImage: "plus")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isSubmitting)
                    }

                    let watched = HandoffManager.shared.isWatched(tmdbId: item.id)
                    Button {
                        Task {
                            let saved = await HandoffManager.shared.setWatched(
                                tmdbId: item.id,
                                mediaType: item.isTV ? "tv" : "movie",
                                title: item.displayTitle,
                                watched: !watched,
                                itemId: jellyfinMatch?.id,
                                jellyfin: jellyfin
                            )
                            if saved && !watched { await seerr.removeFromWatchlist(tmdbId: item.id, isTV: item.isTV) }
                        }
                    } label: {
                        Label(watched ? "Watched" : "Mark Watched", systemImage: watched ? "checkmark.circle.fill" : "checkmark.circle")
                    }
                    .buttonStyle(.bordered)

                    Button {
                        Task { await seerr.toggleWatchlist(item) }
                    } label: {
                        Label(
                            seerr.isInWatchlist(item) ? "In Watchlist" : "Watchlist",
                            systemImage: seerr.isInWatchlist(item) ? "bookmark.fill" : "bookmark"
                        )
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.top, 8)

                CineraRatingControl(tmdbId: item.id, mediaType: item.isTV ? "tv" : "movie", title: item.displayTitle)

                if let statusMessage {
                    Text(statusMessage)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.green)
                        .padding(.top, 4)
                }

                if !similarItems.isEmpty {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(item.isTV ? "Similar Shows" : "Similar Movies")
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.9))
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 26) {
                                ForEach(similarItems) { sim in
                                    Button {
                                        onSelectSimilar(sim)
                                    } label: {
                                        VStack(alignment: .leading, spacing: 8) {
                                            AsyncImage(url: sim.posterURL) { phase in
                                                if case .success(let img) = phase {
                                                    img.resizable().scaledToFill()
                                                } else {
                                                    Color.white.opacity(0.08)
                                                }
                                            }
                                            .frame(width: 150, height: 225)
                                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                            Text(sim.displayTitle)
                                                .font(.caption.weight(.medium))
                                                .foregroundStyle(.white.opacity(0.9))
                                                .lineLimit(1)
                                                .frame(width: 150, alignment: .leading)
                                        }
                                    }
                                    .buttonStyle(.card)
                                }
                            }
                            .padding(.vertical, 8)
                        }
                    }
                    .padding(.top, 12)
                }
            }
            .padding(.leading, 90)
            .padding(.trailing, 90)
            .padding(.bottom, 54)
        }
        .task(id: "\(item.isTV ? "tv" : "movie")-\(item.id)") {
            similarItems = []
            statusMessage = nil
            similarItems = await seerr.fetchSimilar(tmdbId: item.id, isTV: item.isTV)
        }
    }

    private func submitRequest() async {
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            let pid = QualityPreset.preferred.resolveProfileId(from: profiles)
            try await seerr.requestMedia(item, profileId: pid)
            statusMessage = "Added — downloading to your library."
        } catch {
            statusMessage = "Couldn't add title: \(error.localizedDescription)"
        }
    }
}

// MARK: - Full-Screen Cinema Library Detail View

struct TVLibraryDetailSheet: View {
    @Environment(JellyfinService.self) private var jellyfin
    @Environment(NetworkRouteManager.self) private var routeManager
    @Environment(TVSeerrService.self) private var seerr
    @Environment(\.dismiss) private var dismiss

    let item: JellyfinItem
    let onPlay: (JellyfinItem) -> Void
    @State private var episodes: [JellyfinItem] = []
    @State private var confirmDelete = false

    var body: some View {
        ZStack {
            Color(red: 0.03, green: 0.04, blue: 0.06)
                .ignoresSafeArea()

            // Full-bleed backdrop (falls back cleanly to primary poster if backdrop isn't tagged yet)
            let heroURL = item.hasBackdropImage
                ? jellyfin.backdropImageURL(for: item.id, maxWidth: 1920, tag: item.backdropImageTags?.first)
                : jellyfin.primaryImageURL(for: item.id, maxWidth: 1200, tag: item.primaryImageTag)
            AsyncImage(url: heroURL) { phase in
                if case .success(let image) = phase {
                    image
                        .resizable()
                        .scaledToFill()
                } else {
                    Color(red: 0.05, green: 0.06, blue: 0.09)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .ignoresSafeArea()

            LinearGradient(
                colors: [
                    .clear,
                    Color(red: 0.03, green: 0.04, blue: 0.06).opacity(0.5),
                    Color(red: 0.03, green: 0.04, blue: 0.06).opacity(0.96)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            LinearGradient(
                colors: [
                    Color(red: 0.03, green: 0.04, blue: 0.06).opacity(0.92),
                    Color(red: 0.03, green: 0.04, blue: 0.06).opacity(0.42),
                    .clear
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
            .ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 44) {
                    Spacer(minLength: item.isSeries && !episodes.isEmpty ? 300 : 460)

                    VStack(alignment: .leading, spacing: 20) {
                        HStack(spacing: 12) {
                            if let yr = item.productionYear { Text(String(yr)) }
                            if let dur = item.durationText { Text("· \(dur)") }
                            if let res = item.resolutionBadge { Text("· \(res)") }
                            if item.isHDR { Text("· HDR") }
                        }
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.75))

                        Text(item.cleanDisplayName)
                            .font(.system(size: 58, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(2)

                        if let overview = item.overview, !overview.isEmpty {
                            Text(overview)
                                .font(.callout)
                                .foregroundStyle(.white.opacity(0.84))
                                .lineLimit(3)
                                .frame(maxWidth: 820, alignment: .leading)
                        }

                        HStack(spacing: 20) {
                            if !item.isSeries {
                                Button {
                                    onPlay(item)
                                } label: {
                                    Label(item.hasResumePosition ? "Resume" : "Play", systemImage: "play.fill")
                                }
                                .buttonStyle(.borderedProminent)
                            } else if let firstEp = episodes.first {
                                Button {
                                    onPlay(firstEp)
                                } label: {
                                    Label("Play Episode 1", systemImage: "play.fill")
                                }
                                .buttonStyle(.borderedProminent)
                            }

                            if let tmdb = item.tmdbId {
                                let watched = HandoffManager.shared.isWatched(tmdbId: tmdb)
                                Button {
                                    Task {
                                        let saved = await HandoffManager.shared.setWatched(
                                            tmdbId: tmdb,
                                            mediaType: item.isSeries ? "tv" : "movie",
                                            title: item.cleanDisplayName,
                                            watched: !watched,
                                            itemId: item.id,
                                            jellyfin: jellyfin,
                                            routeManager: routeManager
                                        )
                                        if saved && !watched { await seerr.removeFromWatchlist(tmdbId: tmdb, isTV: item.isSeries) }
                                    }
                                } label: {
                                    Label(watched ? "Watched" : "Mark Watched", systemImage: watched ? "checkmark.circle.fill" : "checkmark.circle")
                                }
                                .buttonStyle(.bordered)
                            }

                            Button(role: .destructive) {
                                confirmDelete = true
                            } label: {
                                Label("Remove", systemImage: "trash")
                            }
                            .buttonStyle(.bordered)
                        }
                        .padding(.top, 8)

                        if let tmdb = item.tmdbId {
                            CineraRatingControl(tmdbId: tmdb, mediaType: item.isSeries ? "tv" : "movie", title: item.cleanDisplayName)
                        }
                    }
                    .padding(.horizontal, 90)
                    .focusSection()

                    if item.isSeries && !episodes.isEmpty {
                        VStack(alignment: .leading, spacing: 18) {
                            Text("Episodes")
                                .font(.title3.bold())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 90)

                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(spacing: 32) {
                                    ForEach(episodes) { ep in
                                        Button {
                                            onPlay(ep)
                                        } label: {
                                            VStack(alignment: .leading, spacing: 10) {
                                                AsyncImage(url: jellyfin.primaryImageURL(for: ep.id, maxWidth: 640)) { phase in
                                                    if case .success(let img) = phase {
                                                        img.resizable().scaledToFill()
                                                    } else {
                                                        Rectangle().fill(.white.opacity(0.1))
                                                    }
                                                }
                                                .frame(width: 380, height: 214)
                                                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                                                Text("\(ep.episodeCode ?? "") · \(ep.name)")
                                                    .font(.callout.weight(.semibold))
                                                    .foregroundStyle(.white)
                                                    .lineLimit(1)
                                                    .frame(width: 380, alignment: .leading)
                                            }
                                        }
                                        .buttonStyle(.card)
                                        .buttonBorderShape(.roundedRectangle(radius: 16))
                                    }
                                }
                                .padding(.horizontal, 90)
                                .padding(.vertical, 24)
                            }
                            .scrollClipDisabled()
                        }
                        .focusSection()
                    }
                }
                .padding(.bottom, 70)
            }
            .scrollClipDisabled()
        }
        .task {
            if !item.isSeries {
                jellyfin.prewarmPlayback(for: item)
                return
            }
            episodes = (try? await jellyfin.fetchEpisodes(seriesId: item.id)) ?? []
        }
        .alert("Remove \"\(item.name)\"?", isPresented: $confirmDelete) {
            Button("Remove", role: .destructive) {
                dismiss()
                HandoffManager.shared.removeFromLibrary(item: item, jellyfin: jellyfin, routeManager: routeManager)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the downloaded files from your library.")
        }
    }
}
