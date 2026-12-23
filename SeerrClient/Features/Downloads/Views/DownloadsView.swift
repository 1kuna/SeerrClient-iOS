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
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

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
                activeSection
                if !monitor.queuedRequests.isEmpty {
                    queuedSection
                }
                if !monitor.recentCompleted.isEmpty {
                    readyToWatchSection
                }
            }
            .padding()
        }
        .navigationTitle("Downloads")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await monitor.refreshNow() }
                } label: {
                    if monitor.isRefreshing {
                        ProgressView()
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .accessibilityLabel("Refresh Downloads")
            }
        }
        .refreshable {
            await monitor.refreshNow()
        }
        .task {
            await monitor.refreshNow()
        }
    }

    // MARK: - Active Downloads

    @ViewBuilder
    private var activeSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Active Queue", systemImage: "arrow.down.circle.fill")
                    .font(.title3.bold())
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.primary)

                Spacer()

                if !monitor.activeDownloads.isEmpty {
                    Text("\(monitor.activeDownloads.count) live")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.blue)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .liquidGlassPill(tint: .blue, interactive: false)
                }
            }

            if monitor.activeDownloads.isEmpty {
                HStack(spacing: 14) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.title2)
                        .foregroundStyle(.green)

                    VStack(alignment: .leading, spacing: 3) {
                        Text("All caught up")
                            .font(.headline)
                        Text("When you request a movie or show, live torrent progress and ETA appear right here.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(16)
                .liquidGlassCard(cornerRadius: 20)
            } else {
                AdaptiveGlassGroup(spacing: 14) {
                    LazyVGrid(columns: gridColumns, spacing: 14) {
                        ForEach(monitor.activeDownloads) { entry in
                            NavigationLink(value: RequestNavDestination(requestID: entry.requestID)) {
                                DownloadProgressCardView(entry: entry)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Searching / Queued

    @ViewBuilder
    private var queuedSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Searching & Queued", systemImage: "sparkle.magnifyingglass")
                .font(.title3.bold())

            AdaptiveGlassGroup(spacing: 12) {
                LazyVGrid(columns: gridColumns, spacing: 12) {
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

                                    HStack(spacing: 6) {
                                        ProgressView()
                                            .scaleEffect(0.7)
                                        Text("Searching indexers…")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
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
                Label("Ready in Infuse", systemImage: "play.tv.fill")
                    .font(.title3.bold())
                    .symbolRenderingMode(.hierarchical)

                Spacer()

                Button {
                    NotificationManager.shared.openInfuseApp()
                } label: {
                    Label("Open Infuse", systemImage: "arrow.up.right.square")
                        .font(.caption.weight(.semibold))
                }
                .liquidGlassSecondaryButton()
                .controlSize(.small)
            }

            AdaptiveGlassGroup(spacing: 12) {
                LazyVGrid(columns: gridColumns, spacing: 12) {
                    ForEach(monitor.recentCompleted) { entry in
                        HStack(spacing: 12) {
                            posterImage(path: entry.posterPath, width: 48, height: 72)

                            VStack(alignment: .leading, spacing: 5) {
                                Text(entry.title)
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
                                NotificationManager.shared.openInfuseApp()
                            } label: {
                                Image(systemName: "play.fill")
                                    .font(.subheadline)
                                    .frame(width: 34, height: 34)
                            }
                            .liquidGlassProminentButton(tint: .blue)
                            .clipShape(Circle())
                            .accessibilityLabel("Play \(entry.title) in Infuse")
                        }
                        .padding(12)
                        .liquidGlassCard(cornerRadius: 16)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func posterImage(path: String?, width: CGFloat, height: CGFloat) -> some View {
        AsyncImage(url: TMDBImageURL.poster(path: path, size: .w185)) { phase in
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

                    Text(entry.item.percentageText)
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(.blue)
                }

                HStack(spacing: 6) {
                    if let epCode = entry.item.episode?.shortCode {
                        Text(epCode)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.purple)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .liquidGlassPill(tint: .purple, interactive: false)
                    }

                    if entry.is4K {
                        Text("4K")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.blue)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .liquidGlassPill(tint: .blue, interactive: false)
                    }

                    Text(entry.item.friendlyStatus)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }

                ProgressView(value: entry.item.progress)
                    .tint(.blue)
                    .animation(.easeInOut(duration: 0.35), value: entry.item.progress)

                HStack {
                    if let sizeText = entry.item.formattedSizeProgress {
                        Text(sizeText)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let eta = entry.item.formattedTimeLeft {
                        Label(eta, systemImage: "clock")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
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

    var body: some View {
        if let first = items.first {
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

                        Text(first.item.percentageText)
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .foregroundStyle(.blue)

                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }

                    ProgressView(value: first.item.progress)
                        .tint(.blue)
                        .animation(.easeInOut(duration: 0.35), value: first.item.progress)
                }
                .padding(14)
                .liquidGlassCard(cornerRadius: 20, tint: .blue.opacity(0.25), interactive: true)
            }
            .buttonStyle(.plain)
            .padding(.horizontal)
        }
    }
}
