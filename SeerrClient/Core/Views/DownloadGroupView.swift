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
                        HStack(spacing: 8) {
                            DownloadTrack(progress: group.progress)
                            Text(group.progress.formatted(.percent.precision(.fractionLength(0))))
                                .font(.caption.bold()).monospacedDigit()
                        }
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .downloadPill().padding(10).accessibilityHidden(true)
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
        presentation(group)
            .fullScreenCover(item: $playing) { DownloadPlayback(group: group, episode: $0) }
            .onChange(of: current?.id) { _, id in if id == nil && playing == nil { dismiss() } }
            .task {
                while !Task.isCancelled {
                    if playing == nil { await PlayNowService.shared.refresh(jellyfin: jellyfin) }
                    try? await Task.sleep(for: .seconds(3))
                }
            }
    }

    @ViewBuilder
    private func presentation(_ group: GroupedDownload) -> some View {
        #if os(iOS)
        NavigationStack {
            content(group)
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(.hidden, for: .navigationBar)
                .toolbar {
                    if let queue = group.queue, queue.active {
                        ToolbarItem(placement: .topBarLeading) {
                            Menu {
                                cancelButton(queue)
                            } label: {
                                Label("Download actions", systemImage: "ellipsis")
                            }
                            .disabled(cancelling)
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Close", systemImage: "xmark") { dismiss() }
                    }
                }
        }
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(36)
        .presentationBackground(.ultraThinMaterial)
        .preferredColorScheme(.dark)
        #else
        content(group)
        #endif
    }

    private func cancelButton(_ queue: TVDownloadQueue) -> some View {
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
        .disabled(cancelling)
    }

    private func content(_ group: GroupedDownload) -> some View {
        let next = group.episodes.first { $0.status == "queued" }?.id
        let multipleSeasons = Set(group.episodes.map(\.seasonNumber)).count > 1
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                DownloadHero(group: group)
                #if os(tvOS)
                if let queue = group.queue, queue.active {
                    cancelButton(queue).cinemaControl().tint(.red)
                }
                #endif
                if let failure { Text(failure).foregroundStyle(.red) }
                if group.isTV {
                    Text("Episodes").font(.title3.bold()).padding(.leading, 4)
                        .accessibilityAddTraits(.isHeader)
                }
                let rows = LazyVStack(spacing: isTVScreen ? 26 : 12) {
                    ForEach(group.episodes) { episode in
                        EpisodeCard(episode: episode, isSeries: group.isTV,
                                    multipleSeasons: multipleSeasons, upNext: episode.id == next) {
                            playing = episode
                        }
                    }
                }
                #if os(iOS)
                AdaptiveGlassGroup(spacing: 6) { rows }
                #else
                if #available(tvOS 26, *) {
                    GlassEffectContainer(spacing: 10) { rows }
                } else { rows }
                #endif
            }
            .frame(maxWidth: isTVScreen ? 1240 : 680)
            .padding(isTVScreen ? 60 : 16)
        }
        .background {
            Color.black.opacity(0.85)
                .overlay {
                    AsyncImage(url: group.posterURL) { phase in
                        phase.image?.resizable().scaledToFill()
                    }
                    .blur(radius: isTVScreen ? 90 : 44)
                    .opacity(0.58)
                }
                .overlay(LinearGradient(colors: [.black.opacity(0.15), .black.opacity(0.28), .black.opacity(0.87)],
                                        startPoint: .top, endPoint: .bottom))
                .clipped().ignoresSafeArea()
        }
    }
}

#if os(tvOS)
private let isTVScreen = true
#else
private let isTVScreen = false
#endif
private let champagne = Color(red: 1, green: 0.86, blue: 0.63)

private extension View {
    @ViewBuilder
    func downloadPill() -> some View {
        #if os(iOS)
        liquidGlassPill(interactive: false)
        #else
        if #available(tvOS 26, *) { glassEffect(.regular, in: .capsule) }
        else { background(.ultraThinMaterial, in: Capsule()) }
        #endif
    }

    @ViewBuilder
    func downloadCard(radius: CGFloat, active: Bool = false) -> some View {
        let tint = active ? champagne.opacity(0.12) : nil
        #if os(iOS)
        liquidGlassCard(cornerRadius: radius, tint: tint)
        #else
        if #available(tvOS 26, *) {
            glassEffect(.regular.tint(tint ?? .clear), in: .rect(cornerRadius: radius))
        } else {
            background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: radius))
        }
        #endif
    }
}

private struct DownloadTrack: View {
    let progress: Double
    var height: CGFloat = isTVScreen ? 8 : 5

    var body: some View {
        Capsule().fill(.white.opacity(0.2))
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Capsule().fill(champagne.gradient)
                        .frame(width: proxy.size.width * min(1, max(0, progress)))
                        .shadow(color: champagne.opacity(0.4), radius: 4)
                }
            }
            .frame(height: height)
            .accessibilityHidden(true)
    }
}

private struct DownloadHero: View {
    let group: GroupedDownload
    @Environment(\.dynamicTypeSize) private var typeSize

    private var active: TVDownloadEpisode? {
        group.episodes.first { $0.code == group.queue?.currentEpisodeCode }
            ?? group.episodes.first { $0.status == "downloading" || $0.status == "searching" }
            ?? group.episodes.first { $0.status != "completed" }
    }

    var body: some View {
        let episode = active
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
                             : AnyLayout(HStackLayout(spacing: isTVScreen ? 38 : 16))
        VStack(spacing: 18) {
            layout {
                AsyncImage(url: group.posterURL) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() }
                    else {
                        Color.white.opacity(0.09)
                            .overlay { Image(systemName: group.isTV ? "tv" : "film").font(.largeTitle) }
                    }
                }
                .frame(width: isTVScreen ? 160 : 104, height: isTVScreen ? 240 : 156)
                .clipShape(.rect(cornerRadius: 14))
                .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.24)) }
                .shadow(color: .black.opacity(0.45), radius: 10, y: 5)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 12) {
                    Text(group.title).font(.title2.bold()).fixedSize(horizontal: false, vertical: true)
                    Text([group.isTV ? episode?.code : nil, episode?.status.capitalized ?? "Completed"]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.subheadline.weight(.semibold)).foregroundStyle(champagne)
                    let speed = group.queue?.dlspeed ?? episode?.dlspeed ?? 0
                    let eta = group.queue?.eta ?? episode?.eta ?? 0
                    ViewThatFits(in: .horizontal) {
                        HStack { stats(speed: speed, eta: eta) }.fixedSize()
                        VStack(alignment: .leading) { stats(speed: speed, eta: eta) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            VStack(spacing: 9) {
                HStack {
                    if group.isTV {
                        let done = group.queue?.completedEpisodes ?? group.episodes.filter { $0.status == "completed" }.count
                        Text("\(done) of \(group.queue?.totalEpisodes ?? group.episodes.count) episodes complete")
                    } else { Text("Progress") }
                    Spacer()
                    Text(group.progress, format: .percent.precision(.fractionLength(0)))
                }
                .font(.subheadline.weight(.medium)).monospacedDigit()
                DownloadTrack(progress: group.progress)
            }
        }
        .padding(isTVScreen ? 32 : 16)
        .downloadCard(radius: 28)
    }

    @ViewBuilder
    private func stats(speed: Double, eta: Int) -> some View {
        if speed > 0 {
            Text(String(format: "%.1f MB/s", speed / 1_048_576))
                .font(.caption.bold()).monospacedDigit().padding(8).downloadPill()
        }
        if eta > 0, eta < 86400 {
            let remaining = Duration.seconds(eta).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 1))
            Text(remaining)
                .font(.caption.bold()).monospacedDigit().padding(8).downloadPill()
                .accessibilityLabel("\(remaining) remaining")
        }
    }
}

private struct EpisodeCard: View {
    let episode: TVDownloadEpisode
    let isSeries, multipleSeasons, upNext: Bool
    let play: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    private var downloading: Bool { episode.status == "downloading" }
    private var playable: Bool { episode.readyToStart && episode.streamPath != nil && episode.hash != nil }
    private var title: String {
        let code = multipleSeasons || episode.episodeNumber == 0 ? episode.code : String(format: "E%02d", episode.episodeNumber)
        return [code, episode.title].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading))
            : AnyLayout(HStackLayout(spacing: isTVScreen ? 26 : 12))
        VStack(spacing: 12) {
            layout {
                indicator
                    .frame(width: isTVScreen ? 66 : 36, height: isTVScreen ? 66 : 36)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    if isSeries { Text(title).font(.headline).fixedSize(horizontal: false, vertical: true) }
                    Text(upNext ? "Up next" : episode.label)
                        .font(.subheadline).monospacedDigit()
                        .foregroundStyle(downloading ? champagne : .white.opacity(0.75))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if playable {
                    Button(action: play) {
                        Label("Play", systemImage: "play.fill")
                            .font(.headline)
                            .foregroundStyle(.black)
                    }
                        .buttonBorderShape(.capsule)
                        #if os(tvOS)
                        .cinemaAction().tint(champagne)
                        #else
                        .liquidGlassProminentButton(tint: champagne)
                        .frame(minHeight: 44)
                        #endif
                        .fixedSize()
                }
            }
            if downloading { DownloadTrack(progress: episode.progress, height: isTVScreen ? 5 : 3) }
        }
        .padding(isTVScreen ? 30 : 16)
        .downloadCard(radius: isTVScreen ? 24 : 20, active: downloading)
        #if os(tvOS)
        .focusable(!playable)
        #endif
    }

    @ViewBuilder
    private var indicator: some View {
        switch episode.status {
        case "completed":
            Image(systemName: "checkmark.circle.fill").resizable().foregroundStyle(.green)
        case "downloading":
            ZStack {
                Circle().stroke(.white.opacity(0.18), lineWidth: 3)
                Circle().trim(from: 0, to: min(1, max(0, episode.progress)))
                    .stroke(champagne, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: episode.progress)
                Image(systemName: "arrow.down").font(.headline).foregroundStyle(champagne)
            }
        case "failed":
            Image(systemName: "exclamationmark.triangle.fill").font(.title2).foregroundStyle(.orange)
        case "searching":
            Circle().fill(.white.opacity(0.1)).overlay { ProgressView() }
        default:
            Circle().fill(.white.opacity(0.08)).overlay { Image(systemName: "clock").foregroundStyle(.white.opacity(0.68)) }
        }
    }
}
