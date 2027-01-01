import SwiftUI

struct DownloadPoster: View {
    let group: GroupedDownload
    @State private var presented = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { presented = true } label: {
                Color.white.opacity(0.09)
                    .aspectRatio(2 / 3, contentMode: .fit)
                    .overlay {
                        AsyncImage(url: group.posterURL) { phase in
                            if let image = phase.image { image.resizable().scaledToFill() }
                            else { Image(systemName: group.isTV ? "tv" : "film").font(.largeTitle) }
                        }
                    }
                    .overlay(alignment: .bottom) {
                        ProgressView(value: group.progress).tint(.white).accessibilityHidden(true)
                            .padding(10).background(.ultraThinMaterial, in: Capsule()).padding(10)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 16))
            }
            #if os(tvOS)
            .buttonStyle(.card)
            #else
            .buttonStyle(.plain)
            #endif
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(group.title + ", " + group.summary)
            Text(group.title).font(.headline).lineLimit(2)
            Text(group.summary).font(.caption).foregroundStyle(.secondary)
        }
        .sheet(isPresented: $presented) { DownloadGroupView(initial: group) }
    }
}

struct DownloadPlayback: View {
    @Environment(JellyfinService.self) private var jellyfin
    let group: GroupedDownload
    let episode: TVDownloadEpisode

    var body: some View {
        let service = PlayNowService.shared
        if let path = episode.streamPath, path.hasPrefix("/"), let hash = episode.hash,
           let token = jellyfin.accessToken, let url = URL(string: service.activeBaseURL() + path) {
            let title = group.isTV ? group.title + " · " + episode.code : group.title
            // Season packs share a torrent hash. The stream key identifies the file.
            let streamKey = url.deletingLastPathComponent().lastPathComponent
            let progressKey = streamKey.hasPrefix(hash + "-") ? streamKey : hash
            let saved = service.savedProgressFor(hash: progressKey)
            let duration = service.items.first { $0.hash == hash }?.durationSeconds
            JellyfinPlayerSheet(
                item: JellyfinItem(id: "playnow", name: title, type: "Movie", runTimeTicks: duration.map { Int64($0 * 10_000_000) }),
                jellyfin: jellyfin, overrideDirectHLSURL: url.appending(queryItems: [URLQueryItem(name: "api_key", value: token)]),
                initialResumeSeconds: saved?.positionSeconds, playNowHash: progressKey, playNowTmdbId: group.tmdbId,
                playNowMediaType: group.isTV ? "tv" : "movie", isGuestPlayback: true
            )
        } else { Text("Stream unavailable") }
    }
}

struct DownloadGroupView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(JellyfinService.self) private var jellyfin
    #if os(tvOS)
    @Environment(TVSeerrService.self) private var source
    #else
    @Environment(DownloadMonitor.self) private var source
    #endif
    let initial: GroupedDownload
    @State private var playing: TVDownloadEpisode?
    @State private var cancelling = false
    @State private var failure: String?
    private var current: GroupedDownload? { source.groupedDownloads.first { $0.id == initial.id } }

    var body: some View {
        let group = current ?? initial
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 20) {
                    AsyncImage(url: group.posterURL) { phase in
                        if let image = phase.image { image.resizable().scaledToFill() }
                        else { Color.secondary.opacity(0.15) }
                    }
                    .frame(width: 100, height: 150).clipShape(RoundedRectangle(cornerRadius: 12))
                    VStack(alignment: .leading, spacing: 10) {
                        Text(group.title).font(.title2.bold())
                        Text(group.summary).font(.subheadline)
                        ProgressView(value: group.progress)
                        if let queue = group.queue {
                            Text("\(queue.completedEpisodes) of \(queue.totalEpisodes) complete · \(Int(group.progress * 100))%")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if let speed = group.queue?.dlspeed ?? group.episodes.first?.dlspeed, speed > 0 {
                            Text(String(format: "%.1f MB/s", speed / 1_048_576)).foregroundStyle(.secondary)
                        }
                    }
                }
                if let queue = group.queue, queue.active {
                    Button("Cancel Remaining", role: .destructive) {
                        guard !cancelling else { return }
                        cancelling = true
                        Task {
                            defer { cancelling = false }
                            do {
                                try await PlayNowService.shared.cancelTVQueue(seriesId: queue.seriesId)
                                dismiss()
                            } catch { failure = error.localizedDescription }
                        }
                    }
                    .buttonStyle(.bordered).disabled(cancelling)
                    if let failure { Text(failure).foregroundStyle(.red) }
                }
                ForEach(group.episodes) { episode in
                    Divider()
                    HStack {
                        VStack(alignment: .leading, spacing: 6) {
                            if group.isTV {
                                Text([episode.code, episode.title].compactMap { $0 }.joined(separator: " · ")).font(.headline)
                            }
                            let next = group.episodes.first { $0.status == "queued" }?.id
                            Text(episode.id == next ? "Queued next" : episode.label).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if episode.readyToStart && episode.streamPath != nil && episode.hash != nil {
                            Button("Play Now") { playing = episode }.buttonStyle(.borderedProminent)
                        }
                    }
                    #if os(tvOS)
                    .focusable(!episode.readyToStart)
                    #endif
                }
            }.padding(28)
        }
        .fullScreenCover(item: $playing) { DownloadPlayback(group: group, episode: $0) }
        .onChange(of: current?.id) { _, id in if id == nil && playing == nil { dismiss() } }
        .task {
            while !Task.isCancelled {
                if playing == nil { await PlayNowService.shared.refresh(jellyfin: jellyfin) }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }
}
