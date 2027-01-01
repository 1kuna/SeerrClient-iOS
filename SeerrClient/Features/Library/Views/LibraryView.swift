// LibraryView.swift
// SeerrClient
//
// All-in-one Jellyfin Library tab with Continue Watching, Movies, TV Shows,
// Episode browser, and native full-screen video playback (no Infuse required).

import SwiftUI

// MARK: - LibraryFilter

private enum LibraryFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case movies = "Movies"
    case tvShows = "TV Shows"

    var id: String { rawValue }
}

// MARK: - LibraryView

struct LibraryView: View {

    @Environment(AppState.self) private var appState
    @Environment(JellyfinService.self) private var jellyfin
    @Environment(DownloadMonitor.self) private var monitor
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var selectedFilter: LibraryFilter = .all
    @State private var searchText = ""
    @State private var playingItem: JellyfinItem?
    @State private var playNowTarget: (title: String, url: URL, hash: String, tmdbId: Int?, durationSeconds: Double?, resumeSeconds: Double?)?
    @State private var selectedItemForDetail: JellyfinItem?
    @State private var selectedRatingDetail: RatingDetail?
    @State private var libraryActionError: String?

    private struct RatingDetail: Identifiable {
        let id: Int
        let isTV: Bool
        let title: String
    }

    // Sign-in form state
    @State private var urlInput = ""
    @State private var usernameInput = ""
    @State private var passwordInput = ""
    @State private var loginError: String?

    private var gridColumns: [GridItem] {
        let count = horizontalSizeClass == .regular ? 4 : 2
        return Array(repeating: GridItem(.flexible(), spacing: 14), count: count)
    }

    var body: some View {
        Group {
            if jellyfin.isConnected {
                connectedLibraryView
            } else {
                connectJellyfinView
            }
        }
        .navigationTitle("Library")
        .fullScreenCover(item: $playingItem) { item in
            JellyfinPlayerSheet(item: item, jellyfin: jellyfin)
        }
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
                    playNowTmdbId: target.tmdbId,
                    isGuestPlayback: true
                )
            }
        }
        .sheet(item: $selectedItemForDetail) { item in
            LibraryItemDetailSheet(item: item, jellyfin: jellyfin) { playable in
                selectedItemForDetail = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    playingItem = playable
                }
            }
        }
        .sheet(item: $selectedRatingDetail) { item in
            NavigationStack {
                Group {
                    if item.isTV {
                        TvShowDetailView(tvId: item.id, showTitle: item.title)
                    } else {
                        MovieDetailView(movieId: item.id, movieTitle: item.title)
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { selectedRatingDetail = nil }
                    }
                }
            }
        }
        .libraryActionAlert(message: $libraryActionError)
        .task {
            jellyfin.prefillServerURLIfNeeded(fromSeerrBaseURL: appState.activeServer?.baseURL)
            if urlInput.isEmpty {
                urlInput = jellyfin.serverURL.isEmpty
                    ? JellyfinService.suggestedJellyfinURL(fromSeerrBaseURL: appState.activeServer?.baseURL)
                    : jellyfin.serverURL
            }
            if usernameInput.isEmpty {
                usernameInput = jellyfin.username
                    ?? appState.currentUser?.username
                    ?? appState.currentUser?.displayName
                    ?? ""
            }
            if jellyfin.isConnected {
                await jellyfin.refreshLibrary()
            }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                if !Task.isCancelled, jellyfin.isConnected, !jellyfin.isFullscreenPlaybackActive {
                    await jellyfin.refreshLibrary()
                }
            }
        }
    }

    // MARK: - Connect to Jellyfin Card

    private var connectJellyfinView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Sign In to Library", systemImage: "play.rectangle.on.rectangle.fill")
                        .font(.title2.bold())
                        .symbolRenderingMode(.hierarchical)

                    Text("Sign in once to browse and stream your library directly in-app with Picture-in-Picture, AirPlay, and progress sync.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("SERVER ADDRESS")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        TextField("Automatic", text: $urlInput)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .padding(12)
                            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("USERNAME")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        TextField("Username", text: $usernameInput)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(12)
                            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("PASSWORD")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        SecureField("Password", text: $passwordInput)
                            .padding(12)
                            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
                    }

                    if let loginError {
                        Label(loginError, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }

                    Button {
                        Task { await performSignIn() }
                    } label: {
                        HStack {
                            if jellyfin.isAuthenticating {
                                ProgressView()
                            } else {
                                Image(systemName: "play.circle.fill")
                            }
                            Text(jellyfin.isAuthenticating ? "Connecting…" : "Sign In to Library")
                        }
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                    }
                    .liquidGlassProminentButton(tint: .blue)
                    .disabled(urlInput.trimmingCharacters(in: .whitespaces).isEmpty || usernameInput.trimmingCharacters(in: .whitespaces).isEmpty || jellyfin.isAuthenticating)
                }
                .padding(18)
                .liquidGlassCard(cornerRadius: 22)
            }
            .padding()
        }
    }

    private func performSignIn() async {
        loginError = nil
        do {
            try await jellyfin.signIn(
                url: urlInput,
                username: usernameInput.trimmingCharacters(in: .whitespaces),
                password: passwordInput
            )
            passwordInput = ""
        } catch {
            loginError = error.localizedDescription
        }
    }

    // MARK: - Connected Library

    private var downloadingLibraryEntries: [ActiveDownloadEntry] {
        let existingTmdb = Set((jellyfin.movies + jellyfin.tvShows).compactMap { $0.tmdbId })
        return monitor.activeDownloads.filter { entry in
            if selectedFilter == .movies && entry.mediaType == .tv { return false }
            if selectedFilter == .tvShows && entry.mediaType == .movie { return false }
            if let t = entry.tmdbID, existingTmdb.contains(t) { return false }
            return true
        }
    }

    private var filteredItems: [JellyfinItem] {
        let base: [JellyfinItem]
        switch selectedFilter {
        case .all: base = jellyfin.movies + jellyfin.tvShows
        case .movies: base = jellyfin.movies
        case .tvShows: base = jellyfin.tvShows
        }

        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return base }
        return base.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
    }

    private var connectedLibraryView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if !jellyfin.continueWatching.isEmpty && searchText.isEmpty {
                    continueWatchingSection
                }

                Picker("Filter", selection: $selectedFilter) {
                    ForEach(LibraryFilter.allCases) { filter in
                        Text(filter.rawValue).tag(filter)
                    }
                }
                .pickerStyle(.segmented)

                if filteredItems.isEmpty && downloadingLibraryEntries.isEmpty {
                    emptyLibraryCard
                } else {
                    LazyVGrid(columns: gridColumns, spacing: 16) {
                        ForEach(downloadingLibraryEntries) { entry in
                            let pn = PlayNowService.shared.match(
                                releaseTitle: entry.item.title,
                                mediaTitle: entry.title,
                                size: entry.item.size
                            )
                            let canPlay = pn?.readyToStart == true && pn?.streamPath != nil
                            let saved = PlayNowService.shared.savedProgressFor(hash: pn?.hash, tmdbId: entry.tmdbID, title: entry.title)
                            Button {
                                if canPlay, let pn, let url = PlayNowService.shared.streamURL(for: pn, jellyfin: jellyfin) {
                                    playNowTarget = (
                                        title: entry.title,
                                        url: url,
                                        hash: pn.hash,
                                        tmdbId: entry.tmdbID,
                                        durationSeconds: pn.durationSeconds,
                                        resumeSeconds: (saved?.positionSeconds ?? 0) > 15 ? saved?.positionSeconds : nil
                                    )
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    ZStack(alignment: .bottom) {
                                        AsyncImage(url: TMDBImageURL.poster(path: entry.posterPath, size: .w342)) { phase in
                                            if case .success(let img) = phase {
                                                img.resizable().scaledToFill()
                                            } else {
                                                Color(.systemGray5)
                                            }
                                        }
                                        .aspectRatio(2 / 3, contentMode: .fill)
                                        .opacity(canPlay ? 0.92 : 0.65)
                                        .clipped()

                                        VStack(spacing: 4) {
                                            HStack {
                                                Spacer()
                                                Text(canPlay ? "Play Now" : "\(Int((entry.effectiveProgress * 100).rounded()))%")
                                                    .font(.caption2.weight(.bold))
                                                    .foregroundStyle(.white)
                                                    .padding(.horizontal, 8)
                                                    .padding(.vertical, 3)
                                                    .background(canPlay ? Color.green.opacity(0.9) : Color.blue.opacity(0.85), in: Capsule())
                                            }
                                            Spacer()
                                            ProgressView(value: min(max(entry.effectiveProgress, 0), 1))
                                                .tint(canPlay ? .green : .blue)
                                                .padding(.horizontal, 8)
                                                .padding(.bottom, 8)
                                        }
                                        .padding(8)
                                    }
                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                                    Text(entry.title)
                                        .font(.subheadline.weight(.semibold))
                                        .lineLimit(1)
                                    Text(canPlay ? ((saved?.positionSeconds ?? 0) > 15 ? "Downloading · Resume" : "Downloading · Ready") : "Downloading \(entry.exactPercentageText)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                        ForEach(filteredItems) { item in
                            LibraryPosterCard(item: item, jellyfin: jellyfin) {
                                if item.isMovie {
                                    selectedItemForDetail = item
                                } else {
                                    selectedItemForDetail = item
                                }
                            } onQuickPlay: {
                                if item.isMovie {
                                    playingItem = item
                                } else {
                                    selectedItemForDetail = item
                                }
                            }
                        }
                    }
                }
            }
            .padding()
        }
        .searchable(text: $searchText, prompt: "Search your library")
        .refreshable {
            await jellyfin.refreshLibrary()
        }
    }

    private var continueWatchingSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Continue Watching", systemImage: "play.circle.fill")
                .font(.title3.bold())
                .symbolRenderingMode(.hierarchical)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(jellyfin.continueWatching) { item in
                        Button {
                            playingItem = item
                        } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                ZStack(alignment: .bottomLeading) {
                                    AsyncImage(url: jellyfin.backdropImageURL(for: item.seriesId ?? item.id) ?? jellyfin.primaryImageURL(for: item.id)) { phase in
                                        switch phase {
                                        case .success(let image):
                                            image.resizable().aspectRatio(contentMode: .fill)
                                        default:
                                            Rectangle().fill(Color(.systemGray5))
                                        }
                                    }
                                    .frame(width: 240, height: 135)
                                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                                    LinearGradient(
                                        colors: [.clear, .black.opacity(0.75)],
                                        startPoint: .center,
                                        endPoint: .bottom
                                    )
                                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack {
                                            Image(systemName: "play.fill")
                                                .font(.caption.bold())
                                                .foregroundStyle(.white)
                                                .padding(6)
                                                .background(.ultraThinMaterial, in: Circle())
                                            Spacer()
                                            if let res = item.resolutionBadge {
                                                Text(res)
                                                    .font(.caption2.bold())
                                                    .foregroundStyle(.white)
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(.black.opacity(0.5), in: Capsule())
                                            }
                                        }
                                        ProgressView(value: item.resumeProgress)
                                            .tint(.blue)
                                    }
                                    .padding(10)
                                }

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.seriesName ?? item.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    if let ep = item.episodeCode {
                                        Text("\(ep) · \(item.name)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    } else if let dur = item.durationText {
                                        Text(dur)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .frame(width: 240, alignment: .leading)
                            }
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            let detail = jellyfin.libraryDetailItem(for: item)
                            LibraryCardActions(
                                item: item, isContinueWatching: true,
                                onPlay: { playingItem = item },
                                onDetails: detail.map { detail in { openResumeDetails(item, fallback: detail) } },
                                onFailure: { libraryActionError = $0 }
                            )
                        }
                    }
                }
            }
        }
    }

    private func openResumeDetails(_ item: JellyfinItem, fallback: JellyfinItem) {
        if let identity = jellyfin.ratingIdentity(for: item) {
            selectedRatingDetail = RatingDetail(
                id: identity.tmdbId, isTV: identity.mediaType == "tv", title: identity.displayTitle
            )
        } else {
            selectedItemForDetail = fallback
        }
    }

    private var emptyLibraryCard: some View {
        VStack(spacing: 12) {
            Image(systemName: "film.stack")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text(searchText.isEmpty ? "No Titles in Library Yet" : "No Matching Titles")
                .font(.headline)
            Text(searchText.isEmpty
                 ? "Downloaded movies and TV shows appear here automatically as soon as they finish downloading."
                 : "Try a different search term.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(24)
        .liquidGlassCard(cornerRadius: 20)
    }
}

// MARK: - LibraryPosterCard

private struct LibraryPosterCard: View {
    let item: JellyfinItem
    let jellyfin: JellyfinService
    let onTap: () -> Void
    let onQuickPlay: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topTrailing) {
                Button(action: onTap) {
                    AsyncImage(url: jellyfin.primaryImageURL(for: item.id, maxWidth: 420, tag: item.primaryImageTag)) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().aspectRatio(2/3, contentMode: .fill)
                        default:
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(Color(.systemGray5))
                                .aspectRatio(2/3, contentMode: .fit)
                                .overlay {
                                    Image(systemName: item.isSeries ? "tv" : "film")
                                        .font(.title2)
                                        .foregroundStyle(.secondary)
                                }
                        }
                    }
                    .id("\(item.id)-\(item.primaryImageTag ?? "pending")")
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(alignment: .bottomLeading) {
                        if item.hasResumePosition {
                            ProgressView(value: item.resumeProgress)
                                .tint(.blue)
                                .padding(8)
                        }
                    }
                }
                .buttonStyle(.plain)

                HStack(spacing: 4) {
                    if let res = item.resolutionBadge {
                        Text(res)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(.black.opacity(0.65), in: Capsule())
                    }
                    if item.isHDR {
                        Text("HDR")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.yellow)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(.black.opacity(0.65), in: Capsule())
                    }
                }
                .padding(8)
            }

            HStack(alignment: .top, spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    HStack(spacing: 5) {
                        if let year = item.productionYear {
                            Text(String(year))
                        }
                        if let dur = item.durationText {
                            Text("· \(dur)")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)

                if item.isMovie {
                    Button(action: onQuickPlay) {
                        Image(systemName: "play.fill")
                            .font(.caption)
                            .frame(width: 28, height: 28)
                    }
                    .liquidGlassProminentButton(tint: .blue)
                    .clipShape(Circle())
                }
            }
        }
    }
}

// MARK: - LibraryItemDetailSheet

struct LibraryItemDetailSheet: View {
    let item: JellyfinItem
    let jellyfin: JellyfinService
    let onPlay: (JellyfinItem) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(NetworkRouteManager.self) private var routeManager
    @Environment(SharePlayManager.self) private var sharePlayManager
    @State private var episodes: [JellyfinItem] = []
    @State private var isLoadingEpisodes = false
    @State private var confirmDelete = false
    @State private var isDeleting = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    let heroURL = item.hasBackdropImage
                        ? jellyfin.backdropImageURL(for: item.id, tag: item.backdropImageTags?.first)
                        : jellyfin.primaryImageURL(for: item.id, maxWidth: 800, tag: item.primaryImageTag)
                    AsyncImage(url: heroURL) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().aspectRatio(16/9, contentMode: .fill)
                        default:
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .fill(Color(.systemGray5))
                                .aspectRatio(16/9, contentMode: .fit)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))

                    VStack(alignment: .leading, spacing: 8) {
                        Text(item.cleanDisplayName)
                            .font(.title2.bold())

                        HStack(spacing: 8) {
                            if let year = item.productionYear {
                                Text(String(year))
                            }
                            if let dur = item.durationText {
                                Text("· \(dur)")
                            }
                            if let size = item.formattedFileSize {
                                Text("· \(size)")
                            }
                            if let res = item.resolutionBadge {
                                Text(res)
                                    .font(.caption2.bold())
                                    .foregroundStyle(.blue)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .liquidGlassPill(tint: .blue, interactive: false)
                            }
                            if item.isHDR {
                                Text("HDR")
                                    .font(.caption2.bold())
                                    .foregroundStyle(.orange)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .liquidGlassPill(tint: .orange, interactive: false)
                            }
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)

                        if let overview = item.overview, !overview.isEmpty {
                            Text(overview)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .padding(.top, 4)
                        }
                    }

                    if item.isMovie {
                        VStack(spacing: 10) {
                            Button {
                                onPlay(item)
                            } label: {
                                Label(
                                    item.hasResumePosition ? "Resume Playback" : "Play Movie",
                                    systemImage: "play.fill"
                                )
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                            }
                            .liquidGlassProminentButton(tint: .blue)

                            Button {
                                Task {
                                    await sharePlayManager.startWatchTogether(
                                        item: item,
                                        jellyfin: jellyfin,
                                        routeManager: routeManager
                                    )
                                }
                            } label: {
                                Label("Watch Together (SharePlay)", systemImage: "shareplay")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 8)
                            }
                            .liquidGlassSecondaryButton()

                            if let spError = sharePlayManager.lastError {
                                Text(spError)
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                                    .multilineTextAlignment(.center)
                            }
                        }
                    } else if item.isSeries {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Episodes")
                                .font(.headline)

                            if isLoadingEpisodes {
                                ProgressView()
                                    .frame(maxWidth: .infinity)
                            } else if episodes.isEmpty {
                                Text("No downloaded episodes in your library yet.")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(episodes) { ep in
                                    Button {
                                        onPlay(ep)
                                    } label: {
                                        HStack(spacing: 12) {
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text("\(ep.episodeCode ?? "") · \(ep.name)")
                                                    .font(.subheadline.weight(.semibold))
                                                    .foregroundStyle(.primary)
                                                    .lineLimit(1)
                                                if let dur = ep.durationText {
                                                    Text(dur)
                                                        .font(.caption)
                                                        .foregroundStyle(.secondary)
                                                }
                                                if ep.hasResumePosition {
                                                    ProgressView(value: ep.resumeProgress)
                                                        .tint(.blue)
                                                }
                                            }
                                            Spacer()
                                            Button {
                                                Task {
                                                    await sharePlayManager.startWatchTogether(
                                                        item: ep,
                                                        jellyfin: jellyfin,
                                                        routeManager: routeManager
                                                    )
                                                }
                                            } label: {
                                                Image(systemName: "shareplay")
                                                    .font(.subheadline)
                                                    .foregroundStyle(.blue)
                                                    .padding(6)
                                            }
                                            .buttonStyle(.plain)

                                            Image(systemName: "play.circle.fill")
                                                .font(.title2)
                                                .foregroundStyle(.blue)
                                        }
                                        .padding(12)
                                        .liquidGlassCard(cornerRadius: 14, interactive: true)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
                .padding()
            }
            .navigationTitle(item.isSeries ? "TV Show" : "Movie")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .destructive) {
                        confirmDelete = true
                    } label: {
                        if isDeleting {
                            ProgressView()
                        } else {
                            Image(systemName: "trash")
                                .foregroundStyle(.red)
                        }
                    }
                    .disabled(isDeleting)
                    .accessibilityLabel("Remove from Library")
                }
            }
            .alert("Remove \"\(item.name)\"?", isPresented: $confirmDelete) {
                Button("Remove", role: .destructive) {
                    isDeleting = true
                    Task {
                        _ = await HandoffManager.shared.deleteFromLibrary(
                            item: item,
                            jellyfin: jellyfin,
                            routeManager: routeManager
                        )
                        isDeleting = false
                        dismiss()
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This removes the downloaded files from your library.")
            }
        }
        .task {
            if !item.isSeries {
                jellyfin.prewarmPlayback(for: item)
                return
            }
            isLoadingEpisodes = true
            defer { isLoadingEpisodes = false }
            episodes = (try? await jellyfin.fetchEpisodes(seriesId: item.id)) ?? []
        }
    }
}
