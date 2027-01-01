// DiscoverView.swift
// SeerrClient
//
// Primary Discover screen with floating Liquid Glass live downloads banner and
// adaptive card sizing for iPhone Duo (5.4" outer <-> 7.6" unfolded inner).

import SwiftUI

// MARK: - DiscoverView

struct DiscoverView: View {

    // MARK: - Dependencies

    @Environment(AppState.self) private var appState
    @Environment(JellyfinService.self) private var jellyfin
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var onOpenDownloads: (() -> Void)? = nil

    // MARK: - State

    @State private var viewModel: DiscoverViewModel?

    private var adaptiveCardSize: MediaCardSize {
        horizontalSizeClass == .regular ? .large : .medium
    }

    // MARK: - Body

    var body: some View {
        Group {
            if let viewModel {
                contentForState(viewModel)
            } else {
                loadingContent
            }
        }
        .navigationTitle("Discover")
        .task(id: jellyfin.accessToken) {
            await CineraServerClient.shared.refreshRecommendations(jellyfin: jellyfin)
        }
        .task {
            if viewModel == nil {
                guard let client = appState.apiClient else { return }
                let repo = DiscoverRepository(apiClient: client)
                viewModel = DiscoverViewModel(repository: repo)
            }
            guard let vm = viewModel else { return }
            if vm.loadState == .loading {
                await vm.retry()
            } else {
                await vm.loadDiscover()
            }
        }
    }

    // MARK: - State-Driven Content

    @ViewBuilder
    private func contentForState(_ vm: DiscoverViewModel) -> some View {
        switch vm.loadState {
        case .idle, .loading:
            loadingContent

        case .loaded:
            loadedContent(vm)

        case .empty:
            if CineraServerClient.shared.shelves.isEmpty {
                emptyContent(vm)
            } else {
                loadedContent(vm)
            }

        case .error(let message):
            if CineraServerClient.shared.shelves.isEmpty {
                errorContent(message: message, vm: vm)
            } else {
                loadedContent(vm)
            }
        }
    }

    // MARK: - Loaded

    @ViewBuilder
    private func loadedContent(_ vm: DiscoverViewModel) -> some View {
        ScrollView {
            LazyVStack(spacing: horizontalSizeClass == .regular ? 28 : 22) {
                if let hero = vm.sliderRows.lazy.flatMap({ $0.items }).first(where: { $0.backdropPath != nil && ($0.isMovie || $0.isTv) }) {
                    featured(hero)
                }
                if let onOpenDownloads {
                    LiveDownloadsBannerView(onTap: onOpenDownloads)
                }

                ForEach(Array(CineraServerClient.shared.shelves.enumerated()), id: \.offset) { _, shelf in
                    DiscoverSliderView(
                        title: shelf.title, items: shelf.items.map(\.discoverItem),
                        cardSize: adaptiveCardSize
                    )
                }

                ForEach(vm.sliderRows) { row in
                    DiscoverSliderView(content: row, cardSize: adaptiveCardSize)
                }

                if case .error(let message) = vm.loadState {
                    errorContent(message: message, vm: vm)
                }
            }
            .padding(.bottom)
        }
        .refreshable {
            async let recommendations: Void = CineraServerClient.shared.refreshRecommendations(jellyfin: jellyfin)
            await vm.refresh()
            await recommendations
        }
    }

    private func featured(_ item: DiscoverMediaItem) -> some View {
        Color.black.frame(height: horizontalSizeClass == .regular ? 480 : 390)
            .overlay {
                AsyncImage(url: TMDBImageURL.backdrop(path: item.backdropPath, size: .w780)) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() }
                }
            }
            .clipped()
            .overlay(LinearGradient(colors: [.clear, .black.opacity(0.28), .black.opacity(0.95)], startPoint: .top, endPoint: .bottom))
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 10) {
                    Text([item.year, item.isMovie ? "Movie" : "TV Show"].compactMap { $0 }.joined(separator: " · "))
                        .font(.subheadline.weight(.medium))
                    Text(item.displayTitle).font(.largeTitle.bold()).lineLimit(2).minimumScaleFactor(0.75)
                    if item.isMovie {
                        NavigationLink("View Details", value: MovieNavDestination(id: item.effectiveTmdbId, title: item.displayTitle))
                            .liquidGlassSecondaryButton()
                    } else {
                        NavigationLink("View Details", value: TvNavDestination(id: item.effectiveTmdbId, title: item.displayTitle))
                            .liquidGlassSecondaryButton()
                    }
                }.foregroundStyle(.white).padding(22)
            }
    }

    // MARK: - Loading (Skeleton)

    @ViewBuilder
    private var loadingContent: some View {
        ScrollView {
            LazyVStack(spacing: 24) {
                ForEach(0..<4, id: \.self) { _ in
                    SkeletonSliderView(cardSize: adaptiveCardSize)
                }
            }
            .padding(.vertical)
        }
        .scrollDisabled(true)
    }

    // MARK: - Empty

    @ViewBuilder
    private func emptyContent(_ vm: DiscoverViewModel) -> some View {
        ContentUnavailableView {
            Label("No Discover Content", systemImage: "film.stack")
        } description: {
            Text("No discover rows are enabled on your server yet.")
        } actions: {
            Button("Refresh") {
                Task {
                    async let recommendations: Void = CineraServerClient.shared.refreshRecommendations(jellyfin: jellyfin)
                    await vm.refresh()
                    await recommendations
                }
            }
            .liquidGlassSecondaryButton()
            .disabled(vm.isRefreshing)
        }
    }

    // MARK: - Error

    @ViewBuilder
    private func errorContent(message: String, vm: DiscoverViewModel) -> some View {
        ContentUnavailableView {
            Label("Something Went Wrong", systemImage: "exclamationmark.triangle")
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

// MARK: - Previews

#Preview("Loading") {
    let store = ServerStore()
    let state = AppState(serverStore: store)
    DiscoverView()
        .environment(state)
        .environment(JellyfinService.shared)
        .environment(store)
        .environment(DownloadMonitor())
}
