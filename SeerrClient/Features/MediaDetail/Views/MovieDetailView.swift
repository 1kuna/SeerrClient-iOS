// MovieDetailView.swift
// SeerrClient
//
// Full movie detail screen with native iOS 26 Liquid Glass styling, live
// download progress integration, and an iPhone Duo unfolded 2-column Cinema
// layout when horizontalSizeClass == .regular.

import SwiftUI

// MARK: - MovieDetailView

struct MovieDetailView: View {

    // MARK: - Dependencies

    @Environment(AppState.self) private var appState
    @Environment(DownloadMonitor.self) private var downloadMonitor
    @Environment(JellyfinService.self) private var jellyfin
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    let movieId: Int
    let movieTitle: String

    // MARK: - State

    @State private var viewModel: MovieDetailViewModel?
    @State private var playingJellyfinItem: JellyfinItem?
    @State private var isSubmittingDirect = false
    @State private var directError: String?

    // MARK: - Body

    var body: some View {
        Group {
            if let viewModel {
                contentForState(viewModel)
            } else {
                ProgressView()
            }
        }
        .navigationTitle(movieTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let vm = viewModel, let movie = vm.movie {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    let tmdb = movie.id ?? movieId
                    let watched = HandoffManager.shared.isWatched(tmdbId: tmdb)
                    Button {
                        let matchId = jellyfin.findItem(tmdbId: tmdb, mediaType: .movie)?.id
                        Task {
                            let saved = await HandoffManager.shared.setWatched(
                                tmdbId: tmdb,
                                mediaType: "movie",
                                title: movie.title ?? movieTitle,
                                watched: !watched,
                                itemId: matchId,
                                jellyfin: jellyfin
                            )
                            if saved && !watched { vm.removeWatchedFromWatchlist() }
                        }
                    } label: {
                        Image(systemName: watched ? "checkmark.circle.fill" : "checkmark.circle")
                            .foregroundStyle(watched ? Color(red: 0.90, green: 0.72, blue: 0.36) : .primary)
                    }
                    .accessibilityLabel(watched ? "Mark as Unwatched" : "Mark as Watched")

                    if vm.allowsWatchlistMutations {
                        Button {
                            vm.toggleWatchlist()
                        } label: {
                            if vm.isTogglingWatchlist {
                                ProgressView()
                                    .scaleEffect(0.8)
                            } else {
                                Image(systemName: vm.isOnWatchlist ? "bookmark.fill" : "bookmark")
                                    .symbolRenderingMode(.hierarchical)
                            }
                        }
                        .accessibilityLabel(vm.isOnWatchlist ? "Remove from Watchlist" : "Add to Watchlist")
                        .accessibilityIdentifier("movieDetail.watchlistButton")
                    }
                }
            }
        }
        .onChange(of: appState.watchlistedTmdbIds) { _, ids in
            viewModel?.syncWatchlistMembership(ids.contains(movieId))
        }
        .task {
            if viewModel == nil {
                guard let client = appState.apiClient else { return }
                let repo = MediaDetailRepository(apiClient: client)
                let vm = MovieDetailViewModel(
                    movieId: movieId,
                    repository: repo,
                    initiallyOnWatchlist: appState.watchlistedTmdbIds.contains(movieId),
                    allowsWatchlistMutations: appState.activeServerCapabilities?.supportsWatchlistWrite ?? false
                )
                vm.onWatchlistChanged = { [weak appState] tmdbId, isNowOnWatchlist in
                    appState?.recordWatchlistMembershipChange(
                        tmdbId: tmdbId,
                        isOnWatchlist: isNowOnWatchlist
                    )
                }
                viewModel = vm
            }
            await viewModel?.loadDetails()
        }
    }

    // MARK: - State Content

    @ViewBuilder
    private func contentForState(_ vm: MovieDetailViewModel) -> some View {
        switch vm.loadState {
        case .idle, .loading:
            loadingContent

        case .loaded(let movie):
            loadedContent(movie, vm: vm)

        case .error(let message):
            errorContent(message: message, vm: vm)
        }
    }

    // MARK: - Loading

    @ViewBuilder
    private var loadingContent: some View {
        ScrollView {
            VStack(spacing: 0) {
                Rectangle()
                    .fill(Color(.systemGray5))
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .overlay { ShimmerView() }

                VStack(alignment: .leading, spacing: 12) {
                    ForEach(0..<3, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Color(.systemGray5))
                            .frame(height: 14)
                    }
                }
                .padding()
            }
        }
    }

    // MARK: - Loaded

    @ViewBuilder
    private func loadedContent(_ movie: MovieDetails, vm: MovieDetailViewModel) -> some View {
        let liveEntries = downloadMonitor.activeDownloads(for: movie.id ?? movieId, mediaType: .movie)
        let liveItems = liveEntries.map(\.item)
        let activeRequestId = movie.mediaInfo?.requests?.first { $0.status == 1 || $0.status == 2 }?.id

        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if horizontalSizeClass == .regular {
                    // iPhone Duo unfolded (7.6" inner display) 2-column Cinema Layout
                    duoCinemaHeader(movie: movie, vm: vm, liveItems: liveItems, liveEntries: liveEntries, activeRequestId: activeRequestId)
                } else {
                    // Compact 5.4" outer display layout
                    MediaDetailHeroView(
                        backdropPath: movie.backdropPath,
                        posterPath: movie.posterPath,
                        mediaInfo: movie.mediaInfo
                    )

                    MediaMetadataView(
                        title: movie.title ?? movieTitle,
                        tagline: movie.tagline,
                        overview: movie.overview,
                        year: movie.releaseDate.flatMap { $0.count >= 4 ? String($0.prefix(4)) : nil },
                        endYear: nil,
                        runtime: movie.runtime.flatMap { "\($0) min" },
                        rating: movie.voteAverage,
                        genres: movie.genres,
                        status: movie.status
                    )

                    RequestButtonView(
                        mediaInfo: movie.mediaInfo,
                        showRequestSheet: Binding(
                            get: { vm.showRequestSheet },
                            set: { vm.showRequestSheet = $0 }
                        ),
                        onDirectRequest: {
                            Task { await submitDirectMovieRequest(movie: movie, vm: vm) }
                        },
                        isSubmittingDirectRequest: isSubmittingDirect,
                        activeRequestId: activeRequestId,
                        liveDownloads: liveItems,
                        liveEntries: liveEntries
                    )

                    if let directError {
                        Text(directError)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .padding(.horizontal)
                    }

                    if let playable = jellyfin.findItem(tmdbId: movie.id ?? movieId, mediaType: .movie) {
                        Button {
                            playingJellyfinItem = playable
                        } label: {
                            Label(
                                playable.hasResumePosition ? "Resume in Player" : "Watch Now",
                                systemImage: "play.fill"
                            )
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                        }
                        .liquidGlassProminentButton(tint: .green)
                        .padding(.horizontal)
                    }
                }

                CineraRatingControl(tmdbId: movie.id ?? movieId, mediaType: "movie", title: movie.title ?? movieTitle)
                    .padding(.horizontal)

                // Cast
                CastCarouselView(credits: movie.credits)

                // Collection entry point
                if let collection = movie.collection,
                   let collectionId = collection.id,
                   let collectionName = collection.name {
                    NavigationLink(value: CollectionNavDestination(id: collectionId, name: collectionName)) {
                        HStack {
                            Image(systemName: "rectangle.stack.fill")
                                .foregroundStyle(.tint)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Part of a Collection")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(collectionName)
                                    .font(.subheadline.weight(.semibold))
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(16)
                        .liquidGlassCard(cornerRadius: 18, interactive: true)
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal)
                }

                // Recommendations
                if !vm.recommendations.isEmpty {
                    MediaHorizontalRowView(title: "Recommendations", items: vm.recommendations)
                }

                // Similar Movies
                if !vm.similar.isEmpty {
                    MediaHorizontalRowView(title: "Similar Movies", items: vm.similar)
                }

                Spacer(minLength: 40)
            }
        }
        .sheet(isPresented: Binding(
            get: { vm.showRequestSheet },
            set: { vm.showRequestSheet = $0 }
        )) {
            CreateRequestView(
                mediaType: .movie,
                mediaId: movie.id ?? movieId
            ) {
                Task { await vm.retry() }
            }
            .presentationDetents([.medium, .large])
        }
        .fullScreenCover(item: $playingJellyfinItem) { item in
            JellyfinPlayerSheet(item: item, jellyfin: jellyfin)
        }
    }

    // MARK: - iPhone Duo Unfolded Cinema Header

    @ViewBuilder
    private func duoCinemaHeader(
        movie: MovieDetails,
        vm: MovieDetailViewModel,
        liveItems: [DownloadingItem],
        liveEntries: [ActiveDownloadEntry],
        activeRequestId: Int?
    ) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            ZStack(alignment: .topTrailing) {
                AsyncImage(url: TMDBImageURL.backdrop(path: movie.backdropPath, size: .w780)) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().aspectRatio(contentMode: .fill)
                    default:
                        Color(.systemGray5)
                    }
                }
                .frame(height: 240)
                .frame(maxWidth: .infinity)
                .clipped()
                .overlay(alignment: .bottom) {
                    LinearGradient(
                        colors: [.clear, Color(.systemBackground).opacity(0.85), Color(.systemBackground)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 110)
                }
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))

                StatusBadgeView(statusCode: movie.mediaInfo?.status)
                    .padding(14)
            }
            .padding(.horizontal)

            HStack(alignment: .top, spacing: 20) {
                VStack(spacing: 14) {
                    AsyncImage(url: TMDBImageURL.poster(path: movie.posterPath, size: .w342)) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().aspectRatio(2.0 / 3.0, contentMode: .fit)
                        default:
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(Color(.systemGray5))
                                .aspectRatio(2.0 / 3.0, contentMode: .fit)
                        }
                    }
                    .frame(width: 190)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .shadow(color: .black.opacity(0.28), radius: 12, y: 6)

                    RequestButtonView(
                        mediaInfo: movie.mediaInfo,
                        showRequestSheet: Binding(
                            get: { vm.showRequestSheet },
                            set: { vm.showRequestSheet = $0 }
                        ),
                        onDirectRequest: {
                            Task { await submitDirectMovieRequest(movie: movie, vm: vm) }
                        },
                        isSubmittingDirectRequest: isSubmittingDirect,
                        activeRequestId: activeRequestId,
                        liveDownloads: liveItems,
                        liveEntries: liveEntries
                    )
                    .frame(width: 220)
                }

                MediaMetadataView(
                    title: movie.title ?? movieTitle,
                    tagline: movie.tagline,
                    overview: movie.overview,
                    year: movie.releaseDate.flatMap { $0.count >= 4 ? String($0.prefix(4)) : nil },
                    endYear: nil,
                    runtime: movie.runtime.flatMap { "\($0) min" },
                    rating: movie.voteAverage,
                    genres: movie.genres,
                    status: movie.status
                )
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal)
        }
    }

    // MARK: - One-Tap Direct Movie Download

    private func submitDirectMovieRequest(movie: MovieDetails, vm: MovieDetailViewModel) async {
        guard !isSubmittingDirect, let client = appState.apiClient else { return }
        isSubmittingDirect = true
        directError = nil
        defer { isSubmittingDirect = false }
        let repo = RequestRepository(apiClient: client)
        let preset = RequestPreferencesStore.shared.defaultPreset
        var resolvedProfileId: Int? = nil
        if let profiles = try? await repo.fetchRadarrProfiles() {
            resolvedProfileId = preset.matchingProfile(in: profiles)?.id
        }
        let body = MediaRequestBody(
            mediaType: .movie,
            mediaId: movie.id ?? movieId,
            tvdbId: nil,
            seasons: nil,
            seasonsAll: nil,
            is4k: false,
            serverId: nil,
            profileId: resolvedProfileId,
            rootFolder: nil,
            languageProfileId: nil,
            userId: nil
        )
        do {
            _ = try await repo.createRequest(body: body)
            Task { await downloadMonitor.refreshNow() }
            downloadMonitor.burstPollAfterRequest()
            await vm.retry()
        } catch {
            directError = error.localizedDescription
        }
    }

    // MARK: - Error

    @ViewBuilder
    private func errorContent(message: String, vm: MovieDetailViewModel) -> some View {
        ContentUnavailableView {
            Label("Failed to Load", systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
        } actions: {
            Button("Try Again") {
                Task { await vm.retry() }
            }
            .liquidGlassProminentButton()
        }
    }
}
