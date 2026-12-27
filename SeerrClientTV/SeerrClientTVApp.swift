// SeerrClientTVApp.swift
// SeerrClientTV
//
// Native Apple TV (tvOS) companion app with SharePlay (GroupActivities) TV
// continuation + Jellyfin Library browsing and native 4K HLS playback.

import AVFoundation
import AVKit
import GroupActivities
import SwiftUI

@main
struct SeerrClientTVApp: App {
    @State private var jellyfin = JellyfinService.shared
    @State private var routeManager = NetworkRouteManager.shared
    @State private var sharePlay = SharePlayManager.shared

    var body: some Scene {
        WindowGroup {
            TVRootView()
                .environment(jellyfin)
                .environment(routeManager)
                .environment(sharePlay)
                .onAppear {
                    sharePlay.startListening()
                    Task {
                        _ = await routeManager.resolveBestRoute()
                        if jellyfin.isConnected {
                            await jellyfin.refreshLibrary()
                        }
                    }
                }
        }
    }
}

// MARK: - TVRootView

struct TVRootView: View {
    @Environment(JellyfinService.self) private var jellyfin
    @Environment(NetworkRouteManager.self) private var routeManager
    @Environment(SharePlayManager.self) private var sharePlay

    @State private var playingItem: JellyfinItem?
    @State private var selectedSeries: JellyfinItem?
    @State private var urlInput = "http://192.168.0.64:8096"
    @State private var usernameInput = "kuna"
    @State private var passwordInput = ""
    @State private var loginError: String?

    var body: some View {
        NavigationStack {
            if jellyfin.isConnected {
                tvLibraryView
            } else {
                tvConnectView
            }
        }
        .fullScreenCover(item: $playingItem) { item in
            JellyfinPlayerSheet(item: item, jellyfin: jellyfin)
        }
        .fullScreenCover(item: Binding(
            get: { sharePlay.activePlaybackRequest },
            set: { newValue in
                if newValue == nil { sharePlay.leaveActiveSession() }
            }
        )) { request in
            let playSessionId = UUID().uuidString
            let streamURL = sharePlay.streamURL(
                for: request.activity,
                jellyfin: jellyfin,
                playSessionId: playSessionId
            )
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
                overrideStreamURL: streamURL,
                isGuestPlayback: !jellyfin.isConnected
            )
        }
        .sheet(item: $selectedSeries) { series in
            TVEpisodesSheet(series: series, jellyfin: jellyfin) { ep in
                selectedSeries = nil
                playingItem = ep
            }
        }
    }

    // MARK: - TV Library

    private var tvLibraryView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 44) {
                HStack {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("SeerrClient TV")
                            .font(.largeTitle.bold())
                        Text("Ready for FaceTime SharePlay · \(routeManager.activeRoute.rawValue)")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        Task { await jellyfin.refreshLibrary() }
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                }

                if !jellyfin.continueWatching.isEmpty {
                    tvRow(title: "Continue Watching", items: jellyfin.continueWatching)
                }

                if !jellyfin.movies.isEmpty {
                    tvRow(title: "Movies", items: jellyfin.movies)
                }

                if !jellyfin.tvShows.isEmpty {
                    tvRow(title: "TV Shows", items: jellyfin.tvShows)
                }
            }
            .padding(60)
        }
    }

    @ViewBuilder
    private func tvRow(title: String, items: [JellyfinItem]) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(title)
                .font(.title2.bold())

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 36) {
                    ForEach(items) { item in
                        VStack(alignment: .leading, spacing: 12) {
                            Button {
                                if item.isSeries {
                                    selectedSeries = item
                                } else {
                                    playingItem = item
                                }
                            } label: {
                                AsyncImage(url: jellyfin.primaryImageURL(for: item.id, maxWidth: 480)) { phase in
                                    switch phase {
                                    case .success(let image):
                                        image.resizable().aspectRatio(2/3, contentMode: .fill)
                                    default:
                                        Rectangle()
                                            .fill(.gray.opacity(0.25))
                                            .overlay {
                                                Image(systemName: item.isSeries ? "tv" : "film")
                                                    .font(.largeTitle)
                                            }
                                    }
                                }
                                .frame(width: 240, height: 360)
                                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                            }
                            .buttonStyle(.card)

                            Text(item.name)
                                .font(.headline)
                                .lineLimit(1)
                                .frame(width: 240, alignment: .leading)

                            if !item.isSeries {
                                Button {
                                    Task {
                                        await sharePlay.startWatchTogether(
                                            item: item,
                                            jellyfin: jellyfin,
                                            routeManager: routeManager
                                        )
                                    }
                                } label: {
                                    Label("SharePlay", systemImage: "shareplay")
                                        .font(.caption)
                                }
                            }
                        }
                    }
                }
                .padding(.vertical, 12)
            }
        }
    }

    // MARK: - TV Sign-In (Optional — SharePlay Guests Don't Need To Sign In!)

    private var tvConnectView: some View {
        VStack(spacing: 28) {
            Image(systemName: "shareplay")
                .font(.system(size: 72))
                .foregroundStyle(.blue)

            Text("SeerrClient TV")
                .font(.largeTitle.bold())

            Text("Ready to receive FaceTime SharePlay immediately—no sign-in needed for guests. Or connect your Jellyfin library below to browse movies & shows directly on Apple TV.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 760)

            VStack(spacing: 16) {
                TextField("Jellyfin URL", text: $urlInput)
                TextField("Username", text: $usernameInput)
                SecureField("Password", text: $passwordInput)

                if let loginError {
                    Text(loginError)
                        .foregroundStyle(.red)
                }

                Button("Connect Jellyfin Library") {
                    Task {
                        loginError = nil
                        do {
                            try await jellyfin.signIn(url: urlInput, username: usernameInput, password: passwordInput)
                            passwordInput = ""
                        } catch {
                            loginError = error.localizedDescription
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: 520)
        }
        .padding(60)
    }
}

// MARK: - TVEpisodesSheet

private struct TVEpisodesSheet: View {
    let series: JellyfinItem
    let jellyfin: JellyfinService
    let onPlay: (JellyfinItem) -> Void
    @State private var episodes: [JellyfinItem] = []

    var body: some View {
        List(episodes) { ep in
            Button {
                onPlay(ep)
            } label: {
                HStack {
                    Text("\(ep.episodeCode ?? "") · \(ep.name)")
                    Spacer()
                    if let dur = ep.durationText {
                        Text(dur).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle(series.name)
        .task {
            episodes = (try? await jellyfin.fetchEpisodes(seriesId: series.id)) ?? []
        }
    }
}
