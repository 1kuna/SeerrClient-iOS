// SeerrClientTVApp.swift
// SeerrClientTV
//
// Full Apple TV (tvOS) Seerr + Jellyfin Library + Native Player app:
// Discover, Library, Search, Downloads, and Settings — plus silent FaceTime
// SharePlay support whenever you're watching and on a FaceTime call.

import AVFoundation
import AVKit
import GroupActivities
import SwiftUI

@main
struct SeerrClientTVApp: App {
    @State private var seerr = TVSeerrService.shared
    @State private var jellyfin = JellyfinService.shared
    @State private var routeManager = NetworkRouteManager.shared
    @State private var sharePlay = SharePlayManager.shared

    var body: some Scene {
        WindowGroup {
            TVRootView()
                .environment(seerr)
                .environment(jellyfin)
                .environment(routeManager)
                .environment(sharePlay)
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
    }
}

private let tvObsidianBackground = Color(red: 0.03, green: 0.04, blue: 0.06)

// MARK: - TVRootView

struct TVRootView: View {
    @Environment(TVSeerrService.self) private var seerr
    @Environment(JellyfinService.self) private var jellyfin
    @Environment(NetworkRouteManager.self) private var routeManager
    @Environment(SharePlayManager.self) private var sharePlay

    @State private var playingItem: JellyfinItem?
    @State private var handoffPlayback: (item: JellyfinItem, resumeSeconds: Double, hotURL: URL?)?
    @State private var selectedSeerrItem: TVMediaItem?
    @State private var selectedLibraryItem: JellyfinItem?
    @State private var isSigningIn = false

    var body: some View {
        ZStack {
            tvObsidianBackground.ignoresSafeArea()
            if (seerr.isConnected || jellyfin.isConnected) && !isSigningIn {
                mainTabs
            } else {
                TVSignInView(isSigningIn: $isSigningIn)
            }
        }
        .preferredColorScheme(.dark)
        .fullScreenCover(item: $playingItem) { item in
            JellyfinPlayerSheet(item: item, jellyfin: jellyfin)
        }
        .fullScreenCover(isPresented: Binding(
            get: { handoffPlayback != nil },
            set: { if !$0 { handoffPlayback = nil } }
        )) {
            if let hp = handoffPlayback {
                JellyfinPlayerSheet(
                    item: hp.item,
                    jellyfin: jellyfin,
                    initialResumeSeconds: hp.resumeSeconds,
                    overrideHotStreamURL: hp.hotURL
                )
            }
        }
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
        .fullScreenCover(item: Binding(
            get: { sharePlay.activePlaybackRequest },
            set: { newValue in
                if newValue == nil { sharePlay.leaveActiveSession() }
            }
        )) { request in
            let isGuest = !jellyfin.isConnected
            let item = JellyfinItem(
                id: request.activity.itemId,
                name: request.activity.title,
                type: "Movie",
                mediaSources: [JellyfinMediaSource(id: request.activity.mediaSourceId, container: nil, size: nil, bitrate: nil, mediaStreams: nil)]
            )
            JellyfinPlayerSheet(
                item: item,
                jellyfin: jellyfin,
                groupSession: request.session,
                overrideBaseURL: isGuest ? request.activity.remoteJellyfinURL : nil,
                overrideToken: isGuest ? request.activity.streamToken : nil,
                overrideUserId: isGuest ? request.activity.userId : nil,
                isGuestPlayback: isGuest
            )
        }
        .fullScreenCover(item: $selectedSeerrItem) { item in
            TVSeerrDetailSheet(item: item) { playable in
                selectedSeerrItem = nil
                playingItem = playable
            }
        }
        .fullScreenCover(item: $selectedLibraryItem) { item in
            TVLibraryDetailSheet(item: item) { playable in
                selectedLibraryItem = nil
                playingItem = playable
            }
        }
    }

    // MARK: - Main Apple TV Tabs

    private var mainTabs: some View {
        TabView {
            TVDiscoverTab(
                onSelect: { selectedSeerrItem = $0 },
                onHandoffTakeover: { Task { await claimHandoff() } }
            )
                .tabItem { Label("Discover", systemImage: "film.stack") }

            TVLibraryTab(
                onPlay: { playingItem = $0 },
                onSelect: { selectedLibraryItem = $0 },
                onSelectSeerr: { selectedSeerrItem = $0 },
                onHandoffTakeover: { Task { await claimHandoff() } }
            )
            .tabItem { Label("Library", systemImage: "play.rectangle.on.rectangle.fill") }

            TVSearchTab(onSelect: { selectedSeerrItem = $0 })
                .tabItem { Label("Search", systemImage: "magnifyingglass") }

            TVDownloadsTab()
                .tabItem { Label("Downloads", systemImage: "arrow.down.circle") }

            TVSettingsTab()
                .tabItem { Label("Settings", systemImage: "gearshape") }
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
        handoffPlayback = (item, claimed.positionSeconds, claimed.hotStreamURL(for: jellyfin))
    }
}

// MARK: - Sign-In View (Connects Both Seerr + Jellyfin in 1 Tap!)

private struct TVSignInView: View {
    @Environment(TVSeerrService.self) private var seerr
    @Environment(JellyfinService.self) private var jellyfin
    @Environment(NetworkRouteManager.self) private var routeManager
    @Environment(\.dismiss) private var dismiss
    @Binding var isSigningIn: Bool

    @State private var seerrURL = "http://192.168.0.64:5055"
    @State private var jellyfinURL = "http://192.168.0.64:8096"
    @State private var username = "kuna"
    @State private var password = ""
    @State private var showServerOptions = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 28) {
            Image(systemName: "film.stack.fill")
                .font(.system(size: 68))
                .foregroundStyle(.blue)

            Text("Sign In")
                .font(.largeTitle.bold())

            Text("Sign in once to browse, download, and stream your library.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 740)

            VStack(spacing: 16) {
                TextField("Username", text: $username)
                SecureField("Password", text: $password)

                if showServerOptions {
                    TextField("Discovery Server", text: $seerrURL)
                    TextField("Media Server", text: $jellyfinURL)
                }

                if let errorMessage {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                        .font(.callout)
                }

                Button {
                    Task { await signIn() }
                } label: {
                    if isSigningIn {
                        ProgressView()
                    } else {
                        Text("Sign In")
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isSigningIn || username.isEmpty || password.isEmpty)

                Button(showServerOptions ? "Hide Server Options" : "Server Options") {
                    showServerOptions.toggle()
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: 540)
        }
        .padding(60)
    }

    private func signIn() async {
        guard !isSigningIn else { return }
        isSigningIn = true
        errorMessage = nil
        defer { isSigningIn = false }

        let hadJellyfinSession = jellyfin.isConnected
        let trimmedSeerr = seerrURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedJellyfin = jellyfinURL.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try await jellyfin.signIn(url: trimmedJellyfin, username: username, password: password)
            try await seerr.signInWithJellyfin(seerrURL: trimmedSeerr, username: username, password: password)
            if trimmedSeerr != "http://192.168.0.64:5055" || trimmedJellyfin != "http://192.168.0.64:8096" {
                routeManager.autoSwitchEnabled = false
                routeManager.localSeerrURL = trimmedSeerr
                routeManager.localJellyfinURL = trimmedJellyfin
                _ = await routeManager.resolveBestRoute()
            }
            password = ""
            dismiss()
        } catch {
            if !hadJellyfinSession && jellyfin.isConnected {
                jellyfin.signOut()
            }
            errorMessage = "Sign-in failed: \(error.localizedDescription)"
        }
    }
}

// MARK: - Discover Tab

private struct TVDiscoverTab: View {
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
    let onSelect: (TVMediaItem) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.title2.bold())
                .padding(.horizontal, 80)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 48) {
                    ForEach(items) { item in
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
}

// MARK: - Library Tab

private struct TVLibraryTab: View {
    @Environment(JellyfinService.self) private var jellyfin
    @Environment(TVSeerrService.self) private var seerr
    let onPlay: (JellyfinItem) -> Void
    let onSelect: (JellyfinItem) -> Void
    let onSelectSeerr: (TVMediaItem) -> Void
    let onHandoffTakeover: () -> Void
    @State private var playNowTarget: (title: String, url: URL, hash: String, durationSeconds: Double?, resumeSeconds: Double?)?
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

private struct TVSearchTab: View {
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

// MARK: - Downloads Tab

private struct TVDownloadsTab: View {
    @Environment(TVSeerrService.self) private var seerr
    @Environment(JellyfinService.self) private var jellyfin
    @State private var playNowTarget: (title: String, url: URL, hash: String, durationSeconds: Double?, resumeSeconds: Double?)?

    private struct UnifiedTVDownload: Identifiable {
        let id: String
        let title: String
        let progress: Double
        let speedBytesPerSec: Double?
        let etaSeconds: Int?
        let playNow: PlayNowItem?
    }

    private var unifiedDownloads: [UnifiedTVDownload] {
        var result: [UnifiedTVDownload] = []
        var matchedHashes = Set<String>()

        for dl in seerr.activeDownloads {
            let cleanTitle = PlayNowService.cleanDisplayTitle(dl.title)
            let pn = PlayNowService.shared.match(releaseTitle: dl.title, mediaTitle: cleanTitle, size: dl.size)
            if let pn { matchedHashes.insert(pn.hash) }
            result.append(UnifiedTVDownload(
                id: dl.id,
                title: cleanTitle,
                progress: pn?.progress ?? dl.progress,
                speedBytesPerSec: pn?.dlspeed,
                etaSeconds: pn?.eta,
                playNow: pn
            ))
        }

        // Also surface brand-new downloads from PlayNow immediately before Seerr's 60s sync catches up
        for pn in PlayNowService.shared.items where !matchedHashes.contains(pn.hash) {
            result.append(UnifiedTVDownload(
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
            VStack(alignment: .leading, spacing: 28) {
                Text("Downloads")
                    .font(.title2.bold())

                let items = unifiedDownloads
                if items.isEmpty {
                    Text("No active downloads")
                        .foregroundStyle(.secondary)
                        .padding(.top, 60)
                } else {
                    ForEach(items) { dl in
                        let pct = min(max(dl.progress, 0), 1)
                        let pn = dl.playNow
                        VStack(alignment: .leading, spacing: 14) {
                            HStack {
                                Text(dl.title)
                                    .font(.headline)
                                    .lineLimit(1)
                                Spacer()
                                Text(String(format: "%.1f%%", pct * 100))
                                    .font(.headline.monospacedDigit())
                                    .foregroundStyle(pn?.readyToStart == true ? .green : .blue)
                            }
                            ProgressView(value: pct)
                                .tint(pn?.readyToStart == true ? .green : .blue)
                                .animation(.easeInOut(duration: 0.35), value: pct)

                            HStack(spacing: 16) {
                                if let sp = formatSpeed(dl.speedBytesPerSec) {
                                    Text(sp)
                                        .font(.callout.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                if let eta = formatETA(dl.etaSeconds) {
                                    Text(eta)
                                        .font(.callout.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if let pn {
                                    if pn.readyToStart, let url = PlayNowService.shared.streamURL(for: pn, jellyfin: jellyfin) {
                                        Button {
                                            let saved = PlayNowService.shared.savedProgressFor(hash: pn.hash, title: dl.title)
                                            playNowTarget = (
                                                title: dl.title,
                                                url: url,
                                                hash: pn.hash,
                                                durationSeconds: pn.durationSeconds,
                                                resumeSeconds: (saved?.positionSeconds ?? 0) > 15 ? saved?.positionSeconds : nil
                                            )
                                        } label: {
                                            Label("Play Now", systemImage: "play.fill")
                                        }
                                        .buttonStyle(.borderedProminent)
                                    } else if pn.readyThreshold < 0.96 {
                                        let contigPct = String(format: "%.1f", pn.contiguousProgress * 100)
                                        Text("Start buffer \(contigPct)% / \(pn.thresholdPercentText)\(pn.readyCountdownText.map { " (\($0))" } ?? "")")
                                            .font(.callout)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        .padding(24)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
                    }
                }
            }
            .padding(60)
        }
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

// MARK: - Settings Tab

private struct TVSettingsTab: View {
    @Environment(TVSeerrService.self) private var seerr
    @Environment(JellyfinService.self) private var jellyfin
    @Environment(NetworkRouteManager.self) private var routeManager
    @State private var showAdvanced = false

    var body: some View {
        List {
            Section("Account") {
                if let user = jellyfin.username, !user.isEmpty {
                    HStack {
                        Text("Signed in as")
                        Spacer()
                        Text(user).foregroundStyle(.secondary)
                    }
                }
                Button("Sign Out", role: .destructive) {
                    seerr.signOut()
                    jellyfin.signOut()
                }
            }

            Section("Advanced") {
                Button(showAdvanced ? "Hide Server Details" : "Server Details") {
                    showAdvanced.toggle()
                }
                if showAdvanced {
                    HStack {
                        Text("Network")
                        Spacer()
                        Text(routeManager.activeRoute.rawValue).foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("Catalog Server")
                        Spacer()
                        Text(seerr.baseURL).foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("Media Server")
                        Spacer()
                        Text(jellyfin.normalizedBaseURL).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(40)
        .background(tvObsidianBackground.ignoresSafeArea())
    }
}

// MARK: - Full-Screen Cinema Detail View (Discover / Search / Watchlist)

private enum TVQualityPreset: CaseIterable {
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

    var next: TVQualityPreset {
        switch self {
        case .fourKCompact: return .hd1080p
        case .hd1080p: return .fourKMax
        case .fourKMax: return .fourKCompact
        }
    }

    func resolveProfileId(from profiles: [TVQualityProfile]) -> Int? {
        switch self {
        case .fourKCompact:
            return profiles.first(where: { $0.name.lowercased().contains("4k compact") || $0.name.lowercased().contains("compact") })?.id
        case .hd1080p:
            return profiles.first(where: { $0.name.lowercased() == "hd-1080p" })?.id
                ?? profiles.first(where: { $0.name.lowercased().contains("1080") })?.id
        case .fourKMax:
            return profiles.first(where: { $0.name.lowercased() == "ultra-hd" })?.id
                ?? profiles.first(where: { $0.name.lowercased().contains("ultra") })?.id
        }
    }
}

private struct TVSeerrDetailSheet: View {
    @Environment(TVSeerrService.self) private var seerr
    @Environment(JellyfinService.self) private var jellyfin
    @Environment(\.dismiss) private var dismiss

    let item: TVMediaItem
    let onPlay: (JellyfinItem) -> Void

    @State private var preset: TVQualityPreset = .fourKCompact
    @State private var isSubmitting = false
    @State private var statusMessage: String?

    private var profiles: [TVQualityProfile] {
        item.isTV ? seerr.tvProfiles : seerr.movieProfiles
    }

    private var jellyfinMatch: JellyfinItem? {
        if item.isTV {
            return jellyfin.tvShows.first { $0.tmdbId == item.id }
        }
        return jellyfin.movies.first { $0.tmdbId == item.id }
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Color(red: 0.03, green: 0.04, blue: 0.06)
                .ignoresSafeArea()

            // Full-bleed Apple TV+ style backdrop artwork
            AsyncImage(url: item.backdropURL ?? item.posterURL) { phase in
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

            // Cinema vignette gradients for razor-sharp typography
            LinearGradient(
                colors: [
                    .clear,
                    Color(red: 0.03, green: 0.04, blue: 0.06).opacity(0.45),
                    Color(red: 0.03, green: 0.04, blue: 0.06).opacity(0.95)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            LinearGradient(
                colors: [
                    Color(red: 0.03, green: 0.04, blue: 0.06).opacity(0.92),
                    Color(red: 0.03, green: 0.04, blue: 0.06).opacity(0.45),
                    .clear
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
            .ignoresSafeArea()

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
                    if let match = jellyfinMatch, !match.isSeries {
                        Button {
                            onPlay(match)
                        } label: {
                            Label(match.hasResumePosition ? "Resume" : "Play", systemImage: "play.fill")
                        }
                        .buttonStyle(.borderedProminent)
                    } else {
                        Button {
                            Task { await submitRequest() }
                        } label: {
                            if isSubmitting {
                                ProgressView()
                            } else {
                                Label(item.isTV ? "Add Show" : "Add to Library", systemImage: "plus")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isSubmitting)

                        Button {
                            preset = preset.next
                        } label: {
                            Text(preset.label)
                        }
                        .buttonStyle(.bordered)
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
                }
                .padding(.top, 8)

                if let statusMessage {
                    Text(statusMessage)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.green)
                        .padding(.top, 4)
                }
            }
            .padding(.leading, 90)
            .padding(.trailing, 90)
            .padding(.bottom, 86)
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

// MARK: - Full-Screen Cinema Library Detail View

private struct TVLibraryDetailSheet: View {
    @Environment(JellyfinService.self) private var jellyfin
    @Environment(NetworkRouteManager.self) private var routeManager
    @Environment(\.dismiss) private var dismiss

    let item: JellyfinItem
    let onPlay: (JellyfinItem) -> Void
    @State private var episodes: [JellyfinItem] = []
    @State private var confirmDelete = false
    @State private var isDeleting = false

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

                            Button(role: .destructive) {
                                confirmDelete = true
                            } label: {
                                if isDeleting {
                                    ProgressView()
                                } else {
                                    Label("Remove", systemImage: "trash")
                                }
                            }
                            .buttonStyle(.bordered)
                            .disabled(isDeleting)
                        }
                        .padding(.top, 8)
                    }
                    .padding(.horizontal, 90)
                    .focusSection()

                    if item.isSeries && !episodes.isEmpty {
                        VStack(alignment: .leading, spacing: 18) {
                            Text("Episodes")
                                .font(.title3.bold())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 90)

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
                                .padding(.horizontal, 90)
                                .padding(.vertical, 24)
                            }
                            .scrollClipDisabled()
                        }
                        .focusSection()
                    }
                }
                .padding(.bottom, 70)
            }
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
                isDeleting = true
                Task {
                    _ = await HandoffManager.shared.deleteFromLibrary(item: item, jellyfin: jellyfin, routeManager: routeManager)
                    isDeleting = false
                    dismiss()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the downloaded files from your library.")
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
