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
            emptyContent(vm)

        case .error(let message):
            errorContent(message: message, vm: vm)
        }
    }

    // MARK: - Loaded

    @ViewBuilder
    private func loadedContent(_ vm: DiscoverViewModel) -> some View {
        ScrollView {
            LazyVStack(spacing: horizontalSizeClass == .regular ? 28 : 22) {
                if let onOpenDownloads {
                    LiveDownloadsBannerView(onTap: onOpenDownloads)
                }

                ForEach(vm.sliderRows) { row in
                    DiscoverSliderView(content: row, cardSize: adaptiveCardSize)
                }
            }
            .padding(.vertical)
        }
        .refreshable {
            await vm.refresh()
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
            Text("No discover sliders are enabled on your server. Ask an admin to configure them in the Seerr web UI.")
        } actions: {
            Button("Refresh") {
                Task { await vm.refresh() }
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
        .environment(store)
        .environment(DownloadMonitor())
}
