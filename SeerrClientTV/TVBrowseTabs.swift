import SwiftUI

// MARK: - Discover Tab

struct TVDiscoverTab: View {
    @Environment(JellyfinService.self) private var jellyfin
    @Environment(TVSeerrService.self) private var seerr
    @State private var showSignIn = false
    @State private var isSigningIn = false
    let onSelect: (TVMediaItem) -> Void
    let onHandoffTakeover: () -> Void

    var body: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 36) {
                    if let remote = HandoffManager.shared.remoteSession {
                        TVHandoffBanner(session: remote, onSwitch: onHandoffTakeover)
                            .padding(.horizontal, 80)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .focusSection()
                    }
                    if let hero = seerr.trending.first(where: { $0.backdropURL != nil }) {
                        TVDiscoverHeroBanner(item: hero, onSelect: { onSelect(hero) })
                            .padding(.horizontal, 80)
                            .focusSection()
                    }
                    ForEach(Array(CineraServerClient.shared.shelves.enumerated()), id: \.offset) { _, shelf in
                        TVSeerrShelf(title: shelf.title, items: shelf.items.map(\.tvMediaItem), reasons: shelf.reasons, onSelect: onSelect)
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
                .padding(.vertical, 48)
            }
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

private struct TVDiscoverHeroBanner: View {
    let item: TVMediaItem
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            ZStack(alignment: .bottomLeading) {
                AsyncImage(url: item.backdropURL) { phase in
                    if case .success(let img) = phase {
                        img.resizable().scaledToFill()
                    } else {
                        Rectangle().fill(.quaternary)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 440, maxHeight: 440)
                .clipped()

                LinearGradient(
                    colors: [.clear, .black.opacity(0.45), .black.opacity(0.92)],
                    startPoint: .top,
                    endPoint: .bottom
                )

                LinearGradient(
                    colors: [.black.opacity(0.85), .black.opacity(0.2), .clear],
                    startPoint: .leading,
                    endPoint: .trailing
                )

                VStack(alignment: .leading, spacing: 12) {
                    Text("FEATURED")
                        .font(.caption.weight(.bold))
                        .tracking(2)
                        .foregroundStyle(.white.opacity(0.72))

                    Text(item.displayTitle)
                        .font(.largeTitle.bold())
                        .foregroundStyle(.white)
                        .lineLimit(2)

                    HStack(spacing: 12) {
                        if let year = item.year {
                            Text(year)
                        }
                        Text(item.isTV ? "TV Show" : "Movie")
                        if let rating = item.voteAverage, rating > 0 {
                            Text(String(format: "★ %.1f", rating))
                        }
                    }
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.82))

                    if let overview = item.overview, !overview.isEmpty {
                        Text(overview)
                            .font(.callout)
                            .foregroundStyle(.white.opacity(0.76))
                            .lineLimit(2)
                            .frame(maxWidth: 760, alignment: .leading)
                    }
                }
                .padding(44)
            }
            .frame(maxWidth: .infinity, minHeight: 440, maxHeight: 440)
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
        .buttonStyle(.card)
        .buttonBorderShape(.roundedRectangle(radius: 24))
    }
}

private struct TVSeerrShelf: View {
    let title: String
    let items: [TVMediaItem]
    var reasons: [String: String] = [:]
    let onSelect: (TVMediaItem) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.title2.bold())
                .padding(.horizontal, 80)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 48) {
                    ForEach(items, id: \.self) { item in
                        VStack(alignment: .leading, spacing: 14) {
                            Button {
                                onSelect(item)
                            } label: {
                                AsyncImage(url: item.posterURL) { phase in
                                    switch phase {
                                    case .success(let image):
                                        image.resizable().aspectRatio(2/3, contentMode: .fill)
                                    default:
                                        Rectangle()
                                            .fill(.gray.opacity(0.25))
                                            .overlay {
                                                Image(systemName: item.isTV ? "tv" : "film")
                                                    .font(.largeTitle)
                                            }
                                    }
                                }
                                .frame(width: 240, height: 360)
                                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                            }
                            .buttonStyle(.card)
                            .buttonBorderShape(.roundedRectangle(radius: 18))

                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.displayTitle)
                                    .font(.headline)
                                    .lineLimit(1)

                                if let reason = reasons["\(item.isTV ? "tv" : "movie")-\(item.id)"] {
                                    Text(reason)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            .frame(width: 240, alignment: .leading)
                        }
                    }
                }
                .padding(.horizontal, 80)
                .padding(.vertical, 36)
            }
            .scrollClipDisabled()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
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
    @State private var playNowTarget: (title: String, url: URL, hash: String, durationSeconds: Double?, resumeSeconds: Double?)?
    @State private var libraryActionError: String?
    @State private var lastActiveDownloadCount = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 36) {
                if let remote = HandoffManager.shared.remoteSession {
                    TVHandoffBanner(session: remote, onSwitch: onHandoffTakeover)
                        .padding(.horizontal, 80)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .focusSection()
                }
                if !PlayNowService.shared.items.isEmpty {
                    downloadingShelf(items: PlayNowService.shared.items)
                }
                if !jellyfin.continueWatching.isEmpty {
                    libraryShelf(title: "Continue Watching", items: jellyfin.continueWatching, quickPlay: true)
                }
                if !seerr.watchlist.isEmpty {
                    watchlistShelf(items: seerr.watchlist)
                }
                if !jellyfin.movies.isEmpty {
                    libraryShelf(title: "Movies", items: jellyfin.movies, quickPlay: false)
                }
                if !jellyfin.tvShows.isEmpty {
                    libraryShelf(title: "TV Shows", items: jellyfin.tvShows, quickPlay: false)
                }
                if jellyfin.movies.isEmpty && jellyfin.tvShows.isEmpty && seerr.watchlist.isEmpty && PlayNowService.shared.items.isEmpty {
                    VStack(spacing: 18) {
                        Image(systemName: "film.stack")
                            .font(.system(size: 56))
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
            .padding(.vertical, 48)
        }
        .scrollClipDisabled()
        .background(tvObsidianBackground.ignoresSafeArea())
        .fullScreenCover(isPresented: Binding(
            get: { playNowTarget != nil },
            set: { if !$0 { playNowTarget = nil } }
        )) {
            if let target = playNowTarget {
                let ticks = target.durationSeconds.map { Int64($0 * 10_000_000) }
                let synthetic = JellyfinItem(id: "playnow", name: target.title, type: "Movie", runTimeTicks: ticks)
                JellyfinPlayerSheet(
                    item: synthetic,
                    jellyfin: jellyfin,
                    overrideDirectHLSURL: target.url,
                    initialResumeSeconds: target.resumeSeconds,
                    playNowHash: target.hash,
                    isGuestPlayback: true
                )
            }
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

    @ViewBuilder
    private func downloadingShelf(items: [PlayNowItem]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Downloading")
                .font(.title2.bold())
                .padding(.horizontal, 80)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 36) {
                    ForEach(items) { pn in
                        let title = PlayNowService.cleanDisplayTitle(pn.name)
                        let pct = min(max(pn.progress, 0), 1)
                        let saved = PlayNowService.shared.savedProgressFor(hash: pn.hash, title: title)
                        Button {
                            if pn.readyToStart, let url = PlayNowService.shared.streamURL(for: pn, jellyfin: jellyfin) {
                                playNowTarget = (
                                    title: title,
                                    url: url,
                                    hash: pn.hash,
                                    durationSeconds: pn.durationSeconds,
                                    resumeSeconds: (saved?.positionSeconds ?? 0) > 15 ? saved?.positionSeconds : nil
                                )
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 14) {
                                HStack {
                                    Text(pn.readyToStart ? ((saved?.positionSeconds ?? 0) > 15 ? "RESUME NOW" : "PLAY NOW") : "DOWNLOADING")
                                        .font(.caption.weight(.bold))
                                        .tracking(1.2)
                                        .foregroundStyle(pn.readyToStart ? .green : .blue)
                                    Spacer()
                                    Text(String(format: "%.1f%%", pct * 100))
                                        .font(.callout.monospacedDigit().weight(.semibold))
                                        .foregroundStyle(.white.opacity(0.85))
                                }

                                Text(title)
                                    .font(.headline)
                                    .foregroundStyle(.white)
                                    .lineLimit(2)
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                Spacer()

                                ProgressView(value: pct)
                                    .tint(pn.readyToStart ? .green : .blue)
                                    .animation(.easeInOut(duration: 0.35), value: pct)
                            }
                            .padding(24)
                            .frame(width: 420, height: 180)
                            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        }
                        .buttonStyle(.card)
                        .buttonBorderShape(.roundedRectangle(radius: 20))
                        .disabled(!pn.readyToStart)
                    }
                }
                .padding(.horizontal, 80)
                .padding(.vertical, 28)
            }
            .scrollClipDisabled()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
    }

    @ViewBuilder
    private func watchlistShelf(items: [TVMediaItem]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Watchlist")
                .font(.title2.bold())
                .padding(.horizontal, 80)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 48) {
                    ForEach(items) { item in
                        VStack(alignment: .leading, spacing: 14) {
                            Button {
                                onSelectSeerr(item)
                            } label: {
                                AsyncImage(url: item.posterURL) { phase in
                                    switch phase {
                                    case .success(let image):
                                        image.resizable().aspectRatio(2/3, contentMode: .fill)
                                    default:
                                        Rectangle()
                                            .fill(.gray.opacity(0.25))
                                            .overlay {
                                                Image(systemName: item.isTV ? "tv" : "film")
                                                    .font(.largeTitle)
                                            }
                                    }
                                }
                                .frame(width: 240, height: 360)
                                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                            }
                            .buttonStyle(.card)
                            .buttonBorderShape(.roundedRectangle(radius: 18))

                            Text(item.displayTitle)
                                .font(.headline)
                                .lineLimit(1)
                                .frame(width: 240, alignment: .leading)
                        }
                    }
                }
                .padding(.horizontal, 80)
                .padding(.vertical, 36)
            }
            .scrollClipDisabled()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
    }

    @ViewBuilder
    private func libraryShelf(title: String, items: [JellyfinItem], quickPlay: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.title2.bold())
                .padding(.horizontal, 80)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 48) {
                    ForEach(items) { item in
                        VStack(alignment: .leading, spacing: 14) {
                            Button {
                                if quickPlay && !item.isSeries {
                                    onPlay(item)
                                } else {
                                    onSelect(item)
                                }
                            } label: {
                                AsyncImage(url: jellyfin.primaryImageURL(for: item.seriesId ?? item.id, maxWidth: 480, tag: item.primaryImageTag)) { phase in
                                    switch phase {
                                    case .success(let image):
                                        image.resizable().aspectRatio(2/3, contentMode: .fill)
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
                                .frame(width: 240, height: 360)
                                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                                .overlay(alignment: .bottom) {
                                    if item.hasResumePosition {
                                        ProgressView(value: item.resumeProgress)
                                            .tint(.blue)
                                            .padding(12)
                                    }
                                }
                            }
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

                            Text(item.cleanDisplayName)
                                .font(.headline)
                                .lineLimit(1)
                                .frame(width: 240, alignment: .leading)
                        }
                    }
                }
                .padding(.horizontal, 80)
                .padding(.vertical, 36)
            }
            .scrollClipDisabled()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
    }
}

// MARK: - Search Tab

struct TVSearchTab: View {
    @Environment(TVSeerrService.self) private var seerr
    @State private var query = ""
    let onSelect: (TVMediaItem) -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                if seerr.searchResults.isEmpty {
                    Text(query.isEmpty ? "Search movies & TV shows to request" : "No results found")
                        .foregroundStyle(.secondary)
                        .padding(.top, 100)
                } else {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 36), count: 5), spacing: 44) {
                        ForEach(seerr.searchResults) { item in
                            VStack(alignment: .leading, spacing: 10) {
                                Button {
                                    onSelect(item)
                                } label: {
                                    AsyncImage(url: item.posterURL) { phase in
                                        switch phase {
                                        case .success(let image):
                                            image.resizable().aspectRatio(2/3, contentMode: .fill)
                                        default:
                                            Rectangle().fill(.gray.opacity(0.25))
                                        }
                                    }
                                    .frame(width: 220, height: 330)
                                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                }
                                .buttonStyle(.card)
                                .buttonBorderShape(.roundedRectangle(radius: 16))

                                Text(item.displayTitle)
                                    .font(.headline)
                                    .lineLimit(1)
                                    .frame(width: 220, alignment: .leading)
                            }
                        }
                    }
                    .padding(80)
                }
            }
            .scrollClipDisabled()
            .background(tvObsidianBackground.ignoresSafeArea())
            .searchable(text: $query, prompt: "Movies, TV shows…")
            .onChange(of: query) { _, newValue in
                Task { await seerr.search(query: newValue) }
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
