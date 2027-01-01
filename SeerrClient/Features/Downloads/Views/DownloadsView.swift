// DownloadsView.swift
// SeerrClient
//
// Live download progress screen + reusable inline progress cards and Discover
// banner. Styled with native iOS 26 Liquid Glass and fluid adaptive grids for
// iPhone Duo (1-column on 5.4" outer screen, 2-column on unfolded 7.6" inner).

import SwiftUI

// MARK: - DownloadsView

struct DownloadsView: View {

    @Environment(DownloadMonitor.self) private var monitor
    @Environment(JellyfinService.self) private var jellyfin
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var playingItem: JellyfinItem?
    @State private var playNowTarget: (title: String, url: URL, hash: String, tmdbId: Int?, mediaType: String, durationSeconds: Double?, resumeSeconds: Double?)?

    private var gridColumns: [GridItem] {
        if horizontalSizeClass == .regular {
            return [
                GridItem(.flexible(minimum: 280), spacing: 14),
                GridItem(.flexible(minimum: 280), spacing: 14)
            ]
        }
        return [GridItem(.flexible())]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if !monitor.activeDownloads.isEmpty {
                    activeSection
                }
                if !monitor.queuedRequests.isEmpty || !monitor.pendingDownloads.isEmpty {
                    queuedSection
                }
                if monitor.activeDownloads.isEmpty && monitor.queuedRequests.isEmpty && monitor.pendingDownloads.isEmpty {
                    Text("No active downloads")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 48)
                }
            }
            .padding()
        }
        .navigationTitle("Downloads")
        .task {
            await monitor.refreshNow()
        }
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
                    playNowMediaType: target.mediaType,
                    isGuestPlayback: true
                )
            }
        }
    }

    // MARK: - Active Downloads

    @ViewBuilder
    private var activeSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Downloading", systemImage: "arrow.down.circle.fill")
                    .font(.title3.bold())
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.primary)

                Spacer()

                if !monitor.activeDownloads.isEmpty {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(.green)
                            .frame(width: 7, height: 7)
                        Text("\(monitor.activeDownloads.count) active")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.blue)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .liquidGlassPill(tint: .blue, interactive: false)
                }
            }

            AdaptiveGlassGroup(spacing: 14) {
                LazyVGrid(columns: gridColumns, spacing: 14) {
                    ForEach(monitor.activeDownloads) { entry in
                        let pn = PlayNowService.shared.match(
                            releaseTitle: entry.item.title,
                            mediaTitle: entry.title,
                            size: entry.item.size
                        )
                        DownloadProgressCardView(
                            entry: entry,
                            playNow: pn,
                            onPlayNow: {
                                if let pn, let url = PlayNowService.shared.streamURL(for: pn, jellyfin: jellyfin) {
                                    let saved = PlayNowService.shared.savedProgressFor(hash: pn.hash, tmdbId: entry.tmdbID, title: entry.title)
                                    playNowTarget = (
                                        title: entry.title,
                                        url: url,
                                        hash: pn.hash,
                                        tmdbId: entry.tmdbID,
                                        mediaType: entry.mediaType.rawValue,
                                        durationSeconds: pn.durationSeconds,
                                        resumeSeconds: (saved?.positionSeconds ?? 0) > 15 ? saved?.positionSeconds : nil
                                    )
                                }
                            }
                        )
                    }
                }
            }
        }
    }

    // MARK: - Searching / Queued

    @ViewBuilder
    private var queuedSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Queued", systemImage: "clock.arrow.circlepath")
                .font(.title3.bold())

            AdaptiveGlassGroup(spacing: 12) {
                LazyVGrid(columns: gridColumns, spacing: 12) {
                    ForEach(monitor.pendingDownloads) { pending in
                        HStack(spacing: 12) {
                            ProgressView()
                            VStack(alignment: .leading, spacing: 4) {
                                Text(pending.displayTitle)
                                    .font(.subheadline.weight(.semibold))
                                Text("Finding best quality…")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(12)
                        .liquidGlassCard(cornerRadius: 16, interactive: false)
                    }
                    ForEach(monitor.queuedRequests, id: \.id) { req in
                        let mediaType = req.inferredMediaType ?? .movie
                        let meta = monitor.metadata(for: req.media?.tmdbId, mediaType: mediaType)
                        NavigationLink(value: RequestNavDestination(requestID: req.id)) {
                            HStack(spacing: 12) {
                                posterImage(path: meta?.posterPath, width: 46, height: 69)

                                VStack(alignment: .leading, spacing: 4) {
                                    Text(meta?.title ?? RequestPresentation.title(for: req, preferredTitle: nil, explicitType: mediaType))
                                        .font(.subheadline.weight(.semibold))
                                        .lineLimit(2)

                                    let isStuck: Bool = {
                                        guard let created = req.createdAt else { return false }
                                        let fmt = ISO8601DateFormatter()
                                        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                                        let date = fmt.date(from: created) ?? ISO8601DateFormatter().date(from: created)
                                        guard let date else { return false }
                                        return Date().timeIntervalSince(date) > 45
                                    }()
                                    if isStuck {
                                        Label("Not available in HD yet", systemImage: "exclamationmark.triangle.fill")
                                            .font(.caption)
                                            .foregroundStyle(.orange)
                                    } else {
                                        HStack(spacing: 6) {
                                            ProgressView()
                                                .scaleEffect(0.7)
                                            Text("Finding best quality…")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(12)
                            .liquidGlassCard(cornerRadius: 16, interactive: true)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: - Ready to Watch

    @ViewBuilder
    private var readyToWatchSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Ready to Watch", systemImage: "play.tv.fill")
                    .font(.title3.bold())
                    .symbolRenderingMode(.hierarchical)

                Spacer()
            }

            AdaptiveGlassGroup(spacing: 12) {
                LazyVGrid(columns: gridColumns, spacing: 12) {
                    ForEach(monitor.recentCompleted) { entry in
                        let jellyfinMatch = entry.tmdbID.flatMap { jellyfin.findItem(tmdbId: $0, mediaType: entry.mediaType) }
                        HStack(spacing: 12) {
                            posterImage(
                                path: entry.posterPath,
                                fallbackURL: jellyfinMatch.flatMap { jellyfin.primaryImageURL(for: $0.id, maxWidth: 200) },
                                width: 48,
                                height: 72
                            )

                            VStack(alignment: .leading, spacing: 5) {
                                Text(jellyfinMatch?.name ?? entry.title)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(2)

                                HStack(spacing: 6) {
                                    Label("Available", systemImage: "checkmark.circle.fill")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.green)

                                    if entry.is4K {
                                        Text("4K")
                                            .font(.caption2.weight(.bold))
                                            .foregroundStyle(.blue)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .liquidGlassPill(tint: .blue, interactive: false)
                                    }
                                }
                            }

                            Spacer(minLength: 0)

                            Button {
                                if let match = jellyfinMatch, match.isMovie {
                                    playingItem = match
                                } else {
                                    NotificationManager.shared.openInfuseApp()
                                }
                            } label: {
                                Image(systemName: "play.fill")
                                    .font(.subheadline)
                                    .frame(width: 34, height: 34)
                            }
                            .liquidGlassProminentButton(tint: .blue)
                            .clipShape(Circle())
                            .accessibilityLabel("Play \(entry.title)")
                        }
                        .padding(12)
                        .liquidGlassCard(cornerRadius: 16)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func posterImage(path: String?, fallbackURL: URL? = nil, width: CGFloat, height: CGFloat) -> some View {
        AsyncImage(url: TMDBImageURL.poster(path: path, size: .w185) ?? fallbackURL) { phase in
            switch phase {
            case .success(let image):
                image.resizable().aspectRatio(contentMode: .fill)
            default:
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(.systemGray5))
                    .overlay {
                        Image(systemName: "film")
                            .foregroundStyle(.secondary)
                    }
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

// MARK: - DownloadProgressCardView

/// Sleek iOS 26 Liquid Glass card showing live download percentage, progress bar, size, and ETA.
struct DownloadProgressCardView: View {
    let entry: ActiveDownloadEntry
    var playNow: PlayNowItem? = nil
    var onPlayNow: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            AsyncImage(url: TMDBImageURL.poster(path: entry.posterPath, size: .w185)) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().aspectRatio(contentMode: .fill)
                default:
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(.systemGray5))
                        .overlay {
                            Image(systemName: "arrow.down.circle")
                                .font(.title3)
                                .foregroundStyle(.secondary)
                        }
                }
            }
            .frame(width: 64, height: 96)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .shadow(color: .black.opacity(0.18), radius: 6, y: 3)

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 6) {
                    Text(entry.title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(2)

                    Spacer(minLength: 4)

                    Text(entry.exactPercentageText)
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(entry.isStalled ? .orange : .blue)
                }

                HStack(spacing: 6) {
                    if let epCode = entry.item.episode?.shortCode {
                        Text(epCode)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(Color(red: 0.90, green: 0.72, blue: 0.36))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .liquidGlassPill(tint: Color(red: 0.90, green: 0.72, blue: 0.36), interactive: false)
                    }

                    if entry.is4K {
                        Text("4K")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.blue)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .liquidGlassPill(tint: .blue, interactive: false)
                    }

                    if let speed = entry.formattedSpeed {
                        Text(speed)
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.green)
                    } else {
                        Text(entry.isStalled ? "Paused" : entry.item.friendlyStatus)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(entry.isStalled ? Color.orange : Color.secondary)
                    }
                }

                // Progress bar with Xbox-style "Ready to Start" threshold marker
                GeometryReader { geo in
                    let pct = min(max(entry.effectiveProgress, 0), 1)
                    let threshold = min(max(playNow?.readyThreshold ?? 0, 0), 0.98)
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(0.12))
                            .frame(height: 6)
                        Capsule()
                            .fill(playNow?.readyToStart == true ? Color.green : (entry.isStalled ? Color.orange : Color.blue))
                            .frame(width: max(6, geo.size.width * pct), height: 6)
                            .animation(.easeInOut(duration: 0.35), value: pct)
                        if let playNow, threshold > 0.01 && threshold < 0.95 {
                            Capsule()
                                .fill(playNow.readyToStart ? Color.green : Color.white)
                                .frame(width: 2.5, height: 12)
                                .offset(x: geo.size.width * threshold)
                                .shadow(color: .black.opacity(0.45), radius: 2)
                        }
                    }
                    .frame(height: 12)
                }
                .frame(height: 12)

                HStack {
                    if let sizeText = entry.item.formattedSizeProgress {
                        Text(sizeText)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let eta = entry.formattedAccurateETA {
                        Label(eta, systemImage: entry.isStalled ? "exclamationmark.triangle" : "clock")
                            .font(.caption2.weight(.medium).monospacedDigit())
                            .foregroundStyle(entry.isStalled ? Color.orange : Color.secondary)
                    }
                }

                if let playNow {
                    if playNow.readyToStart, let onPlayNow {
                        Button(action: onPlayNow) {
                            Label("Play Now (While Downloading)", systemImage: "play.fill")
                                .font(.caption.weight(.bold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .liquidGlassProminentButton(tint: .green)
                    } else if playNow.readyThreshold < 0.96 {
                        HStack(spacing: 5) {
                            Image(systemName: "bolt.fill")
                                .font(.caption2)
                                .foregroundStyle(.blue)
                            let contigPct = String(format: "%.1f", (playNow.contiguousProgress) * 100)
                            if let cd = playNow.readyCountdownText {
                                Text("Start buffer \(contigPct)% / \(playNow.thresholdPercentText) (\(cd))")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("Start buffer \(contigPct)% / \(playNow.thresholdPercentText)")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .padding(14)
        .liquidGlassCard(cornerRadius: 20, tint: .blue.opacity(0.25), interactive: true)
    }
}

// MARK: - InlineDownloadProgressStrip

/// Compact Liquid Glass progress strip embedded inside Request cards and Media Detail screens.
struct InlineDownloadProgressStrip: View {
    let items: [DownloadingItem]
    var entries: [ActiveDownloadEntry] = []

    var body: some View {
        if let firstEntry = entries.first {
            let progress = entries.count == 1
                ? firstEntry.effectiveProgress
                : entries.map(\.effectiveProgress).reduce(0, +) / Double(entries.count)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: firstEntry.isStalled ? "exclamationmark.triangle.fill" : "arrow.down.circle.fill")
                        .font(.caption2)
                        .foregroundStyle(firstEntry.isStalled ? .orange : .blue)

                    if let speed = firstEntry.formattedSpeed {
                        Text(speed)
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.green)
                    } else {
                        Text(entries.count > 1 ? "Downloading \(entries.count) files" : (firstEntry.isStalled ? "Stalled" : firstEntry.item.friendlyStatus))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(firstEntry.isStalled ? .orange : .blue)
                    }

                    Spacer()

                    if let eta = firstEntry.formattedAccurateETA {
                        Text(eta)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    Text(firstEntry.exactPercentageText)
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(firstEntry.isStalled ? .orange : .blue)
                }

                ProgressView(value: progress)
                    .tint(firstEntry.isStalled ? .orange : .blue)
                    .animation(.easeInOut(duration: 0.35), value: progress)

                HStack {
                    if let sizeText = firstEntry.item.formattedSizeProgress {
                        Text(sizeText)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let seeds = firstEntry.seeders {
                        Text("\(seeds) seeds")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(11)
            .liquidGlassCard(cornerRadius: 14, tint: (firstEntry.isStalled ? Color.orange : Color.blue).opacity(0.22))
        } else if let first = items.first {
            let progress = items.count == 1
                ? first.progress
                : items.map(\.progress).reduce(0, +) / Double(items.count)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.caption2)
                        .foregroundStyle(.blue)

                    Text(items.count > 1 ? "Downloading \(items.count) files" : first.friendlyStatus)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.blue)

                    Spacer()

                    if let eta = first.formattedTimeLeft {
                        Text(eta)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    Text("\(Int((progress * 100).rounded()))%")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(.blue)
                }

                ProgressView(value: progress)
                    .tint(.blue)
                    .animation(.easeInOut(duration: 0.35), value: progress)

                if let sizeText = first.formattedSizeProgress {
                    Text(sizeText)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(11)
            .liquidGlassCard(cornerRadius: 14, tint: .blue.opacity(0.22))
        }
    }
}

// MARK: - LiveDownloadsBannerView

/// Sleek floating Liquid Glass banner on Discover showing live download progress at a glance.
struct LiveDownloadsBannerView: View {
    @Environment(DownloadMonitor.self) private var monitor
    var onTap: () -> Void

    var body: some View {
        if let first = monitor.activeDownloads.first {
            Button(action: onTap) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.down.circle.fill")
                            .foregroundStyle(.blue)

                        Text(
                            monitor.activeDownloads.count == 1
                                ? "Downloading: \(first.title)"
                                : "Downloading \(monitor.activeDownloads.count) titles · \(first.title)"
                        )
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                        Spacer()

                        Text(first.exactPercentageText)
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .foregroundStyle(first.isStalled ? .orange : .blue)

                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }

                    ProgressView(value: first.effectiveProgress)
                        .tint(first.isStalled ? .orange : .blue)
                        .animation(.easeInOut(duration: 0.35), value: first.effectiveProgress)

                    if first.formattedSpeed != nil || first.formattedAccurateETA != nil {
                        HStack {
                            if let speed = first.formattedSpeed {
                                Text(speed)
                                    .font(.caption2.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(.green)
                            }
                            Spacer()
                            if let eta = first.formattedAccurateETA {
                                Text(eta)
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .padding(14)
                .liquidGlassCard(cornerRadius: 20, tint: .blue.opacity(0.25), interactive: true)
            }
            .buttonStyle(.plain)
            .padding(.horizontal)
        }
    }
}
