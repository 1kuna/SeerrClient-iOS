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
    private var groups: [GroupedDownload] { monitor.groupedDownloads }
    private var queued: [MediaRequest] {
        let active = groups
        var seen = Set<String>()
        return monitor.queuedRequests.filter { request in
            guard let id = request.media?.tmdbId else { return true }
            let tv = request.inferredMediaType == .tv
            return !active.contains { $0.tmdbId == id && $0.isTV == tv }
                && seen.insert("\(tv)-\(id)").inserted
        }
    }

    private var pending: [PendingDownload] {
        let active = groups
        var seen = Set<String>()
        return monitor.pendingDownloads.filter { entry in
            !active.contains { $0.tmdbId == entry.tmdbID && $0.isTV == (entry.mediaType == .tv) }
                && seen.insert("\(entry.mediaType.rawValue)-\(entry.tmdbID)").inserted
        }
    }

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
                if !groups.isEmpty {
                    activeSection
                }
                if !queued.isEmpty || !pending.isEmpty {
                    queuedSection
                }
                if groups.isEmpty && queued.isEmpty && pending.isEmpty {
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
    }

    private var activeSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Downloading").font(.title2.bold())
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 145, maximum: 230), spacing: 18)], spacing: 24) {
                ForEach(groups) { DownloadPoster(group: $0) }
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
                    ForEach(pending) { pending in
                        HStack(spacing: 12) {
                            ProgressView()
                            VStack(alignment: .leading, spacing: 4) {
                                Text(pending.title)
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
                    ForEach(queued, id: \.id) { req in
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
        let groups = monitor.groupedDownloads
        if let first = groups.first {
            Button(action: onTap) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.down.circle.fill")
                            .foregroundStyle(.blue)

                        Text(
                            groups.count == 1
                                ? "Downloading: \(first.title)"
                                : "Downloading \(groups.count) titles · \(first.title)"
                        )
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                        Spacer()

                        Text(first.summary)
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .foregroundStyle(.blue)

                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }

                    ProgressView(value: first.progress)
                        .tint(.blue)
                        .animation(.easeInOut(duration: 0.35), value: first.progress)

                }
                .padding(14)
                .liquidGlassCard(cornerRadius: 20, tint: .blue.opacity(0.25), interactive: true)
            }
            .buttonStyle(.plain)
            .padding(.horizontal)
        }
    }
}
