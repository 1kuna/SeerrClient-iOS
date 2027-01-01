import SwiftUI

// MARK: - Discover Tab

struct TVDiscoverTab: View {
    @Environment(JellyfinService.self) private var jellyfin
    @Environment(TVSeerrService.self) private var seerr
    @State private var showSignIn = false
    @State private var isSigningIn = false
    let onPlay: (JellyfinItem) -> Void
    let onSelect: (TVMediaItem) -> Void
    let onHandoffTakeover: () -> Void

    var body: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 36) {
                    let featured = Array(seerr.trending.filter { $0.backdropURL != nil }.prefix(5))
                    if !featured.isEmpty {
                        TVDiscoverHeroBanner(items: featured, onPlay: onPlay, onSelect: onSelect)
                            .focusSection()
                    }
                    if let remote = HandoffManager.shared.remoteSession {
                        TVHandoffBanner(session: remote, onSwitch: onHandoffTakeover)
                            .padding(.horizontal, tvMargin)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .focusSection()
                    }
                    ForEach(Array(CineraServerClient.shared.shelves.enumerated()), id: \.offset) { _, shelf in
                        TVSeerrShelf(title: shelf.title, items: shelf.items.map(\.tvMediaItem), onSelect: onSelect)
                    }
                    if !seerr.trending.isEmpty {
                        TVSeerrShelf(title: "Trending Now", items: seerr.trending, onSelect: onSelect)
                    }
                    if !seerr.popularMovies.isEmpty {
                        TVSeerrShelf(title: "Popular Movies", items: seerr.popularMovies, onSelect: onSelect)
                    }
                    if !seerr.popularTV.isEmpty {
                        TVSeerrShelf(title: "Popular TV Shows", items: seerr.popularTV, onSelect: onSelect)
                    }
                    if seerr.trending.isEmpty && seerr.popularMovies.isEmpty {
                        VStack(spacing: 18) {
                            if let err = seerr.lastError {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.largeTitle)
                                    .foregroundStyle(.orange)
                                Text(err)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                                HStack(spacing: 20) {
                                    if !seerr.isConnected {
                                        Button("Sign In") {
                                            showSignIn = true
                                        }
                                        .buttonStyle(.borderedProminent)
                                    }
                                    Button("Retry") {
                                        Task { await seerr.refreshAll() }
                                    }
                                }
                            } else {
                                ProgressView()
                                Text("Loading Discover…").foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 120)
                    }
                }
                .padding(.bottom, 48)
            }
            .ignoresSafeArea(edges: [.top, .horizontal])
            .scrollClipDisabled()
            .background(tvObsidianBackground.ignoresSafeArea())
        .sheet(isPresented: $showSignIn) {
            TVSignInView(isSigningIn: $isSigningIn)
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

extension View {
    @ViewBuilder
    func cinemaAction() -> some View {
        if #available(tvOS 26, *) { buttonStyle(.glassProminent) }
        else { buttonStyle(.borderedProminent) }
    }

    @ViewBuilder
    func cinemaControl() -> some View {
        if #available(tvOS 26, *) { buttonStyle(.glass) }
        else { buttonStyle(.bordered) }
    }
}

struct TVHeroArtwork: View {
    let item: TVMediaItem
    var body: some View {
        tvObsidianBackground
            .overlay {
                AsyncImage(url: item.backdropURL ?? item.posterURL,
                           transaction: Transaction(animation: .easeInOut(duration: 0.5))) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() }
                }
            }
            .clipped()
            // Shade only the lower-left text area, leaving the rest of the artwork clean.
            .overlay(LinearGradient(stops: [
                .init(color: tvObsidianBackground.opacity(0.8), location: 0),
                .init(color: tvObsidianBackground.opacity(0.5), location: 0.3),
                .init(color: .clear, location: 0.65)
            ], startPoint: .leading, endPoint: .trailing))
            .overlay(LinearGradient(stops: [
                .init(color: .clear, location: 0.4),
                .init(color: tvObsidianBackground.opacity(0.35), location: 0.65),
                .init(color: tvObsidianBackground.opacity(0.85), location: 0.88),
                .init(color: tvObsidianBackground, location: 1)
            ], startPoint: .top, endPoint: .bottom))
    }
}

private struct TVDiscoverHeroBanner: View {
    @Environment(JellyfinService.self) private var jellyfin
    let items: [TVMediaItem]
    let onPlay: (JellyfinItem) -> Void
    let onSelect: (TVMediaItem) -> Void
    @State private var index = 0
    @State private var firstEpisode: JellyfinItem?

    var body: some View {
        let item = items[index % items.count]
        let match = (item.isTV ? jellyfin.tvShows : jellyfin.movies).first { $0.tmdbId == item.id }
        let playable = item.isTV ? (firstEpisode?.seriesId == match?.id ? firstEpisode : nil) : match
        VStack(alignment: .leading, spacing: 14) {
            Text([item.year, item.isTV ? "TV Show" : "Movie", item.voteAverage.map { String(format: "★ %.1f", $0) }]
                .compactMap { $0 }.joined(separator: " · "))
                .font(.callout.weight(.semibold)).foregroundStyle(.white.opacity(0.75))
            Text(item.displayTitle)
                .font(.system(size: 76, weight: .bold)).lineLimit(2).minimumScaleFactor(0.7)
                .frame(maxWidth: 1100, alignment: .leading)
            if let overview = item.overview {
                Text(overview).font(.callout).foregroundStyle(.white.opacity(0.85)).lineLimit(3).frame(maxWidth: 860, alignment: .leading)
            }
            HStack(spacing: 26) {
                Button {
                    if let playable { onPlay(playable) } else { onSelect(item) }
                } label: {
                    Label(playable == nil ? "View Details" : "Play", systemImage: playable == nil ? "info.circle" : "play.fill")
                }.cinemaAction()
                if items.count > 1 {
                    Button { index = (index + 1) % items.count } label: {
                        HStack(spacing: 10) {
                            ForEach(items.indices, id: \.self) { i in
                                Image(systemName: "circle.fill").font(.system(size: 11))
                                    .opacity(i == index % items.count ? 1 : 0.4)
                            }
                        }
                    }.cinemaControl().accessibilityLabel("Next featured title")
                }
            }.padding(.top, 12)
        }
        .padding(.horizontal, tvMargin).padding(.bottom, 36)
        .frame(maxWidth: .infinity, minHeight: 880, alignment: .bottomLeading)
        .background(TVHeroArtwork(item: item))
        .task(id: match?.id) {
            firstEpisode = nil
            if let match, match.isSeries {
                let episodes = try? await jellyfin.fetchEpisodes(seriesId: match.id)
                if !Task.isCancelled { firstEpisode = episodes?.first { $0.parentIndexNumber == 1 && $0.indexNumber == 1 } }
            }
        }
    }
}

/// A titled row of cards. Its focus section lets Left from the first card open the sidebar.
struct TVShelf<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.headline.bold())
                .padding(.horizontal, tvMargin)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 40) { content }
                    .padding(.horizontal, tvMargin)
                    .padding(.vertical, 28)
            }
            .scrollClipDisabled()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
    }
}

struct TVSeerrShelf: View {
    let title: String
    let items: [TVMediaItem]
    let onSelect: (TVMediaItem) -> Void

    var body: some View {
        TVShelf(title: title) {
            ForEach(items, id: \.self) { item in
                TVPosterCard(item: item) { onSelect(item) }
            }
        }
    }
}

struct TVPosterCard: View {
    let item: TVMediaItem
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            Button(action: action) {
                AsyncImage(url: item.posterURL) { phase in
                    if let image = phase.image {
                        image.resizable().aspectRatio(2/3, contentMode: .fill)
                    } else {
                        Rectangle().fill(.white.opacity(0.08))
                            .overlay {
                                Image(systemName: item.isTV ? "tv" : "film")
                                    .font(.largeTitle).foregroundStyle(.white.opacity(0.4))
                            }
                    }
                }
                .frame(width: 240, height: 360)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .buttonStyle(.card)
            .buttonBorderShape(.roundedRectangle(radius: 18))
            .accessibilityLabel(item.displayTitle)

            TVCardTitle(item.displayTitle, width: 240)
        }
    }
}

struct TVCardTitle: View {
    let title: String
    let width: CGFloat
    init(_ title: String, width: CGFloat) { self.title = title; self.width = width }

    var body: some View {
        Text(title)
            .font(.caption.weight(.medium))
            .foregroundStyle(.white.opacity(0.8))
            .lineLimit(1)
            .frame(width: width, alignment: .leading)
            .accessibilityHidden(true)
    }
}

/// Takes focus so Left can still open the sidebar when a tab has nothing else to focus.
struct TVEmptyState: View {
    let title: String
    let systemImage: String
    let message: String

    var body: some View {
        ContentUnavailableView(title, systemImage: systemImage, description: Text(message))
            .frame(maxWidth: .infinity, minHeight: 760)
            .focusable()
    }
}

// MARK: - Library Tab

struct TVLibraryTab: View {
    @Environment(JellyfinService.self) private var jellyfin
    @Environment(TVSeerrService.self) private var seerr
    let onPlay: (JellyfinItem) -> Void
    let onSelect: (JellyfinItem) -> Void
    let onSelectSeerr: (TVMediaItem) -> Void
    let onHandoffTakeover: () -> Void

    @State private var libraryActionError: String?
    @State private var lastActiveDownloadCount = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 36) {
                if let remote = HandoffManager.shared.remoteSession {
                    TVHandoffBanner(session: remote, onSwitch: onHandoffTakeover)
                        .padding(.horizontal, tvMargin)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .focusSection()
                }
                let groups = seerr.groupedDownloads
                if !groups.isEmpty {
                    TVShelf(title: "Downloading") {
                        ForEach(groups) { DownloadPoster(group: $0).frame(width: 240) }
                    }
                }
                if !jellyfin.continueWatching.isEmpty {
                    libraryShelf(title: "Continue Watching", items: jellyfin.continueWatching, quickPlay: true)
                }
                if !seerr.watchlist.isEmpty {
                    TVSeerrShelf(title: "Watchlist", items: seerr.watchlist, onSelect: onSelectSeerr)
                }
                if !jellyfin.movies.isEmpty {
                    libraryShelf(title: "Movies", items: jellyfin.movies, quickPlay: false)
                }
                if !jellyfin.tvShows.isEmpty {
                    libraryShelf(title: "TV Shows", items: jellyfin.tvShows, quickPlay: false)
                }
                if jellyfin.movies.isEmpty && jellyfin.tvShows.isEmpty && seerr.watchlist.isEmpty && groups.isEmpty {
                    TVEmptyState(title: "Your Library Is Empty", systemImage: "play.rectangle.on.rectangle",
                                 message: "Downloaded movies and TV shows appear here automatically.")
                }
            }
            .padding(.vertical, 48)
        }
        .ignoresSafeArea(edges: .horizontal)
        .scrollClipDisabled()
        .background(tvObsidianBackground.ignoresSafeArea())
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
                        await seerr.refreshDownloadsOnly()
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

    private func libraryShelf(title: String, items: [JellyfinItem], quickPlay: Bool) -> some View {
        TVShelf(title: title) {
            ForEach(items) { item in
                VStack(alignment: .leading, spacing: 26) {
                    Button {
                        if quickPlay && !item.isSeries {
                            onPlay(item)
                        } else {
                            onSelect(item)
                        }
                    } label: {
                        AsyncImage(url: quickPlay ? jellyfin.backdropImageURL(for: item.seriesId ?? item.id) : jellyfin.primaryImageURL(for: item.seriesId ?? item.id, maxWidth: 480, tag: item.primaryImageTag)) { phase in
                            switch phase {
                            case .success(let image):
                                image.resizable().scaledToFill()
                            default:
                                Rectangle()
                                    .fill(Color.white.opacity(0.08))
                                    .overlay {
                                        Image(systemName: item.isSeries ? "tv" : "film")
                                            .font(.largeTitle)
                                            .foregroundStyle(.white.opacity(0.4))
                                    }
                            }
                        }
                        .id("\(item.id)-\(item.primaryImageTag ?? "pending")")
                        .frame(width: quickPlay ? 500 : 240, height: quickPlay ? 281 : 360)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(alignment: .bottom) {
                            if item.hasResumePosition {
                                ProgressView(value: item.resumeProgress)
                                    .tint(.white)
                                    .padding(16)
                            }
                        }
                    }
                    .accessibilityLabel(item.cleanDisplayName)
                    .buttonStyle(.card)
                    .buttonBorderShape(.roundedRectangle(radius: 18))
                    .contextMenu {
                        let detail = jellyfin.libraryDetailItem(for: item)
                        LibraryCardActions(
                            item: item, isContinueWatching: quickPlay,
                            onPlay: { item.isSeries ? onSelect(item) : onPlay(item) },
                            onDetails: detail.map { title in { onSelect(title) } },
                            onFailure: { libraryActionError = $0 }
                        )
                    }

                    TVCardTitle(item.cleanDisplayName, width: quickPlay ? 500 : 240)
                }
            }
        }
    }
}

// MARK: - Search Tab

struct TVSearchTab: View {
    @Environment(TVSeerrService.self) private var seerr
    @State private var query = ""
    @State private var searching = false
    let onSelect: (TVMediaItem) -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                if seerr.searchResults.isEmpty && searching {
                    ProgressView().padding(.top, 100)
                } else if seerr.searchResults.isEmpty {
                    Text(query.isEmpty ? "Search movies & TV shows to request" : "No results found")
                        .foregroundStyle(.secondary)
                        .padding(.top, 100)
                } else {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(240), spacing: 64), count: 6), spacing: 56) {
                        ForEach(seerr.searchResults) { item in
                            TVPosterCard(item: item) { onSelect(item) }
                        }
                    }
                    .padding(.horizontal, tvMargin).padding(.vertical, 48)
                }
            }
            .ignoresSafeArea(edges: .horizontal)
            .scrollClipDisabled()
            .background(tvObsidianBackground.ignoresSafeArea())
            .searchable(text: $query, prompt: "Movies, TV shows…")
            .task(id: query) {
                // Typing cancels the previous search, so older results can't replace newer ones.
                searching = !query.isEmpty
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                await seerr.search(query: query)
                if !Task.isCancelled { searching = false }
            }
        }
    }
}

// MARK: - Live Handoff Banner (Apple TV)

private struct TVHandoffBanner: View {
    let session: HandoffSession
    let onSwitch: () -> Void

    var body: some View {
        Button(action: onSwitch) {
            HStack(spacing: 24) {
                Circle()
                    .fill(.green)
                    .frame(width: 14, height: 14)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Playing on \(session.deviceName)")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text("\(session.displayTitle) · \(session.formattedPosition)")
                        .font(.title3.bold())
                        .lineLimit(1)
                }

                Spacer()

                Label("Switch to TV", systemImage: "play.fill")
                    .font(.headline)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 12)
                    .background(.blue, in: Capsule())
            }
            .padding(.horizontal, 32)
            .padding(.vertical, 22)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}
