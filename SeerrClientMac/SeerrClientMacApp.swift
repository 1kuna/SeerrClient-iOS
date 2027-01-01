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

let macObsidian = Color(red: 0.03, green: 0.04, blue: 0.06)
let macCardSurface = Color.white.opacity(0.06)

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
                            await HandoffManager.shared.refreshWatchedHistory(jellyfin: jellyfin)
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

struct MacPlaybackTarget: Identifiable {
    let id = UUID()
    let item: JellyfinItem
    var initialResumeSeconds: Double? = nil
    var overrideHotStreamURL: URL? = nil
    var overrideDirectHLSURL: URL? = nil
    var playNowHash: String? = nil
    var playNowTmdbId: Int? = nil
    var playNowMediaType: String = "movie"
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
                    },
                    onSelectSimilar: { sim in
                        selectedSeerrItem = sim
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
                        playNowTmdbId: target.playNowTmdbId,
                        playNowMediaType: target.playNowMediaType,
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
            await HandoffManager.shared.refreshWatchedHistory(jellyfin: jellyfin)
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
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 24, height: 24)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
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
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 76, height: 76)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .shadow(color: .black.opacity(0.45), radius: 14, y: 6)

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
