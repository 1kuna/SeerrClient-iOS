import SwiftUI

// MARK: - Discover Tab

struct MacDiscoverTab: View {
    @Environment(JellyfinService.self) private var jellyfin
    @Environment(TVSeerrService.self) private var seerr
    let onSelect: (TVMediaItem) -> Void
    let onHandoffTakeover: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                if let remote = HandoffManager.shared.remoteSession {
                    MacHandoffBanner(session: remote, onSwitch: onHandoffTakeover)
                        .padding(.horizontal, 36)
                }

                if let hero = seerr.trending.first(where: { $0.backdropURL != nil }) {
                    MacHeroBanner(item: hero, onSelect: { onSelect(hero) })
                        .padding(.horizontal, 36)
                }

                ForEach(Array(CineraServerClient.shared.shelves.enumerated()), id: \.offset) { _, shelf in
                    MacSeerrShelf(title: shelf.title, items: shelf.items.map(\.tvMediaItem), reasons: shelf.reasons, onSelect: onSelect)
                }
                if !seerr.trending.isEmpty {
                    MacSeerrShelf(title: "Trending Now", items: seerr.trending, onSelect: onSelect)
                }
                if !seerr.popularMovies.isEmpty {
                    MacSeerrShelf(title: "Popular Movies", items: seerr.popularMovies, onSelect: onSelect)
                }
                if !seerr.popularTV.isEmpty {
                    MacSeerrShelf(title: "Popular TV Shows", items: seerr.popularTV, onSelect: onSelect)
                }

                if seerr.trending.isEmpty && seerr.popularMovies.isEmpty {
                    VStack(spacing: 12) {
                        if let err = seerr.lastError {
                            Text(err).foregroundStyle(.secondary)
                            Button("Retry") { Task { await seerr.refreshAll() } }
                                .buttonStyle(.borderedProminent)
                        } else {
                            ProgressView()
                            Text("Loading Discover…").foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 120)
                }
            }
            .padding(.top, 28)
            .padding(.bottom, 48)
        }
        .task(id: jellyfin.accessToken) {
            await CineraServerClient.shared.refreshRecommendations(jellyfin: jellyfin)
        }
        .task {
            if seerr.trending.isEmpty {
                await seerr.refreshAll()
            }
        }
    }
}

private struct MacHeroBanner: View {
    let item: TVMediaItem
    let onSelect: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: onSelect) {
            ZStack(alignment: .bottomLeading) {
                AsyncImage(url: item.backdropURL) { phase in
                    if case .success(let img) = phase {
                        img.resizable().scaledToFill()
                    } else {
                        Rectangle().fill(macCardSurface)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 340, maxHeight: 340)
                .clipped()

                LinearGradient(
                    colors: [.clear, macObsidian.opacity(0.45), macObsidian.opacity(0.95)],
                    startPoint: .top,
                    endPoint: .bottom
                )

                LinearGradient(
                    colors: [macObsidian.opacity(0.88), macObsidian.opacity(0.22), .clear],
                    startPoint: .leading,
                    endPoint: .trailing
                )

                VStack(alignment: .leading, spacing: 10) {
                    Text("FEATURED")
                        .font(.caption.weight(.bold))
                        .tracking(2)
                        .foregroundStyle(.white.opacity(0.68))

                    Text(item.displayTitle)
                        .font(.system(size: 34, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(2)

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
                    .foregroundStyle(.white.opacity(0.82))

                    if let overview = item.overview, !overview.isEmpty {
                        Text(overview)
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.75))
                            .lineLimit(2)
                            .frame(maxWidth: 620, alignment: .leading)
                    }
                }
                .padding(32)
            }
            .frame(maxWidth: .infinity, minHeight: 340, maxHeight: 340)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(.white.opacity(isHovered ? 0.28 : 0.08), lineWidth: 1)
            )
            .scaleEffect(isHovered ? 1.008 : 1.0)
            .animation(.easeOut(duration: 0.2), value: isHovered)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

private struct MacSeerrShelf: View {
    let title: String
    let items: [TVMediaItem]
    var reasons: [String: String] = [:]
    let onSelect: (TVMediaItem) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.title3.bold())
                .foregroundStyle(.white)
                .padding(.horizontal, 36)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 20) {
                    ForEach(items, id: \.self) { item in
                        MacPosterCard(
                            imageURL: item.posterURL,
                            title: item.displayTitle,
                            subtitle: item.year,
                            reason: reasons["\(item.isTV ? "tv" : "movie")-\(item.id)"],
                            fallbackIcon: item.isTV ? "tv" : "film",
                            progress: nil,
                            onTap: { onSelect(item) }
                        )
                    }
                }
                .padding(.horizontal, 36)
                .padding(.vertical, 6)
            }
        }
    }
}

// MARK: - Library Tab

struct MacLibraryTab: View {
    @Environment(JellyfinService.self) private var jellyfin
    @Environment(TVSeerrService.self) private var seerr
    let onPlay: (JellyfinItem) -> Void
    let onPlayNow: (MacPlaybackTarget) -> Void
    let onSelect: (JellyfinItem) -> Void
    let onSelectSeerr: (TVMediaItem) -> Void
    let onHandoffTakeover: () -> Void
    @State private var libraryActionError: String?
    @State private var lastActiveDownloadCount = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                if let remote = HandoffManager.shared.remoteSession {
                    MacHandoffBanner(session: remote, onSwitch: onHandoffTakeover)
                        .padding(.horizontal, 36)
                }

                if !PlayNowService.shared.items.isEmpty {
                    downloadingShelf(items: PlayNowService.shared.items)
                }

                if !jellyfin.continueWatching.isEmpty {
                    libraryShelf(title: "Continue Watching", items: jellyfin.continueWatching, quickPlay: true)
                }

                if !seerr.watchlist.isEmpty {
                    MacSeerrShelf(title: "Watchlist", items: seerr.watchlist, onSelect: onSelectSeerr)
                }

                if !jellyfin.movies.isEmpty {
                    libraryShelf(title: "Movies", items: jellyfin.movies, quickPlay: false)
                }

                if !jellyfin.tvShows.isEmpty {
                    libraryShelf(title: "TV Shows", items: jellyfin.tvShows, quickPlay: false)
                }

                if jellyfin.movies.isEmpty && jellyfin.tvShows.isEmpty && seerr.watchlist.isEmpty && PlayNowService.shared.items.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "film.stack")
                            .font(.system(size: 42))
                            .foregroundStyle(.secondary)
                        Text("Your Library is Empty")
                            .font(.title3.bold())
                        Text("Downloaded movies & TV shows appear here automatically.")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 120)
                }
            }
            .padding(.top, 28)
            .padding(.bottom, 48)
        }
        .task {
            var tick = 0
            while !Task.isCancelled {
                if !jellyfin.isFullscreenPlaybackActive {
                    await PlayNowService.shared.refresh(jellyfin: jellyfin)
                    let currentCount = PlayNowService.shared.items.count
                    let finishedJustNow = lastActiveDownloadCount > currentCount
                    lastActiveDownloadCount = currentCount
                    if tick % 4 == 0 || finishedJustNow {
                        await jellyfin.refreshLibrary()
                        await seerr.refreshWatchlist()
                    }
                    tick += 1
                }
                try? await Task.sleep(for: .seconds(4))
            }
        }
        .libraryActionAlert(message: Binding(
            get: { libraryActionError ?? jellyfin.lastDeleteError },
            set: {
                libraryActionError = $0
                jellyfin.lastDeleteError = $0
            }
        ))
    }

    private func downloadingShelf(items: [PlayNowItem]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Downloading")
                .font(.title3.bold())
                .foregroundStyle(.white)
                .padding(.horizontal, 36)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 18) {
                    ForEach(items) { pn in
                        let title = PlayNowService.cleanDisplayTitle(pn.name)
                        let pct = min(max(pn.progress, 0), 1)
                        let saved = PlayNowService.shared.savedProgressFor(hash: pn.hash, title: title)
                        Button {
                            if pn.readyToStart, let url = PlayNowService.shared.streamURL(for: pn, jellyfin: jellyfin) {
                                let ticks = pn.durationSeconds.map { Int64($0 * 10_000_000) }
                                let synthetic = JellyfinItem(id: "playnow", name: title, type: "Movie", runTimeTicks: ticks)
                                onPlayNow(MacPlaybackTarget(
                                    item: synthetic,
                                    initialResumeSeconds: (saved?.positionSeconds ?? 0) > 15 ? saved?.positionSeconds : nil,
                                    overrideDirectHLSURL: url,
                                    playNowHash: pn.hash,
                                    isGuestPlayback: true
                                ))
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    Text(pn.readyToStart ? ((saved?.positionSeconds ?? 0) > 15 ? "RESUME NOW" : "PLAY NOW") : "DOWNLOADING")
                                        .font(.caption2.weight(.bold))
                                        .tracking(1.1)
                                        .foregroundStyle(pn.readyToStart ? .green : .blue)
                                    Spacer()
                                    Text(String(format: "%.1f%%", pct * 100))
                                        .font(.caption.monospacedDigit().weight(.semibold))
                                        .foregroundStyle(.white.opacity(0.85))
                                }

                                Text(title)
                                    .font(.headline)
                                    .foregroundStyle(.white)
                                    .lineLimit(1)

                                ProgressView(value: pct)
                                    .tint(pn.readyToStart ? .green : .blue)
                                    .animation(.easeInOut(duration: 0.35), value: pct)
                            }
                            .padding(16)
                            .frame(width: 280)
                            .background(macCardSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(.white.opacity(0.09), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(!pn.readyToStart)
                    }
                }
                .padding(.horizontal, 36)
            }
        }
    }

    private func libraryShelf(title: String, items: [JellyfinItem], quickPlay: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.title3.bold())
                .foregroundStyle(.white)
                .padding(.horizontal, 36)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 20) {
                    ForEach(items) { item in
                        MacPosterCard(
                            imageURL: jellyfin.primaryImageURL(for: item.seriesId ?? item.id, maxWidth: 440, tag: item.primaryImageTag),
                            imageCacheId: "\(item.id)-\(item.primaryImageTag ?? "pending")",
                            title: item.cleanDisplayName,
                            subtitle: item.productionYear.map(String.init),
                            fallbackIcon: item.isSeries ? "tv" : "film",
                            progress: item.hasResumePosition ? item.resumeProgress : nil,
                            onTap: {
                                if quickPlay && !item.isSeries {
                                    onPlay(item)
                                } else {
                                    onSelect(item)
                                }
                            }
                        )
                        .contextMenu {
                            let detail = jellyfin.libraryDetailItem(for: item)
                            LibraryCardActions(
                                item: item, isContinueWatching: quickPlay,
                                onPlay: { item.isSeries ? onSelect(item) : onPlay(item) },
                                onDetails: detail.map { title in { onSelect(title) } },
                                onFailure: { libraryActionError = $0 }
                            )
                        }
                    }
                }
                .padding(.horizontal, 36)
                .padding(.vertical, 6)
            }
        }
    }
}

// MARK: - Search Tab

struct MacSearchTab: View {
    @Environment(TVSeerrService.self) private var seerr
    @State private var query = ""
    let onSelect: (TVMediaItem) -> Void

    private let columns = [GridItem(.adaptive(minimum: 155, maximum: 185), spacing: 20)]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search movies & TV shows…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 16))
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(macCardSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(.white.opacity(0.1), lineWidth: 1)
            )
            .padding(.horizontal, 36)
            .padding(.top, 28)
            .padding(.bottom, 16)

            ScrollView {
                if seerr.searchResults.isEmpty {
                    Text(query.isEmpty ? "Search movies & TV shows to add to your library" : "No results found")
                        .foregroundStyle(.secondary)
                        .padding(.top, 90)
                } else {
                    LazyVGrid(columns: columns, spacing: 24) {
                        ForEach(seerr.searchResults) { item in
                            MacPosterCard(
                                imageURL: item.posterURL,
                                title: item.displayTitle,
                                subtitle: item.year,
                                fallbackIcon: item.isTV ? "tv" : "film",
                                progress: nil,
                                onTap: { onSelect(item) }
                            )
                        }
                    }
                    .padding(.horizontal, 36)
                    .padding(.vertical, 12)
                }
            }
        }
        .onChange(of: query) { _, newValue in
            Task { await seerr.search(query: newValue) }
        }
    }
}

// MARK: - Poster Card

private struct MacPosterCard: View {
    let imageURL: URL?
    var imageCacheId: String? = nil
    let title: String
    let subtitle: String?
    var reason: String? = nil
    let fallbackIcon: String
    let progress: Double?
    let onTap: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 8) {
                AsyncImage(url: imageURL) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().aspectRatio(2/3, contentMode: .fill)
                    default:
                        Rectangle()
                            .fill(macCardSurface)
                            .overlay {
                                Image(systemName: fallbackIcon)
                                    .font(.title)
                                    .foregroundStyle(.white.opacity(0.35))
                            }
                    }
                }
                .id(imageCacheId ?? imageURL?.absoluteString ?? title)
                .frame(width: 162, height: 243)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(alignment: .bottom) {
                    if let progress {
                        ProgressView(value: progress)
                            .tint(.blue)
                            .padding(8)
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(.white.opacity(isHovered ? 0.45 : 0.08), lineWidth: isHovered ? 1.5 : 1)
                )
                .scaleEffect(isHovered ? 1.035 : 1.0)
                .shadow(color: .black.opacity(isHovered ? 0.45 : 0.2), radius: isHovered ? 14 : 6, y: 4)
                .animation(.easeOut(duration: 0.16), value: isHovered)

                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .frame(width: 162, alignment: .leading)

                if let reason {
                    Text(reason)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(width: 162, alignment: .leading)
                }

                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.5))
                }
            }
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

// MARK: - Handoff Banner

private struct MacHandoffBanner: View {
    let session: HandoffSession
    let onSwitch: () -> Void

    var body: some View {
        HStack(spacing: 16) {
            Circle()
                .fill(.green)
                .frame(width: 10, height: 10)

            VStack(alignment: .leading, spacing: 2) {
                Text("Playing on \(session.deviceName)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.65))
                Text("\(session.displayTitle) · \(session.formattedPosition)")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }

            Spacer()

            Button(action: onSwitch) {
                Label("Switch Here", systemImage: "play.fill")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(macCardSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(.white.opacity(0.1), lineWidth: 1)
        )
    }
}
