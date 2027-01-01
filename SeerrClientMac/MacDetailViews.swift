import SwiftUI

// MARK: - Full-Screen Cinema Detail Views

struct MacSeerrDetailView: View {
    @Environment(TVSeerrService.self) private var seerr
    @Environment(JellyfinService.self) private var jellyfin

    let item: TVMediaItem
    let onClose: () -> Void
    let onPlay: (JellyfinItem) -> Void
    let onSelectSimilar: (TVMediaItem) -> Void

    @State private var isSubmitting = false
    @State private var statusMessage: String?
    @State private var similarItems: [TVMediaItem] = []

    private var profiles: [TVQualityProfile] {
        item.isTV ? seerr.tvProfiles : seerr.movieProfiles
    }

    private var jellyfinMatch: JellyfinItem? {
        if item.isTV { return jellyfin.tvShows.first { $0.tmdbId == item.id } }
        return jellyfin.movies.first { $0.tmdbId == item.id }
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    if let year = item.year { Text(year) }
                    Text("·")
                    Text(item.isTV ? "TV Show" : "Movie")
                    if let rating = item.voteAverage, rating > 0 {
                        Text("·")
                        Text(String(format: "★ %.1f", rating))
                    }
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white.opacity(0.75))

                Text(item.displayTitle)
                    .font(.system(size: 42, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(2)

                if let overview = item.overview, !overview.isEmpty {
                    Text(overview)
                        .font(.body)
                        .foregroundStyle(.white.opacity(0.84))
                        .lineLimit(4)
                        .frame(maxWidth: 640, alignment: .leading)
                }

                HStack(spacing: 12) {
                    if let match = jellyfinMatch, !match.isSeries {
                        Button {
                            onPlay(match)
                        } label: {
                            Label(match.hasResumePosition ? "Resume" : "Play", systemImage: "play.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                    } else {
                        Button {
                            Task { await submitRequest() }
                        } label: {
                            if isSubmitting {
                                ProgressView().controlSize(.small)
                            } else {
                                Label(item.isTV ? "Add Show" : "Add to Library", systemImage: "plus")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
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
                    .controlSize(.large)

                    Button {
                        Task { await seerr.toggleWatchlist(item) }
                    } label: {
                        Label(
                            seerr.isInWatchlist(item) ? "In Watchlist" : "Watchlist",
                            systemImage: seerr.isInWatchlist(item) ? "bookmark.fill" : "bookmark"
                        )
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
                .padding(.top, 6)

                CineraRatingControl(tmdbId: item.id, mediaType: item.isTV ? "tv" : "movie", title: item.displayTitle)

                if let statusMessage {
                    Text(statusMessage)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.green)
                }

                if !similarItems.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(item.isTV ? "Similar Shows" : "Similar Movies")
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.9))
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 14) {
                                ForEach(similarItems) { sim in
                                    Button {
                                        onSelectSimilar(sim)
                                    } label: {
                                        VStack(alignment: .leading, spacing: 6) {
                                            AsyncImage(url: sim.posterURL) { phase in
                                                if case .success(let img) = phase {
                                                    img.resizable().scaledToFill()
                                                } else {
                                                    Color.white.opacity(0.08)
                                                }
                                            }
                                            .frame(width: 112, height: 168)
                                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                            Text(sim.displayTitle)
                                                .font(.caption.weight(.medium))
                                                .foregroundStyle(.white.opacity(0.9))
                                                .lineLimit(1)
                                                .frame(width: 112, alignment: .leading)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    .padding(.top, 10)
                }
            }
            .padding(.leading, 56)
            .padding(.trailing, 56)
            .padding(.bottom, 40)
        }
        .task(id: "\(item.isTV ? "tv" : "movie")-\(item.id)") {
            similarItems = []
            statusMessage = nil
            similarItems = await seerr.fetchSimilar(tmdbId: item.id, isTV: item.isTV)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .background {
            GeometryReader { geo in
                ZStack {
                    macObsidian
                    AsyncImage(url: item.backdropURL ?? item.posterURL) { phase in
                        if case .success(let img) = phase {
                            img.resizable().scaledToFill()
                        } else {
                            Color(red: 0.05, green: 0.06, blue: 0.09)
                        }
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()

                    LinearGradient(
                        colors: [.clear, macObsidian.opacity(0.45), macObsidian.opacity(0.96)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    LinearGradient(
                        colors: [macObsidian.opacity(0.92), macObsidian.opacity(0.4), .clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                }
            }
            .ignoresSafeArea()
        }
        .overlay(alignment: .topLeading) {
            Button(action: onClose) {
                Label("Back", systemImage: "chevron.left")
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.escape, modifiers: [])
            .padding(.top, 44)
            .padding(.leading, 24)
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

struct MacLibraryDetailView: View {
    @Environment(JellyfinService.self) private var jellyfin
    @Environment(NetworkRouteManager.self) private var routeManager
    @Environment(TVSeerrService.self) private var seerr

    let item: JellyfinItem
    let onClose: () -> Void
    let onPlay: (JellyfinItem) -> Void

    @State private var episodes: [JellyfinItem] = []
    @State private var confirmDelete = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            ScrollView {
                VStack(alignment: .leading, spacing: 32) {
                    Spacer(minLength: item.isSeries && !episodes.isEmpty ? 200 : 320)

                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 10) {
                            if let yr = item.productionYear { Text(String(yr)) }
                            if let dur = item.durationText { Text("· \(dur)") }
                            if let res = item.resolutionBadge { Text("· \(res)") }
                            if item.isHDR { Text("· HDR") }
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.75))

                        Text(item.cleanDisplayName)
                            .font(.system(size: 42, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(2)

                        if let overview = item.overview, !overview.isEmpty {
                            Text(overview)
                                .font(.body)
                                .foregroundStyle(.white.opacity(0.84))
                                .lineLimit(4)
                                .frame(maxWidth: 640, alignment: .leading)
                        }

                        HStack(spacing: 12) {
                            if !item.isSeries {
                                Button {
                                    onPlay(item)
                                } label: {
                                    Label(item.hasResumePosition ? "Resume" : "Play", systemImage: "play.fill")
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.large)
                            } else if let firstEp = episodes.first {
                                Button {
                                    onPlay(firstEp)
                                } label: {
                                    Label("Play Episode 1", systemImage: "play.fill")
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.large)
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
                                .controlSize(.large)
                            }

                            Button(role: .destructive) {
                                confirmDelete = true
                            } label: {
                                Label("Remove", systemImage: "trash")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.large)
                        }
                        .padding(.top, 6)

                        if let tmdb = item.tmdbId {
                            CineraRatingControl(tmdbId: tmdb, mediaType: item.isSeries ? "tv" : "movie", title: item.cleanDisplayName)
                        }
                    }
                    .padding(.horizontal, 56)

                    if item.isSeries && !episodes.isEmpty {
                        VStack(alignment: .leading, spacing: 14) {
                            Text("Episodes")
                                .font(.title3.bold())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 56)

                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(spacing: 18) {
                                    ForEach(episodes) { ep in
                                        Button {
                                            onPlay(ep)
                                        } label: {
                                            VStack(alignment: .leading, spacing: 8) {
                                                AsyncImage(url: jellyfin.primaryImageURL(for: ep.id, maxWidth: 520, tag: ep.primaryImageTag)) { phase in
                                                    if case .success(let img) = phase {
                                                        img.resizable().scaledToFill()
                                                    } else {
                                                        Rectangle().fill(macCardSurface)
                                                    }
                                                }
                                                .frame(width: 260, height: 146)
                                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                                                Text("\(ep.episodeCode ?? "") · \(ep.name)")
                                                    .font(.subheadline.weight(.semibold))
                                                    .foregroundStyle(.white)
                                                    .lineLimit(1)
                                                    .frame(width: 260, alignment: .leading)
                                            }
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.horizontal, 56)
                                .padding(.vertical, 8)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 56)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            GeometryReader { geo in
                let heroURL = item.hasBackdropImage
                    ? jellyfin.backdropImageURL(for: item.id, maxWidth: 1920, tag: item.backdropImageTags?.first)
                    : jellyfin.primaryImageURL(for: item.id, maxWidth: 1200, tag: item.primaryImageTag)
                ZStack {
                    macObsidian
                    AsyncImage(url: heroURL) { phase in
                        if case .success(let img) = phase {
                            img.resizable().scaledToFill()
                        } else {
                            Color(red: 0.05, green: 0.06, blue: 0.09)
                        }
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()

                    LinearGradient(
                        colors: [.clear, macObsidian.opacity(0.5), macObsidian.opacity(0.96)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    LinearGradient(
                        colors: [macObsidian.opacity(0.92), macObsidian.opacity(0.42), .clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                }
            }
            .ignoresSafeArea()
        }
        .overlay(alignment: .topLeading) {
            Button(action: onClose) {
                Label("Back", systemImage: "chevron.left")
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.escape, modifiers: [])
            .padding(.top, 44)
            .padding(.leading, 24)
        }
        .task {
            if !item.isSeries {
                jellyfin.prewarmPlayback(for: item)
                return
            }
            episodes = (try? await jellyfin.fetchEpisodes(seriesId: item.id)) ?? []
        }
        .alert("Remove \"\(item.cleanDisplayName)\"?", isPresented: $confirmDelete) {
            Button("Remove", role: .destructive) {
                onClose()
                HandoffManager.shared.removeFromLibrary(item: item, jellyfin: jellyfin, routeManager: routeManager)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the downloaded files from your library.")
        }
    }
}
