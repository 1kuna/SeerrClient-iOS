import SwiftUI

// MARK: - Downloads Tab

struct MacDownloadsTab: View {
    @Environment(TVSeerrService.self) private var seerr
    @Environment(JellyfinService.self) private var jellyfin
    let onPlayNow: (MacPlaybackTarget) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Downloads")
                    .font(.largeTitle.bold())
                    .foregroundStyle(.white)

                let items = UnifiedDownload.merge(seerr.activeDownloads)
                if items.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "arrow.down.circle")
                            .font(.system(size: 40))
                            .foregroundStyle(.secondary)
                        Text("No Active Downloads")
                            .font(.headline)
                        Text("Add a movie or TV show from Discover or Search to start downloading.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 100)
                } else {
                    ForEach(items) { dl in
                        let pct = min(max(dl.progress, 0), 1)
                        let pn = dl.playNow
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text(dl.title)
                                    .font(.headline)
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Spacer()
                                Text(String(format: "%.1f%%", pct * 100))
                                    .font(.headline.monospacedDigit())
                                    .foregroundStyle(pn?.readyToStart == true ? .green : .blue)
                            }

                            ProgressView(value: pct)
                                .tint(pn?.readyToStart == true ? .green : .blue)
                                .animation(.easeInOut(duration: 0.35), value: pct)

                            HStack(spacing: 14) {
                                if let sp = dl.formattedSpeed {
                                    Text(sp)
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                if let eta = dl.formattedETA {
                                    Text(eta)
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if let pn {
                                    if pn.readyToStart, let url = PlayNowService.shared.streamURL(for: pn, jellyfin: jellyfin) {
                                        let saved = PlayNowService.shared.savedProgressFor(hash: pn.hash, title: dl.title)
                                        Button {
                                            let ticks = pn.durationSeconds.map { Int64($0 * 10_000_000) }
                                            let synthetic = JellyfinItem(id: "playnow", name: dl.title, type: "Movie", runTimeTicks: ticks)
                                            onPlayNow(MacPlaybackTarget(
                                                item: synthetic,
                                                initialResumeSeconds: (saved?.positionSeconds ?? 0) > 15 ? saved?.positionSeconds : nil,
                                                overrideDirectHLSURL: url,
                                                playNowHash: pn.hash,
                                                playNowTmdbId: dl.tmdbId,
                                                playNowMediaType: dl.mediaType ?? "movie",
                                                isGuestPlayback: true
                                            ))
                                        } label: {
                                            Label((saved?.positionSeconds ?? 0) > 15 ? "Resume Now" : "Play Now", systemImage: "play.fill")
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .controlSize(.small)
                                    } else if pn.readyThreshold < 0.96 {
                                        let contigPct = String(format: "%.1f", pn.contiguousProgress * 100)
                                        Text("Start buffer \(contigPct)% / \(pn.thresholdPercentText)\(pn.readyCountdownText.map { " (\($0))" } ?? "")")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        .padding(18)
                        .background(macCardSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(.white.opacity(0.08), lineWidth: 1)
                        )
                    }
                }
            }
            .padding(36)
        }
        .task {
            var tick = 0
            while !Task.isCancelled {
                await PlayNowService.shared.refresh(jellyfin: jellyfin)
                if tick % 3 == 0 {
                    await seerr.refreshDownloadsOnly()
                }
                tick += 1
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
}

// MARK: - Settings Tab

struct MacSettingsTab: View {
    @Environment(TVSeerrService.self) private var seerr
    @Environment(JellyfinService.self) private var jellyfin
    @Environment(NetworkRouteManager.self) private var routeManager
    @State private var showAdvanced = false
    @State private var qualityPreset: QualityPreset = QualityPreset.preferred
    @State private var preferHDR: Bool = QualityPreset.preferHDR

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("Settings")
                    .font(.largeTitle.bold())
                    .foregroundStyle(.white)

                VStack(alignment: .leading, spacing: 14) {
                    Text("Playback & Downloads")
                        .font(.headline)
                        .foregroundStyle(.white.opacity(0.85))

                    HStack {
                        Text("Default Quality")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Picker("", selection: $qualityPreset) {
                            ForEach(QualityPreset.allCases) { preset in
                                Text(preset.label).tag(preset)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 220)
                        .onChange(of: qualityPreset) { _, newValue in
                            QualityPreset.preferred = newValue
                        }
                    }

                    Divider().opacity(0.2)

                    Toggle("Prefer 4K HDR on this Mac", isOn: $preferHDR)
                        .onChange(of: preferHDR) { _, newValue in
                            QualityPreset.preferHDR = newValue
                            CineraServerClient.shared.syncDeviceHDR(preferHDR: newValue, jellyfin: jellyfin)
                        }
                }
                .padding(20)
                .background(macCardSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                VStack(alignment: .leading, spacing: 14) {
                    Text("Import Watch History")
                        .font(.headline)
                    WatchHistoryImportView()
                }
                .padding(20)
                .background(macCardSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                VStack(alignment: .leading, spacing: 14) {
                    Text("Account")
                        .font(.headline)
                        .foregroundStyle(.white.opacity(0.85))

                    HStack {
                        Text("Signed in as")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(jellyfin.username ?? seerr.username ?? "Connected")
                            .foregroundStyle(.white)
                    }

                    Divider().opacity(0.2)

                    Button("Sign Out", role: .destructive) {
                        seerr.signOut()
                        jellyfin.signOut()
                    }
                    .buttonStyle(.bordered)
                }
                .padding(20)
                .background(macCardSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                VStack(alignment: .leading, spacing: 14) {
                    Button {
                        withAnimation { showAdvanced.toggle() }
                    } label: {
                        HStack {
                            Text("Server Details")
                                .font(.headline)
                                .foregroundStyle(.white.opacity(0.85))
                            Spacer()
                            Image(systemName: showAdvanced ? "chevron.up" : "chevron.down")
                                .foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if showAdvanced {
                        Divider().opacity(0.2)
                        HStack {
                            Text("Network").foregroundStyle(.secondary)
                            Spacer()
                            Text(routeManager.activeRoute.rawValue)
                        }
                        HStack {
                            Text("Catalog Server").foregroundStyle(.secondary)
                            Spacer()
                            Text(seerr.baseURL).textSelection(.enabled)
                        }
                        HStack {
                            Text("Media Server").foregroundStyle(.secondary)
                            Spacer()
                            Text(jellyfin.normalizedBaseURL).textSelection(.enabled)
                        }
                    }
                }
                .padding(20)
                .background(macCardSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .frame(maxWidth: 640, alignment: .leading)
            .padding(36)
        }
    }
}
