// ContentView.swift
// SeerrClient
//
// Root view that switches between server setup, login, and the adaptive main
// interface. Built for fluid iPhone Duo folding/unfolding (5.4" outer screen
// <-> 7.6" inner display) using sidebar-adaptable TabView and preserved state.

import SwiftUI

// MARK: - ContentView

struct ContentView: View {

    // MARK: - Dependencies

    @Environment(AppState.self) private var appState
    @Environment(ServerStore.self) private var serverStore
    @Environment(DownloadMonitor.self) private var downloadMonitor
    @Environment(JellyfinService.self) private var jellyfinService
    @Environment(QBittorrentService.self) private var qbitService
    @Environment(SharePlayManager.self) private var sharePlayManager

    // MARK: - Launch Phase & Preserved Navigation State

    @State private var isInLaunchPhase = true
    @State private var selectedTab: AppTab = .discover
    @State private var handoffPlayback: (
        item: JellyfinItem,
        resumeSeconds: Double,
        hotURL: URL?,
        syncLeaderDeviceId: String?,
        syncLeaderDeviceName: String?
    )?
    @State private var activeUtilitySheet: UtilitySheet?

    private enum UtilitySheet: String, Identifiable {
        case watchlist, downloads, settings
        var id: String { rawValue }
    }

    private enum AppTab: Hashable {
        case discover, library, search
    }

    // MARK: - Body

    var body: some View {
        Group {
            if appState.showServerSetup {
                ServerListView()
            } else if appState.showLogin, let server = appState.activeServer {
                LoginView(
                    server: server,
                    appState: appState,
                    serverStore: serverStore
                )
            } else if appState.showMainInterface {
                adaptiveMainInterface
            } else {
                loadingView
            }
        }
        .animation(.easeInOut(duration: 0.25), value: appState.showServerSetup)
        .animation(.easeInOut(duration: 0.25), value: appState.showMainInterface)
        .overlay {
            if isInLaunchPhase {
                LaunchAnimationView()
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.45), value: isInLaunchPhase)
        .fullScreenCover(item: Binding(
            get: { sharePlayManager.activePlaybackRequest },
            set: { newValue in
                if newValue == nil {
                    sharePlayManager.leaveActiveSession()
                }
            }
        )) { request in
            let isGuest = !jellyfinService.isConnected
            let item = JellyfinItem(
                id: request.activity.itemId,
                name: request.activity.title,
                type: "Movie",
                mediaSources: [JellyfinMediaSource(id: request.activity.mediaSourceId, container: nil, size: nil, bitrate: nil, mediaStreams: nil)]
            )
            JellyfinPlayerSheet(
                item: item,
                jellyfin: jellyfinService,
                groupSession: request.session,
                overrideBaseURL: isGuest ? request.activity.remoteJellyfinURL : nil,
                overrideToken: isGuest ? request.activity.streamToken : nil,
                overrideUserId: isGuest ? request.activity.userId : nil,
                isGuestPlayback: isGuest
            )
        }
        .task {
            guard isInLaunchPhase else { return }
            try? await Task.sleep(for: .seconds(2.5))
            isInLaunchPhase = false
        }
        .onChange(of: appState.activeServer?.id) { _, newValue in
            guard newValue != nil else { return }
            selectedTab = .discover
            downloadMonitor.reset()
        }
        .onChange(of: appState.showMainInterface) { _, isAuthenticated in
            if isAuthenticated {
                let seerrURL = appState.activeServer?.baseURL
                jellyfinService.prefillServerURLIfNeeded(fromSeerrBaseURL: seerrURL)
                qbitService.prefillIfNeeded(fromSeerrBaseURL: seerrURL)
                downloadMonitor.attach(appState: appState)
                Task {
                    await downloadMonitor.refreshNow()
                    if jellyfinService.isConnected {
                        await jellyfinService.refreshLibrary()
                        await HandoffManager.shared.refreshWatchedHistory(jellyfin: jellyfinService)
                    }
                }
            } else {
                downloadMonitor.reset()
            }
        }
    }

    // MARK: - Main Interface

    /// Uses iOS 26 Liquid Glass floating adaptive tab chrome (`.sidebarAdaptable`
    /// + `.tabBarMinimizeBehavior(.onScrollDown)`) so the tab bar stays compact
    /// on the 5.4" outer screen and adapts smoothly on the 7.6" unfolded iPhone Duo
    /// inner display while preserving navigation stacks across transitions.
    @ViewBuilder
    private var adaptiveMainInterface: some View {
        ZStack(alignment: .bottom) {
            standardMainInterface
                .liquidGlassAdaptiveTabChrome()

            if let remote = HandoffManager.shared.remoteSession {
                HStack(spacing: 8) {
                    Circle()
                        .fill(.green)
                        .frame(width: 7, height: 7)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(remote.displayTitle)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text("\(remote.deviceName) · \(remote.formattedPosition)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    Button {
                        let item = JellyfinItem(
                            id: remote.itemId,
                            name: remote.title,
                            type: "Movie",
                            seriesName: remote.seriesName,
                            mediaSources: remote.mediaSourceId.map {
                                [JellyfinMediaSource(id: $0, container: nil, size: nil, bitrate: nil, mediaStreams: nil)]
                            }
                        )
                        handoffPlayback = (item, remote.positionSeconds, nil, remote.deviceId, remote.deviceName)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.caption2.weight(.semibold))
                            Text("Sync")
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(.white.opacity(0.14), in: Capsule())
                        .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.plain)

                    Button {
                        Task {
                            let reuse = remote.streamURL != nil
                            if let claimed = await HandoffManager.shared.takeover(jellyfin: jellyfinService, reuseStream: reuse) {
                                let item = JellyfinItem(
                                    id: claimed.itemId,
                                    name: claimed.title,
                                    type: "Movie",
                                    seriesName: claimed.seriesName,
                                    mediaSources: claimed.mediaSourceId.map {
                                        [JellyfinMediaSource(id: $0, container: nil, size: nil, bitrate: nil, mediaStreams: nil)]
                                    }
                                )
                                handoffPlayback = (item, claimed.positionSeconds, claimed.hotStreamURL(for: jellyfinService), nil, nil)
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "play.fill")
                                .font(.caption2)
                            Text("Switch")
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .background(.blue, in: Capsule())
                        .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.leading, 12)
                .padding(.trailing, 8)
                .padding(.vertical, 8)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().stroke(.white.opacity(0.16), lineWidth: 1))
                .shadow(color: .black.opacity(0.38), radius: 14, y: 6)
                .padding(.horizontal, 12)
                .padding(.bottom, 14)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.28), value: HandoffManager.shared.remoteSession?.id)
        .task(id: jellyfinService.isConnected) {
            guard jellyfinService.isConnected else { return }
            while !Task.isCancelled {
                if !jellyfinService.isFullscreenPlaybackActive {
                    await HandoffManager.shared.refresh(jellyfin: jellyfinService)
                    if let remote = HandoffManager.shared.remoteSession {
                        jellyfinService.prewarmPlayback(
                            itemId: remote.itemId,
                            mediaSourceId: remote.mediaSourceId ?? remote.itemId
                        )
                    }
                }
                try? await Task.sleep(for: .seconds(3.5))
            }
        }
        .fullScreenCover(isPresented: Binding(
            get: { handoffPlayback != nil },
            set: { if !$0 { handoffPlayback = nil } }
        )) {
            if let hp = handoffPlayback {
                JellyfinPlayerSheet(
                    item: hp.item,
                    jellyfin: jellyfinService,
                    initialResumeSeconds: hp.resumeSeconds,
                    overrideHotStreamURL: hp.hotURL,
                    syncLeaderDeviceId: hp.syncLeaderDeviceId,
                    syncLeaderDeviceName: hp.syncLeaderDeviceName
                )
            }
        }
    }

    @ViewBuilder
    private var standardMainInterface: some View {
        let supportsWatchlistRead = appState.activeServerCapabilities?.supportsWatchlistRead ?? true

        TabView(selection: $selectedTab) {
            NavigationStack {
                DiscoverView(onOpenDownloads: { activeUtilitySheet = .downloads })
                    .toolbar { topUtilityToolbar(showWatchlist: supportsWatchlistRead) }
                    .navigationDestination(for: MovieNavDestination.self) { dest in
                        MovieDetailView(movieId: dest.id, movieTitle: dest.title)
                    }
                    .navigationDestination(for: TvNavDestination.self) { dest in
                        TvShowDetailView(tvId: dest.id, showTitle: dest.title)
                    }
                    .navigationDestination(for: CollectionNavDestination.self) { dest in
                        CollectionDetailView(collectionId: dest.id, collectionName: dest.name)
                    }
                    .navigationDestination(for: RequestNavDestination.self) { dest in
                        RequestDetailView(requestID: dest.requestID)
                    }
            }
            .tabItem { Label("Discover", systemImage: "film.stack") }
            .tag(AppTab.discover)

            NavigationStack {
                LibraryView()
                    .toolbar { topUtilityToolbar(showWatchlist: supportsWatchlistRead) }
            }
            .tabItem { Label("Library", systemImage: "play.rectangle.on.rectangle.fill") }
            .tag(AppTab.library)

            NavigationStack {
                SearchView()
                    .toolbar { topUtilityToolbar(showWatchlist: supportsWatchlistRead) }
                    .navigationDestination(for: MovieNavDestination.self) { dest in
                        MovieDetailView(movieId: dest.id, movieTitle: dest.title)
                    }
                    .navigationDestination(for: TvNavDestination.self) { dest in
                        TvShowDetailView(tvId: dest.id, showTitle: dest.title)
                    }
                    .navigationDestination(for: CollectionNavDestination.self) { dest in
                        CollectionDetailView(collectionId: dest.id, collectionName: dest.name)
                    }
                    .navigationDestination(for: RequestNavDestination.self) { dest in
                        RequestDetailView(requestID: dest.requestID)
                    }
            }
            .tabItem { Label("Search", systemImage: "magnifyingglass") }
            .tag(AppTab.search)
        }
        .sheet(item: $activeUtilitySheet) { sheet in
            NavigationStack {
                Group {
                    switch sheet {
                    case .watchlist:
                        WatchlistView()
                    case .downloads:
                        DownloadsView()
                    case .settings:
                        ProfileView()
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { activeUtilitySheet = nil }
                    }
                }
                .navigationDestination(for: MovieNavDestination.self) { dest in
                    MovieDetailView(movieId: dest.id, movieTitle: dest.title)
                }
                .navigationDestination(for: TvNavDestination.self) { dest in
                    TvShowDetailView(tvId: dest.id, showTitle: dest.title)
                }
                .navigationDestination(for: CollectionNavDestination.self) { dest in
                    CollectionDetailView(collectionId: dest.id, collectionName: dest.name)
                }
                .navigationDestination(for: RequestNavDestination.self) { dest in
                    RequestDetailView(requestID: dest.requestID)
                }
            }
        }
    }

    @ToolbarContentBuilder
    private func topUtilityToolbar(showWatchlist: Bool) -> some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if showWatchlist {
                Button {
                    activeUtilitySheet = .watchlist
                } label: {
                    Image(systemName: "bookmark")
                }
                .accessibilityLabel("Watchlist")
            }

            Button {
                activeUtilitySheet = .downloads
            } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: downloadMonitor.activeCount > 0 ? "arrow.down.circle.fill" : "arrow.down.circle")
                        .foregroundStyle(downloadMonitor.activeCount > 0 ? .blue : .primary)
                    if downloadMonitor.activeCount > 0 {
                        Circle()
                            .fill(.blue)
                            .frame(width: 8, height: 8)
                            .offset(x: 3, y: -2)
                    }
                }
            }
            .accessibilityLabel("Downloads")

            Button {
                activeUtilitySheet = .settings
            } label: {
                Image(systemName: "gearshape")
            }
            .accessibilityLabel("Settings")
        }
    }

    @ViewBuilder
    private var loadingView: some View {
        LaunchAnimationView()
    }
}

// MARK: - Preview

#Preview("No Server") {
    let store = ServerStore()
    let state = AppState(serverStore: store)
    ContentView()
        .environment(state)
        .environment(store)
        .environment(DownloadMonitor())
        .environment(RequestPreferencesStore.shared)
        .environment(JellyfinService.shared)
        .environment(QBittorrentService.shared)
        .environment(NetworkRouteManager.shared)
        .environment(SharePlayManager.shared)
}
