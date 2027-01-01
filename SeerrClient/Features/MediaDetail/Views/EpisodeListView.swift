// EpisodeListView.swift
// SeerrClient
//
// A 2-column grid of episodes for a given season. Used within TvShowDetailView
// to display episodes for the selected season.

import SwiftUI

// MARK: - EpisodeListView

/// 2-column grid of episodes for a season.
struct EpisodeListView: View {

    /// The season containing episodes to display.
    let season: Season
    /// Current loading state for the season.
    let loadState: SeasonLoadState
    var tmdbId: Int? = nil
    var tvdbId: Int? = nil
    var showTitle: String = ""

    @Environment(DownloadMonitor.self) private var monitor
    @State private var selectedEpisodeNumbers: Set<Int> = []
    @State private var isDownloading = false
    @State private var downloadMessage: String?

    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader
            if !selectedEpisodeNumbers.isEmpty, let tmdbId, let seasonNum = season.seasonNumber {
                HStack(spacing: 10) {
                    Button {
                        Task {
                            guard !isDownloading else { return }
                            isDownloading = true
                            downloadMessage = nil
                            let eps = selectedEpisodeNumbers.sorted().map { (seasonNumber: seasonNum, episodeNumber: $0) }
                            do {
                                try await PlayNowService.shared.downloadShow(
                                    tmdbId: tmdbId,
                                    tvdbId: tvdbId,
                                    title: showTitle,
                                    episodes: eps
                                )
                                let pendingIDs = Set(eps.map { episode in
                                    monitor.registerPendingDownload(
                                        title: showTitle,
                                        mediaType: .tv,
                                        tmdbID: tmdbId,
                                        episode: DownloadingEpisode(
                                            seasonNumber: episode.seasonNumber, episodeNumber: episode.episodeNumber
                                        )
                                    )
                                })
                                monitor.burstPollAfterRequest(pendingIDs: pendingIDs)
                                selectedEpisodeNumbers.removeAll()
                            } catch {
                                downloadMessage = error.localizedDescription
                            }
                            isDownloading = false
                        }
                    } label: {
                        if isDownloading {
                            HStack { ProgressView(); Text("Downloading…") }.frame(maxWidth: .infinity)
                        } else {
                            Label(
                                "Download \(selectedEpisodeNumbers.count) Episode\(selectedEpisodeNumbers.count == 1 ? "" : "s")",
                                systemImage: "arrow.down.circle.fill"
                            )
                            .frame(maxWidth: .infinity)
                        }
                    }
                    .liquidGlassProminentButton(tint: .blue)
                    .disabled(isDownloading)

                    Button("Clear") {
                        selectedEpisodeNumbers.removeAll()
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.horizontal)
            }
            if let downloadMessage {
                Text(downloadMessage)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
            }
            contentForState
        }
    }

    // MARK: - Header

    @ViewBuilder
    private var sectionHeader: some View {
        HStack {
            Text("Episodes")
                .font(.title3.bold())

            if let count = season.episodes?.count {
                Text("(\(count))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal)
    }

    // MARK: - Content

    @ViewBuilder
    private var contentForState: some View {
        switch loadState {
        case .loading:
            ProgressView("Loading episodes...")
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)

        case .loaded:
            if let episodes = season.episodes, !episodes.isEmpty {
                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(episodes, id: \.id) { episode in
                        let epNum = episode.episodeNumber ?? 0
                        let isSelected = selectedEpisodeNumbers.contains(epNum)
                        ZStack(alignment: .topTrailing) {
                            EpisodeCardView(episode: episode)
                            if let queued = PlayNowService.shared.tvQueues.first(where: { $0.tmdbId == tmdbId })?.episodes.first(where: {
                                $0.seasonNumber == season.seasonNumber && $0.episodeNumber == epNum && $0.status != "failed"
                            }) {
                                Text(queued.label).font(.caption.bold()).padding(8).background(.regularMaterial, in: Capsule())
                            } else if tmdbId != nil, epNum > 0 {
                                Button {
                                    if isSelected {
                                        selectedEpisodeNumbers.remove(epNum)
                                    } else {
                                        selectedEpisodeNumbers.insert(epNum)
                                    }
                                } label: {
                                    Image(systemName: isSelected ? "checkmark.circle.fill" : "plus.circle.fill")
                                        .font(.title3)
                                        .symbolRenderingMode(.palette)
                                        .foregroundStyle(.white, isSelected ? Color.blue : Color.black.opacity(0.65))
                                        .padding(6)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(isSelected ? "Deselect Episode \(epNum)" : "Select Episode \(epNum) to Download")
                            }
                        }
                    }
                }
                .padding(.horizontal)
            } else {
                Text("No episodes available.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding()
            }

        case .error(let message):
            VStack(spacing: 8) {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding()

        case .idle:
            EmptyView()
        }
    }
}
