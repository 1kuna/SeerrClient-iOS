// TvShowDetailView.swift
// SeerrClient
//
// Full TV show detail screen with native iOS 26 Liquid Glass styling, live
// download progress integration, and an iPhone Duo unfolded 2-column Cinema
// layout when horizontalSizeClass == .regular.

import SwiftUI

// MARK: - TvShowDetailView

struct TvShowDetailView: View {

    // MARK: - Dependencies

    @Environment(AppState.self) private var appState
    @Environment(DownloadMonitor.self) private var downloadMonitor
    @Environment(JellyfinService.self) private var jellyfin
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    let tvId: Int
    let showTitle: String

    // MARK: - State

    @State private var submitted = false
    @State private var viewModel: TvShowDetailViewModel?

    // MARK: - Body

    var body: some View {
        Group {
            if let viewModel {
                contentForState(viewModel)
            } else {
                ProgressView()
            }
        }
        .navigationTitle(showTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let vm = viewModel, let show = vm.tvShow {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    let tmdb = show.id ?? tvId
                    let watched = HandoffManager.shared.isWatched(tmdbId: tmdb)
                    Button {
                        let matchId = jellyfin.findItem(tmdbId: tmdb, mediaType: .tv)?.id
                        Task {
                            let saved = await HandoffManager.shared.setWatched(
                                tmdbId: tmdb,
                                mediaType: "tv",
                                title: show.name ?? showTitle,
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
                        .accessibilityIdentifier("tv-detail.watchlist-button")
                    }
                }
            }
        }
        .onChange(of: PlayNowService.shared.tvQueues.contains { $0.tmdbId == tvId && $0.active }) { _, active in
            if active { submitted = false }
        }
        .onChange(of: appState.watchlistedTmdbIds) { _, ids in
            viewModel?.syncWatchlistMembership(ids.contains(tvId))
        }
        .task {
            if viewModel == nil {
                guard let client = appState.apiClient else { return }
                let repo = MediaDetailRepository(apiClient: client)
                let vm = TvShowDetailViewModel(
                    tvId: tvId,
                    repository: repo,
                    initiallyOnWatchlist: appState.watchlistedTmdbIds.contains(tvId),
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
    private func contentForState(_ vm: TvShowDetailViewModel) -> some View {
        switch vm.detailState {
        case .idle, .loading:
            loadingContent

        case .loaded(let tvShow):
            loadedContent(tvShow, vm: vm)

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
    private func loadedContent(_ tvShow: TvDetails, vm: TvShowDetailViewModel) -> some View {
        let firstYear = tvShow.firstAirDate.flatMap { $0.count >= 4 ? String($0.prefix(4)) : nil }
        let endYear: String? = {
            if tvShow.inProduction == true {
                return "Present"
            }
            return tvShow.lastAirDate.flatMap { $0.count >= 4 ? String($0.prefix(4)) : nil }
        }()
        let runtime: String? = {
            if let eps = tvShow.numberOfEpisodes, let seasons = tvShow.numberOfSeason {
                return "\(seasons) seasons, \(eps) episodes"
            }
            return nil
        }()
        let liveEntries = downloadMonitor.activeDownloads(for: tvShow.id ?? tvId, mediaType: .tv)
        let liveItems = liveEntries.map(\.item)
        let activeRequestId = tvShow.mediaInfo?.requests?.first { $0.status == 1 || $0.status == 2 }?.id

        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if horizontalSizeClass == .regular {
                    duoCinemaHeader(
                        tvShow: tvShow,
                        vm: vm,
                        firstYear: firstYear,
                        endYear: endYear,
                        runtime: runtime,
                        liveItems: liveItems,
                        liveEntries: liveEntries,
                        activeRequestId: activeRequestId
                    )
                } else {
                    MediaDetailHeroView(
                        backdropPath: tvShow.backdropPath,
                        posterPath: tvShow.posterPath,
                        mediaInfo: tvShow.mediaInfo
                    )

                    MediaMetadataView(
                        title: tvShow.name ?? showTitle,
                        tagline: tvShow.tagline,
                        overview: tvShow.overview,
                        year: firstYear,
                        endYear: endYear,
                        runtime: runtime,
                        rating: tvShow.voteAverage,
                        genres: tvShow.genres,
                        status: tvShow.status
                    )

                    RequestButtonView(
                        mediaInfo: tvShow.mediaInfo,
                        isTvShow: true,
                        showRequestSheet: Binding(
                            get: { vm.showRequestSheet },
                            set: { vm.showRequestSheet = $0 }
                        ),
                        isSubmittingDirectRequest: submitted || PlayNowService.shared.tvQueues.contains {
                            $0.tmdbId == (tvShow.id ?? tvId) && $0.active
                        },
                        activeRequestId: activeRequestId,
                        liveDownloads: liveItems,
                        liveEntries: liveEntries
                    )
                }

                CineraRatingControl(tmdbId: tvShow.id ?? tvId, mediaType: "tv", title: tvShow.name ?? showTitle)
                    .padding(.horizontal)

                // Cast
                CastCarouselView(credits: tvShow.credits)

                // Season Picker + Episodes
                if let seasons = tvShow.seasons, !seasons.isEmpty {
                    seasonSection(seasons: seasons, vm: vm)
                }

                // Recommendations
                if !vm.recommendations.isEmpty {
                    MediaHorizontalRowView(title: "Recommendations", items: vm.recommendations)
                }

                // Similar Shows
                if !vm.similar.isEmpty {
                    MediaHorizontalRowView(title: "Similar Shows", items: vm.similar)
                }

                Spacer(minLength: 40)
            }
        }
        .sheet(isPresented: Binding(
            get: { vm.showRequestSheet },
            set: { vm.showRequestSheet = $0 }
        )) {
            CreateRequestView(
                mediaType: .tv,
                mediaId: tvShow.id ?? tvId,
                tvdbId: tvShow.externalIds?.tvdbId,
                showTitle: tvShow.name ?? showTitle, posterPath: tvShow.posterPath,
                seasons: tvShow.seasons,
                mediaInfo: tvShow.mediaInfo
            ) {
                submitted = !PlayNowService.shared.tvQueues.contains { $0.tmdbId == tvId && $0.active }
                Task { await vm.retryDetails() }
            }
            .presentationDetents([.medium, .large])
        }
    }

    // MARK: - iPhone Duo Unfolded Cinema Header

    @ViewBuilder
    private func duoCinemaHeader(
        tvShow: TvDetails,
        vm: TvShowDetailViewModel,
        firstYear: String?,
        endYear: String?,
        runtime: String?,
        liveItems: [DownloadingItem],
        liveEntries: [ActiveDownloadEntry],
        activeRequestId: Int?
    ) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            ZStack(alignment: .topTrailing) {
                AsyncImage(url: TMDBImageURL.backdrop(path: tvShow.backdropPath, size: .w780)) { phase in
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

                StatusBadgeView(statusCode: tvShow.mediaInfo?.status)
                    .padding(14)
            }
            .padding(.horizontal)

            HStack(alignment: .top, spacing: 20) {
                VStack(spacing: 14) {
                    AsyncImage(url: TMDBImageURL.poster(path: tvShow.posterPath, size: .w342)) { phase in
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
                        mediaInfo: tvShow.mediaInfo,
                        isTvShow: true,
                        showRequestSheet: Binding(
                            get: { vm.showRequestSheet },
                            set: { vm.showRequestSheet = $0 }
                        ),
                        isSubmittingDirectRequest: submitted || PlayNowService.shared.tvQueues.contains {
                            $0.tmdbId == (tvShow.id ?? tvId) && $0.active
                        },
                        activeRequestId: activeRequestId,
                        liveDownloads: liveItems,
                        liveEntries: liveEntries
                    )
                    .frame(width: 220)
                }

                MediaMetadataView(
                    title: tvShow.name ?? showTitle,
                    tagline: tvShow.tagline,
                    overview: tvShow.overview,
                    year: firstYear,
                    endYear: endYear,
                    runtime: runtime,
                    rating: tvShow.voteAverage,
                    genres: tvShow.genres,
                    status: tvShow.status
                )
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal)
        }
    }

    // MARK: - Season Section

    @ViewBuilder
    private func seasonSection(seasons: [Season], vm: TvShowDetailViewModel) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Season")
                    .font(.title3.bold())

                Spacer()

                Picker("Season", selection: Binding(
                    get: { vm.selectedSeasonNumber },
                    set: { vm.selectedSeasonNumber = $0 }
                )) {
                    ForEach(seasons, id: \.seasonNumber) { season in
                        Text(season.name ?? "Season \(season.seasonNumber ?? 0)")
                            .tag(season.seasonNumber ?? 0)
                    }
                }
                .pickerStyle(.menu)
            }
            .padding(.horizontal)

            if let loadedSeason = vm.season {
                EpisodeListView(
                    season: loadedSeason,
                    loadState: vm.seasonState,
                    tmdbId: tvId,
                    tvdbId: vm.tvShow?.externalIds?.tvdbId,
                    showTitle: vm.tvShow?.name ?? showTitle
                )
            } else {
                switch vm.seasonState {
                case .loading:
                    ProgressView("Loading episodes...")
                        .frame(maxWidth: .infinity)
                        .padding()
                case .error(let message):
                    VStack(spacing: 8) {
                        Text(message)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Button("Retry") {
                            Task { await vm.retrySeason() }
                        }
                        .liquidGlassSecondaryButton()
                    }
                    .frame(maxWidth: .infinity)
                    .padding()
                default:
                    EmptyView()
                }
            }
        }
    }

    // MARK: - Error

    @ViewBuilder
    private func errorContent(message: String, vm: TvShowDetailViewModel) -> some View {
        ContentUnavailableView {
            Label("Failed to Load", systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
        } actions: {
            Button("Try Again") {
                Task { await vm.retryDetails() }
            }
            .liquidGlassProminentButton()
        }
    }
}
