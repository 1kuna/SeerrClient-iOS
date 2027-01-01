import SwiftUI

// MARK: - Full-Screen Cinema Detail View (Discover / Search / Watchlist)

struct TVSeerrDetailSheet: View {
    @Environment(TVSeerrService.self) private var seerr
    @Environment(JellyfinService.self) private var jellyfin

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

    @State private var details: TVShowDetails?
    @State private var season = 1
    @State private var episodes: [TVEpisodeInfo] = []
    @State private var library: [JellyfinItem] = []
    @State private var submitted = false
    @State private var playing: TVDownloadEpisode?
    @State private var pendingSeason: Int?
    @State private var pendingEpisode: String?

    private var group: GroupedDownload? {
        seerr.groupedDownloads.first {
            $0.isTV == item.isTV && ($0.tmdbId == item.id || ($0.tmdbId == nil && $0.title.localizedCaseInsensitiveCompare(item.displayTitle) == .orderedSame))
        }
    }

    private var seasons: [Int] {
        let list = details?.seasons?.map(\.seasonNumber).filter { $0 > 0 }.sorted() ?? []
        if list.isEmpty, let count = details?.numberOfSeasons, count > 0 { return Array(1...count) }
        return list
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 44) {
                hero
                if item.isTV && !seasons.isEmpty { seasonShelf }
                if !similarItems.isEmpty {
                    TVSeerrShelf(title: item.isTV ? "Similar Shows" : "Similar Movies",
                                 items: similarItems, onSelect: onSelectSimilar)
                }
            }
            .padding(.bottom, 90)
        }
        .ignoresSafeArea()
        .background(tvObsidianBackground.ignoresSafeArea())
        .fullScreenCover(item: $playing) { episode in
            if let group { DownloadPlayback(group: group, episode: episode) }
        }
        .task(id: item.id) {
            similarItems = []
            details = nil
            episodes = []
            library = []
            submitted = false
            pendingSeason = nil
            pendingEpisode = nil
            statusMessage = nil
            async let sim = seerr.fetchSimilar(tmdbId: item.id, isTV: item.isTV)
            if item.isTV {
                details = await seerr.fetchTVDetails(tmdbId: item.id)
                season = seasons.first ?? 1
            }
            similarItems = await sim
        }
        .task(id: jellyfinMatch?.id) {
            if let match = jellyfinMatch, match.isSeries {
                library = (try? await jellyfin.fetchEpisodes(seriesId: match.id)) ?? []
            }
        }
        .task {
            while !Task.isCancelled {
                await PlayNowService.shared.refresh(jellyfin: jellyfin)
                await seerr.refreshDownloadsOnly()
                if let group {
                    submitted = false
                    if group.episodes.contains(where: { $0.seasonNumber == pendingSeason }) { pendingSeason = nil }
                    if group.episodes.contains(where: { $0.code == pendingEpisode }) { pendingEpisode = nil }
                }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private var hero: some View {
        ZStack(alignment: .bottomLeading) {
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
                    primaryAction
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
                    .cinemaControl()

                    Button {
                        Task { await seerr.toggleWatchlist(item) }
                    } label: {
                        Label(
                            seerr.isInWatchlist(item) ? "In Watchlist" : "Watchlist",
                            systemImage: seerr.isInWatchlist(item) ? "bookmark.fill" : "bookmark"
                        )
                    }
                    .cinemaControl()
                }
                .padding(.top, 8)

                CineraRatingControl(tmdbId: item.id, mediaType: item.isTV ? "tv" : "movie", title: item.displayTitle)

                if let statusMessage {
                    Text(statusMessage)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.red)
                        .padding(.top, 4)
                }

            }
            .padding(.horizontal, tvMargin).padding(.bottom, 48)
        }
        .frame(maxWidth: .infinity, minHeight: 940, alignment: .bottomLeading)
        .background(TVHeroArtwork(item: item))
        .focusSection()
    }

    @ViewBuilder
    private var primaryAction: some View {
        let playable = item.isTV ? library.first { $0.parentIndexNumber == 1 && $0.indexNumber == 1 } : jellyfinMatch
        if let playable {
            Button { onPlay(playable) } label: {
                Label(playable.hasResumePosition ? "Resume" : "Play", systemImage: "play.fill")
            }.cinemaAction()
        } else if let ready = group?.episodes.first(where: { $0.readyToStart && $0.streamPath != nil }) {
            Button { playing = ready } label: { Label("Play Now", systemImage: "play.fill") }
                .cinemaAction().tint(.green)
        } else if isSubmitting || submitted || (group?.queue?.active ?? (group != nil)) {
            HStack { ProgressView(); Text("Downloading…") }
                .padding(.horizontal, 28).padding(.vertical, 16)
                .background(.regularMaterial, in: Capsule()).disabled(true)
        } else {
            Button { Task { await submitRequest() } } label: {
                Label(item.isTV ? "Add Show" : "Add to Library", systemImage: "plus")
            }.cinemaAction()
        }
    }

    private var seasonShelf: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 42) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 24) {
                        ForEach(seasons, id: \.self) { number in
                            Button("Season \(number)") { season = number }
                                .cinemaControl().tint(number == season ? Color.blue : Color.secondary)
                                .accessibilityAddTraits(number == season ? .isSelected : [])
                        }
                    }.padding(.vertical, 16)
                }.scrollClipDisabled()
                let busy = pendingSeason == season || group?.episodes.contains {
                    $0.seasonNumber == season && ["searching", "downloading", "queued"].contains($0.status)
                } == true
                Button { Task { await submitRequest(season: season) } } label: {
                    if busy { HStack { ProgressView(); Text("Downloading…") } }
                    else { Label("Download Season \(season)", systemImage: "arrow.down.circle") }
                }.cinemaControl().disabled(isSubmitting || busy)
            }.padding(.horizontal, tvMargin)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 44) {
                    ForEach(episodes) { episode in episodeCard(episode) }
                }.padding(.horizontal, tvMargin).padding(.vertical, 36)
            }.scrollClipDisabled()
        }
        .focusSection()
        .task(id: "\(item.id)-\(season)") {
            episodes = []
            let result = await seerr.fetchSeasonEpisodes(tmdbId: item.id, seasonNumber: season)
            if !Task.isCancelled { episodes = result }
        }
    }

    private func episodeCard(_ episode: TVEpisodeInfo) -> some View {
        let number = episode.episodeNumber
        let code = String(format: "S%02dE%02d", season, number)
        let local = library.first { $0.parentIndexNumber == season && $0.indexNumber == number }
        let queued = group?.episodes.first { $0.code == code }
        let ready = queued?.readyToStart == true && queued?.streamPath != nil
        let busy = pendingEpisode == code || (queued != nil && queued?.status != "failed")
        let label = local != nil ? "In Library" : ready ? "Play Now" : queued?.label ?? (busy ? "Queued" : "Download")
        return VStack(alignment: .leading, spacing: 12) {
            Button {
                if let local { onPlay(local) }
                else if ready { playing = queued }
                else if !busy { Task { await submitRequest(season: season, episode: number) } }
            } label: {
                AsyncImage(url: episode.stillPath.flatMap { URL(string: "https://image.tmdb.org/t/p/w780" + $0) } ?? item.backdropURL) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() }
                    else { Color.white.opacity(0.1) }
                }
                .frame(width: 380, height: 214).clipped()
                .overlay(alignment: .bottomLeading) {
                    Text(label).font(.caption2.bold()).padding(10).background(.regularMaterial, in: Capsule()).padding(14)
                }.clipShape(RoundedRectangle(cornerRadius: 16))
            }.buttonStyle(.card)
            Text(String(format: "E%02d · %@", number, episode.name ?? "Episode")).font(.headline).lineLimit(2)
            Text(episode.overview ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(3)
        }.frame(width: 380, alignment: .leading)
    }

    private func submitRequest(season: Int? = nil, episode: Int? = nil) async {
        guard !isSubmitting else { return }
        isSubmitting = true
        statusMessage = nil
        defer { isSubmitting = false }
        let pid = QualityPreset.preferred.resolveProfileId(from: profiles)
        do {
            if item.isTV {
                let selection = season.map { [$0] }
                let single = episode.flatMap { number in season.map { [(seasonNumber: $0, episodeNumber: number)] } }
                if let season, let episode { pendingEpisode = String(format: "S%02dE%02d", season, episode) }
                else { pendingSeason = season }
                do {
                    try await PlayNowService.shared.downloadShow(
                        tmdbId: item.id, tvdbId: details?.externalIds?.tvdbId, title: item.displayTitle,
                        posterPath: item.posterPath, profileId: pid, mode: season == nil ? "all" : nil,
                        seasons: episode == nil ? selection : nil, episodes: single, jellyfin: jellyfin
                    )
                } catch PlayNowService.QueueError.unsupported {
                    try await seerr.requestMedia(item, profileId: pid, seasons: selection)
                }
            } else {
                try await seerr.requestMedia(item, profileId: pid)
            }
            submitted = group == nil
        } catch {
            pendingEpisode = nil
            pendingSeason = nil
            statusMessage = error.localizedDescription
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
                    .padding(.horizontal, tvMargin)
                    .focusSection()

                    if item.isSeries && !episodes.isEmpty {
                        VStack(alignment: .leading, spacing: 18) {
                            Text("Episodes")
                                .font(.headline.bold())
                                .foregroundStyle(.white)
                                .padding(.horizontal, tvMargin)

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
                                .padding(.horizontal, tvMargin)
                                .padding(.vertical, 24)
                            }
                            .scrollClipDisabled()
                        }
                        .focusSection()
                    }
                }
                .padding(.bottom, 70)
            }
            .ignoresSafeArea(edges: .horizontal)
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
