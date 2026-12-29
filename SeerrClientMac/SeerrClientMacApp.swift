// SeerrClientMacApp.swift
// SeerrClientMac
//
// Native macOS Cinera app: NavigationSplitView sidebar, deep obsidian cinema UI,
// Discover, Library (with live Downloading shelf), Downloads, Search, Settings,
// full-bleed Apple TV+ detail views, Handoff, SharePlay, and native AVPlayerView.

import AVFoundation
import AVKit
import AppKit
import GroupActivities
import SwiftUI

private let macObsidian = Color(red: 0.03, green: 0.04, blue: 0.06)
private let macCardSurface = Color.white.opacity(0.06)

@main
struct SeerrClientMacApp: App {
    @State private var seerr = TVSeerrService.shared
    @State private var jellyfin = JellyfinService.shared
    @State private var routeManager = NetworkRouteManager.shared
    @State private var sharePlay = SharePlayManager.shared

    var body: some Scene {
        WindowGroup("Cinera") {
            MacRootView()
                .environment(seerr)
                .environment(jellyfin)
                .environment(routeManager)
                .environment(sharePlay)
                .frame(minWidth: 960, minHeight: 620)
                .preferredColorScheme(.dark)
                .onAppear {
                    sharePlay.startListening()
                    routeManager.attach(jellyfin: jellyfin)
                    Task {
                        _ = await routeManager.resolveBestRoute()
                        await seerr.checkExistingSession()
                        if jellyfin.isConnected {
                            await jellyfin.refreshLibrary()
                        }
                    }
                }
        }
        .defaultSize(width: 1320, height: 840)
        .windowStyle(.hiddenTitleBar)
    }
}

// MARK: - Navigation Destination

private enum MacSidebarTab: String, CaseIterable, Identifiable {
    case discover = "Discover"
    case library = "Library"
    case downloads = "Downloads"
    case search = "Search"
    case settings = "Settings"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .discover: return "film.stack"
        case .library: return "play.rectangle.on.rectangle.fill"
        case .downloads: return "arrow.down.circle"
        case .search: return "magnifyingglass"
        case .settings: return "gearshape"
        }
    }
}

// MARK: - Playback Target

private struct MacPlaybackTarget: Identifiable {
    let id = UUID()
    let item: JellyfinItem
    var initialResumeSeconds: Double? = nil
    var overrideHotStreamURL: URL? = nil
    var overrideDirectHLSURL: URL? = nil
    var playNowHash: String? = nil
    var groupSession: GroupSession<WatchTogetherActivity>? = nil
    var overrideBaseURL: String? = nil
    var overrideToken: String? = nil
    var overrideUserId: String? = nil
    var isGuestPlayback: Bool = false
}

// MARK: - MacRootView

private struct MacRootView: View {
    @Environment(TVSeerrService.self) private var seerr
    @Environment(JellyfinService.self) private var jellyfin
    @Environment(NetworkRouteManager.self) private var routeManager
    @Environment(SharePlayManager.self) private var sharePlay

    @State private var selectedTab: MacSidebarTab? = .library
    @State private var selectedSeerrItem: TVMediaItem?
    @State private var selectedLibraryItem: JellyfinItem?
    @State private var activePlayback: MacPlaybackTarget?
    @State private var isSigningIn = false
    @State private var showPlayerTopBar = true
    @State private var playerHoverTask: Task<Void, Never>?
    @State private var mouseMonitor: Any?

    private var activeDownloadCount: Int {
        max(PlayNowService.shared.items.count, seerr.activeDownloads.count)
    }

    var body: some View {
        ZStack {
            macObsidian.ignoresSafeArea()

            if (seerr.isConnected || jellyfin.isConnected) && !isSigningIn {
                NavigationSplitView {
                    sidebar
                } detail: {
                    ZStack {
                        macObsidian.ignoresSafeArea()
                        detailContent
                    }
                }
                .navigationSplitViewStyle(.balanced)
            } else {
                MacSignInView(isSigningIn: $isSigningIn)
            }

            // Full-window Apple TV+ Seerr Detail View
            if let item = selectedSeerrItem, activePlayback == nil {
                MacSeerrDetailView(
                    item: item,
                    onClose: { selectedSeerrItem = nil },
                    onPlay: { playable in
                        selectedSeerrItem = nil
                        activePlayback = MacPlaybackTarget(item: playable)
                    }
                )
                .transition(.opacity)
                .zIndex(20)
            }

            // Full-window Apple TV+ Library Detail View
            if let item = selectedLibraryItem, activePlayback == nil {
                MacLibraryDetailView(
                    item: item,
                    onClose: { selectedLibraryItem = nil },
                    onPlay: { playable in
                        selectedLibraryItem = nil
                        activePlayback = MacPlaybackTarget(item: playable)
                    }
                )
                .transition(.opacity)
                .zIndex(21)
            }

            // Full-window Native AVPlayerView Overlay
            if let target = activePlayback {
                ZStack(alignment: .topLeading) {
                    JellyfinPlayerSheet(
                        item: target.item,
                        jellyfin: jellyfin,
                        groupSession: target.groupSession,
                        overrideBaseURL: target.overrideBaseURL,
                        overrideToken: target.overrideToken,
                        overrideUserId: target.overrideUserId,
                        overrideDirectHLSURL: target.overrideDirectHLSURL,
                        initialResumeSeconds: target.initialResumeSeconds,
                        overrideHotStreamURL: target.overrideHotStreamURL,
                        playNowHash: target.playNowHash,
                        isGuestPlayback: target.isGuestPlayback,
                        onClose: { activePlayback = nil }
                    )

                    HStack(spacing: 12) {
                        Button {
                            activePlayback = nil
                        } label: {
                            Label("Back", systemImage: "chevron.left")
                                .font(.system(size: 13, weight: .semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(.ultraThinMaterial, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .keyboardShortcut(.escape, modifiers: [])

                        Text(target.item.cleanDisplayName)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.9))
                            .shadow(color: .black.opacity(0.8), radius: 4, y: 1)
                    }
                    .padding(.top, 44)
                    .padding(.leading, 22)
                    .opacity(showPlayerTopBar ? 1 : 0)
                    .allowsHitTesting(showPlayerTopBar)
                    .animation(.easeInOut(duration: 0.25), value: showPlayerTopBar)
                }
                .onAppear {
                    revealPlayerTopBar()
                    if mouseMonitor == nil {
                        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { event in
                            Task { @MainActor in
                                revealPlayerTopBar()
                            }
                            return event
                        }
                    }
                }
                .onDisappear {
                    playerHoverTask?.cancel()
                    playerHoverTask = nil
                    if let monitor = mouseMonitor {
                        NSEvent.removeMonitor(monitor)
                        mouseMonitor = nil
                    }
                }
                .transition(.opacity)
                .zIndex(30)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: selectedSeerrItem != nil)
        .animation(.easeInOut(duration: 0.2), value: selectedLibraryItem != nil)
        .animation(.easeInOut(duration: 0.2), value: activePlayback != nil)
        .task(id: jellyfin.isConnected) {
            guard jellyfin.isConnected else { return }
            while !Task.isCancelled {
                if !jellyfin.isFullscreenPlaybackActive {
                    await HandoffManager.shared.refresh(jellyfin: jellyfin)
                    if let remote = HandoffManager.shared.remoteSession {
                        jellyfin.prewarmPlayback(
                            itemId: remote.itemId,
                            mediaSourceId: remote.mediaSourceId ?? remote.itemId
                        )
                    }
                }
                try? await Task.sleep(for: .seconds(3.5))
            }
        }
        .onChange(of: sharePlay.activePlaybackRequest?.id) { _, _ in
            guard let req = sharePlay.activePlaybackRequest else { return }
            let isGuest = !jellyfin.isConnected
            let item = JellyfinItem(
                id: req.activity.itemId,
                name: req.activity.title,
                type: "Movie",
                mediaSources: [JellyfinMediaSource(id: req.activity.mediaSourceId, container: nil, size: nil, bitrate: nil, mediaStreams: nil)]
            )
            activePlayback = MacPlaybackTarget(
                item: item,
                groupSession: req.session,
                overrideBaseURL: isGuest ? req.activity.remoteJellyfinURL : nil,
                overrideToken: isGuest ? req.activity.streamToken : nil,
                overrideUserId: isGuest ? req.activity.userId : nil,
                isGuestPlayback: isGuest
            )
        }
    }

    private var sidebar: some View {
        List(MacSidebarTab.allCases, selection: $selectedTab) { tab in
            HStack {
                Label(tab.rawValue, systemImage: tab.icon)
                    .font(.system(size: 14, weight: .medium))
                Spacer()
                if tab == .downloads && activeDownloadCount > 0 {
                    Text("\(activeDownloadCount)")
                        .font(.caption2.bold().monospacedDigit())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(.blue, in: Capsule())
                        .foregroundStyle(.white)
                }
            }
            .padding(.vertical, 4)
            .tag(tab)
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 190, ideal: 215, max: 250)
        .safeAreaInset(edge: .top) {
            HStack(spacing: 10) {
                Image(systemName: "film.stack.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.blue)
                Text("Cinera")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(.white)
                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 8)
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        switch selectedTab ?? .library {
        case .discover:
            MacDiscoverTab(
                onSelect: { selectedSeerrItem = $0 },
                onHandoffTakeover: { Task { await claimHandoff() } }
            )
        case .library:
            MacLibraryTab(
                onPlay: { activePlayback = MacPlaybackTarget(item: $0) },
                onPlayNow: { target in activePlayback = target },
                onSelect: { selectedLibraryItem = $0 },
                onSelectSeerr: { selectedSeerrItem = $0 },
                onHandoffTakeover: { Task { await claimHandoff() } }
            )
        case .downloads:
            MacDownloadsTab(onPlayNow: { target in activePlayback = target })
        case .search:
            MacSearchTab(onSelect: { selectedSeerrItem = $0 })
        case .settings:
            MacSettingsTab()
        }
    }

    private func revealPlayerTopBar() {
        showPlayerTopBar = true
        playerHoverTask?.cancel()
        playerHoverTask = Task {
            try? await Task.sleep(for: .seconds(3.0))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                showPlayerTopBar = false
            }
        }
    }

    private func claimHandoff() async {
        let reuse = HandoffManager.shared.remoteSession?.streamURL != nil
        guard let claimed = await HandoffManager.shared.takeover(jellyfin: jellyfin, reuseStream: reuse) else { return }
        let item = JellyfinItem(
            id: claimed.itemId,
            name: claimed.title,
            type: "Movie",
            seriesName: claimed.seriesName,
            mediaSources: claimed.mediaSourceId.map {
                [JellyfinMediaSource(id: $0, container: nil, size: nil, bitrate: nil, mediaStreams: nil)]
            }
        )
        activePlayback = MacPlaybackTarget(
            item: item,
            initialResumeSeconds: claimed.positionSeconds,
            overrideHotStreamURL: claimed.hotStreamURL(for: jellyfin)
        )
    }
}

// MARK: - Sign-In View

private struct MacSignInView: View {
    @Environment(TVSeerrService.self) private var seerr
    @Environment(JellyfinService.self) private var jellyfin
    @Environment(NetworkRouteManager.self) private var routeManager
    @Binding var isSigningIn: Bool

    @State private var seerrURL = "http://192.168.0.64:5055"
    @State private var jellyfinURL = "http://192.168.0.64:8096"
    @State private var username = "kuna"
    @State private var password = ""
    @State private var showServerOptions = false
    @State private var isConnecting = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: "film.stack.fill")
                .font(.system(size: 52))
                .foregroundStyle(.blue)

            VStack(spacing: 8) {
                Text("Sign in to Cinera")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(.white)
                Text("One login unlocks your library, discovery, downloads, and seamless device handoff.")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.65))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }

            VStack(spacing: 12) {
                TextField("Username", text: $username)
                    .textFieldStyle(.roundedBorder)
                SecureField("Password", text: $password)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        if !username.isEmpty && !password.isEmpty {
                            Task { await signIn() }
                        }
                    }

                if showServerOptions {
                    TextField("Catalog Server", text: $seerrURL)
                        .textFieldStyle(.roundedBorder)
                    TextField("Media Server", text: $jellyfinURL)
                        .textFieldStyle(.roundedBorder)
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                Button {
                    Task { await signIn() }
                } label: {
                    if isConnecting {
                        ProgressView().controlSize(.small)
                            .frame(maxWidth: .infinity)
                    } else {
                        Text("Sign In")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(isConnecting || username.isEmpty || password.isEmpty)

                Button(showServerOptions ? "Hide Server Options" : "Server Options") {
                    showServerOptions.toggle()
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.55))
                .padding(.top, 4)
            }
            .frame(maxWidth: 340)
        }
        .padding(48)
    }

    private func signIn() async {
        isConnecting = true
        isSigningIn = true
        errorMessage = nil
        defer {
            isConnecting = false
            isSigningIn = false
        }
        do {
            let trimmedSeerr = seerrURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedJellyfin = jellyfinURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedSeerr != "http://192.168.0.64:5055" || trimmedJellyfin != "http://192.168.0.64:8096" {
                routeManager.autoSwitchEnabled = false
                routeManager.localSeerrURL = trimmedSeerr
                routeManager.localJellyfinURL = trimmedJellyfin
            }
            try await jellyfin.signIn(url: trimmedJellyfin, username: username, password: password)
            try await seerr.signInWithJellyfin(seerrURL: trimmedSeerr, username: username, password: password)
            password = ""
        } catch {
            errorMessage = "Sign-in failed: \(error.localizedDescription)"
        }
    }
}

// MARK: - Discover Tab

private struct MacDiscoverTab: View {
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
    let onSelect: (TVMediaItem) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.title3.bold())
                .foregroundStyle(.white)
                .padding(.horizontal, 36)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 20) {
                    ForEach(items) { item in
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
                .padding(.vertical, 6)
            }
        }
    }
}

// MARK: - Library Tab

private struct MacLibraryTab: View {
    @Environment(JellyfinService.self) private var jellyfin
    @Environment(TVSeerrService.self) private var seerr
    let onPlay: (JellyfinItem) -> Void
    let onPlayNow: (MacPlaybackTarget) -> Void
    let onSelect: (JellyfinItem) -> Void
    let onSelectSeerr: (TVMediaItem) -> Void
    let onHandoffTakeover: () -> Void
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
                    }
                }
                .padding(.horizontal, 36)
                .padding(.vertical, 6)
            }
        }
    }
}

// MARK: - Downloads Tab

private struct MacDownloadsTab: View {
    @Environment(TVSeerrService.self) private var seerr
    @Environment(JellyfinService.self) private var jellyfin
    let onPlayNow: (MacPlaybackTarget) -> Void

    private struct UnifiedMacDownload: Identifiable {
        let id: String
        let title: String
        let progress: Double
        let speedBytesPerSec: Double?
        let etaSeconds: Int?
        let playNow: PlayNowItem?
    }

    private var unifiedDownloads: [UnifiedMacDownload] {
        var result: [UnifiedMacDownload] = []
        var matchedHashes = Set<String>()

        for dl in seerr.activeDownloads {
            let cleanTitle = PlayNowService.cleanDisplayTitle(dl.title)
            let pn = PlayNowService.shared.match(releaseTitle: dl.title, mediaTitle: cleanTitle, size: dl.size)
            if let pn { matchedHashes.insert(pn.hash) }
            result.append(UnifiedMacDownload(
                id: dl.id,
                title: cleanTitle,
                progress: pn?.progress ?? dl.progress,
                speedBytesPerSec: pn?.dlspeed,
                etaSeconds: pn?.eta,
                playNow: pn
            ))
        }

        for pn in PlayNowService.shared.items where !matchedHashes.contains(pn.hash) {
            result.append(UnifiedMacDownload(
                id: "pn-\(pn.hash)",
                title: PlayNowService.cleanDisplayTitle(pn.name),
                progress: pn.progress,
                speedBytesPerSec: pn.dlspeed,
                etaSeconds: pn.eta,
                playNow: pn
            ))
        }
        return result
    }

    private func formatSpeed(_ bps: Double?) -> String? {
        guard let bps, bps > 1024 else { return nil }
        let mb = bps / 1_048_576.0
        return mb >= 1 ? String(format: "%.1f MB/s", mb) : String(format: "%.0f KB/s", bps / 1024.0)
    }

    private func formatETA(_ secs: Int?) -> String? {
        guard let secs, secs > 0, secs < 86400 else { return nil }
        if secs < 60 { return "\(secs)s left" }
        let m = secs / 60
        let r = secs % 60
        return m < 10 && r > 0 ? "\(m)m \(r)s left" : "\(m)m left"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Downloads")
                    .font(.largeTitle.bold())
                    .foregroundStyle(.white)

                let items = unifiedDownloads
                if items.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "arrow.down.circle")
                            .font(.system(size: 40))
                            .foregroundStyle(.secondary)
                        Text("No Active Downloads")
                            .font(.headline)
                        Text("Add a movie or TV show from Discover or Search to start downloading.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 100)
                } else {
                    ForEach(items) { dl in
                        let pct = min(max(dl.progress, 0), 1)
                        let pn = dl.playNow
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text(dl.title)
                                    .font(.headline)
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Spacer()
                                Text(String(format: "%.1f%%", pct * 100))
                                    .font(.headline.monospacedDigit())
                                    .foregroundStyle(pn?.readyToStart == true ? .green : .blue)
                            }

                            ProgressView(value: pct)
                                .tint(pn?.readyToStart == true ? .green : .blue)
                                .animation(.easeInOut(duration: 0.35), value: pct)

                            HStack(spacing: 14) {
                                if let sp = formatSpeed(dl.speedBytesPerSec) {
                                    Text(sp)
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                if let eta = formatETA(dl.etaSeconds) {
                                    Text(eta)
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if let pn {
                                    if pn.readyToStart, let url = PlayNowService.shared.streamURL(for: pn, jellyfin: jellyfin) {
                                        let saved = PlayNowService.shared.savedProgressFor(hash: pn.hash, title: dl.title)
                                        Button {
                                            let ticks = pn.durationSeconds.map { Int64($0 * 10_000_000) }
                                            let synthetic = JellyfinItem(id: "playnow", name: dl.title, type: "Movie", runTimeTicks: ticks)
                                            onPlayNow(MacPlaybackTarget(
                                                item: synthetic,
                                                initialResumeSeconds: (saved?.positionSeconds ?? 0) > 15 ? saved?.positionSeconds : nil,
                                                overrideDirectHLSURL: url,
                                                playNowHash: pn.hash,
                                                isGuestPlayback: true
                                            ))
                                        } label: {
                                            Label((saved?.positionSeconds ?? 0) > 15 ? "Resume Now" : "Play Now", systemImage: "play.fill")
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .controlSize(.small)
                                    } else if pn.readyThreshold < 0.96 {
                                        let contigPct = String(format: "%.1f", pn.contiguousProgress * 100)
                                        Text("Start buffer \(contigPct)% / \(pn.thresholdPercentText)\(pn.readyCountdownText.map { " (\($0))" } ?? "")")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        .padding(18)
                        .background(macCardSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(.white.opacity(0.08), lineWidth: 1)
                        )
                    }
                }
            }
            .padding(36)
        }
        .task {
            var tick = 0
            while !Task.isCancelled {
                await PlayNowService.shared.refresh(jellyfin: jellyfin)
                if tick % 3 == 0 {
                    await seerr.refreshDownloadsOnly()
                }
                tick += 1
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
}

// MARK: - Search Tab

private struct MacSearchTab: View {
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

// MARK: - Settings Tab

private struct MacSettingsTab: View {
    @Environment(TVSeerrService.self) private var seerr
    @Environment(JellyfinService.self) private var jellyfin
    @Environment(NetworkRouteManager.self) private var routeManager
    @State private var showAdvanced = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("Settings")
                    .font(.largeTitle.bold())
                    .foregroundStyle(.white)

                VStack(alignment: .leading, spacing: 14) {
                    Text("Account")
                        .font(.headline)
                        .foregroundStyle(.white.opacity(0.85))

                    HStack {
                        Text("Signed in as")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(jellyfin.username ?? seerr.username ?? "Connected")
                            .foregroundStyle(.white)
                    }

                    Divider().opacity(0.2)

                    Button("Sign Out", role: .destructive) {
                        seerr.signOut()
                        jellyfin.signOut()
                    }
                    .buttonStyle(.bordered)
                }
                .padding(20)
                .background(macCardSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                VStack(alignment: .leading, spacing: 14) {
                    Button {
                        withAnimation { showAdvanced.toggle() }
                    } label: {
                        HStack {
                            Text("Server Details")
                                .font(.headline)
                                .foregroundStyle(.white.opacity(0.85))
                            Spacer()
                            Image(systemName: showAdvanced ? "chevron.up" : "chevron.down")
                                .foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if showAdvanced {
                        Divider().opacity(0.2)
                        HStack {
                            Text("Network").foregroundStyle(.secondary)
                            Spacer()
                            Text(routeManager.activeRoute.rawValue)
                        }
                        HStack {
                            Text("Catalog Server").foregroundStyle(.secondary)
                            Spacer()
                            Text(seerr.baseURL).textSelection(.enabled)
                        }
                        HStack {
                            Text("Media Server").foregroundStyle(.secondary)
                            Spacer()
                            Text(jellyfin.normalizedBaseURL).textSelection(.enabled)
                        }
                    }
                }
                .padding(20)
                .background(macCardSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .frame(maxWidth: 640, alignment: .leading)
            .padding(36)
        }
    }
}

// MARK: - Full-Screen Cinema Detail Views

private enum MacQualityPreset {
    case fourKCompact
    case hd1080p
    case fourKMax

    var label: String {
        switch self {
        case .fourKCompact: return "4K"
        case .hd1080p: return "1080p"
        case .fourKMax: return "4K Max"
        }
    }

    var next: MacQualityPreset {
        switch self {
        case .fourKCompact: return .hd1080p
        case .hd1080p: return .fourKMax
        case .fourKMax: return .fourKCompact
        }
    }

    func resolveProfileId(from profiles: [TVQualityProfile]) -> Int? {
        switch self {
        case .fourKCompact:
            return profiles.first(where: { $0.name.lowercased().contains("compact") })?.id
        case .hd1080p:
            return profiles.first(where: { $0.name.lowercased() == "hd-1080p" })?.id
                ?? profiles.first(where: { $0.name.lowercased().contains("1080") })?.id
        case .fourKMax:
            return profiles.first(where: { $0.name.lowercased() == "ultra-hd" })?.id
                ?? profiles.first(where: { $0.name.lowercased().contains("ultra") })?.id
        }
    }
}

private struct MacSeerrDetailView: View {
    @Environment(TVSeerrService.self) private var seerr
    @Environment(JellyfinService.self) private var jellyfin

    let item: TVMediaItem
    let onClose: () -> Void
    let onPlay: (JellyfinItem) -> Void

    @State private var preset: MacQualityPreset = .fourKCompact
    @State private var isSubmitting = false
    @State private var statusMessage: String?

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

                        Button(preset.label) {
                            preset = preset.next
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                    }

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

                if let statusMessage {
                    Text(statusMessage)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.green)
                }
            }
            .padding(.leading, 56)
            .padding(.trailing, 56)
            .padding(.bottom, 56)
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
            let pid = preset.resolveProfileId(from: profiles)
            try await seerr.requestMedia(item, profileId: pid)
            statusMessage = "Added — downloading to your library."
        } catch {
            statusMessage = "Couldn't add title: \(error.localizedDescription)"
        }
    }
}

private struct MacLibraryDetailView: View {
    @Environment(JellyfinService.self) private var jellyfin
    @Environment(NetworkRouteManager.self) private var routeManager

    let item: JellyfinItem
    let onClose: () -> Void
    let onPlay: (JellyfinItem) -> Void

    @State private var episodes: [JellyfinItem] = []
    @State private var confirmDelete = false
    @State private var isDeleting = false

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

                            Button(role: .destructive) {
                                confirmDelete = true
                            } label: {
                                if isDeleting {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Label("Remove", systemImage: "trash")
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.large)
                            .disabled(isDeleting)
                        }
                        .padding(.top, 6)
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
                isDeleting = true
                Task {
                    _ = await HandoffManager.shared.deleteFromLibrary(item: item, jellyfin: jellyfin, routeManager: routeManager)
                    isDeleting = false
                    onClose()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the downloaded files from your library.")
        }
    }
}

// MARK: - Reusable Poster Card & Handoff Banner

private struct MacPosterCard: View {
    let imageURL: URL?
    var imageCacheId: String? = nil
    let title: String
    let subtitle: String?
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
