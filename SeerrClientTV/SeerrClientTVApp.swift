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
                            await HandoffManager.shared.refreshWatchedHistory(jellyfin: jellyfin)
                        }
                    }
                }
        }
    }
}

let tvObsidianBackground = Color(red: 0.03, green: 0.04, blue: 0.06)

/// Title-safe margin shared by every tab, so content lines up with the sidebar button.
let tvMargin: CGFloat = 80

// MARK: - TVRootView

private enum TVTab: Hashable {
    case search, discover, library, downloads, settings
}

struct TVRootView: View {
    @Environment(TVSeerrService.self) private var seerr
    @Environment(JellyfinService.self) private var jellyfin
    @Environment(NetworkRouteManager.self) private var routeManager
    @Environment(SharePlayManager.self) private var sharePlay

    @State private var pendingPlayback: JellyfinItem?

    private func presentPendingPlayback() {
        guard let pendingPlayback else { return }
        self.pendingPlayback = nil
        playingItem = pendingPlayback
    }

    @State private var playingItem: JellyfinItem?
    @State private var handoffPlayback: (item: JellyfinItem, resumeSeconds: Double, hotURL: URL?)?
    @State private var selectedSeerrItem: TVMediaItem?
    @State private var selectedLibraryItem: JellyfinItem?
    @State private var isSigningIn = false
    @State private var selectedTab = TVTab.discover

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
            await HandoffManager.shared.refreshWatchedHistory(jellyfin: jellyfin)
            var tick = 0
            while !Task.isCancelled {
                if !jellyfin.isFullscreenPlaybackActive {
                    // Keeps the sidebar's Downloads badge current from any tab.
                    if tick % 4 == 0 {
                        await PlayNowService.shared.refresh(jellyfin: jellyfin)
                        await seerr.refreshDownloadsOnly()
                    }
                    tick += 1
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
        .fullScreenCover(item: $selectedSeerrItem, onDismiss: presentPendingPlayback) { item in
            TVSeerrDetailSheet(
                item: item,
                onPlay: { playable in
                    pendingPlayback = playable
                    selectedSeerrItem = nil
                },
                onSelectSimilar: { sim in
                    selectedSeerrItem = sim
                }
            )
        }
        .fullScreenCover(item: $selectedLibraryItem, onDismiss: presentPendingPlayback) { item in
            TVLibraryDetailSheet(item: item) { playable in
                pendingPlayback = playable
                selectedLibraryItem = nil
            }
        }
    }

    // MARK: - Main Apple TV Tabs

    private var mainTabs: some View {
        TabView(selection: $selectedTab) {
            Tab("Search", systemImage: "magnifyingglass", value: TVTab.search, role: .search) {
                TVSearchTab(onSelect: { selectedSeerrItem = $0 })
            }
            Tab("Discover", systemImage: "film.stack", value: TVTab.discover) {
                TVDiscoverTab(
                    onPlay: { playingItem = $0 },
                    onSelect: { selectedSeerrItem = $0 },
                    onHandoffTakeover: { Task { await claimHandoff() } }
                )
            }
            Tab("Library", systemImage: "play.rectangle.on.rectangle", value: TVTab.library) {
                TVLibraryTab(
                    onPlay: { playingItem = $0 },
                    onSelect: { selectedLibraryItem = $0 },
                    onSelectSeerr: { selectedSeerrItem = $0 },
                    onHandoffTakeover: { Task { await claimHandoff() } }
                )
            }
            Tab("Downloads", systemImage: downloadsSymbol, value: TVTab.downloads) {
                TVDownloadsTab()
            }
            Tab("Settings", systemImage: "gearshape", value: TVTab.settings) {
                TVSettingsTab()
            }
        }
        .tabViewStyle(.sidebarAdaptable)
    }

    /// tvOS has no tab badges, so the icon itself becomes the count (SF Symbols go up to 50).
    private var downloadsSymbol: String {
        let count = seerr.groupedDownloads.count
        return count == 0 ? "arrow.down.circle" : "\(min(count, 50)).circle.fill"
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

struct TVSignInView: View {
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
