import SwiftUI

// MARK: - Downloads Tab

struct TVDownloadsTab: View {
    @Environment(TVSeerrService.self) private var seerr
    @Environment(JellyfinService.self) private var jellyfin
    @State private var playNowTarget: (title: String, url: URL, hash: String, tmdbId: Int?, mediaType: String, durationSeconds: Double?, resumeSeconds: Double?)?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                Text("Downloads")
                    .font(.title2.bold())

                let items = UnifiedDownload.merge(seerr.activeDownloads)
                if items.isEmpty {
                    Text("No active downloads")
                        .foregroundStyle(.secondary)
                        .padding(.top, 60)
                } else {
                    ForEach(items) { dl in
                        let pct = min(max(dl.progress, 0), 1)
                        let pn = dl.playNow
                        VStack(alignment: .leading, spacing: 14) {
                            HStack {
                                Text(dl.title)
                                    .font(.headline)
                                    .lineLimit(1)
                                Spacer()
                                Text(String(format: "%.1f%%", pct * 100))
                                    .font(.headline.monospacedDigit())
                                    .foregroundStyle(pn?.readyToStart == true ? .green : .blue)
                            }
                            ProgressView(value: pct)
                                .tint(pn?.readyToStart == true ? .green : .blue)
                                .animation(.easeInOut(duration: 0.35), value: pct)

                            HStack(spacing: 16) {
                                if let sp = dl.formattedSpeed {
                                    Text(sp)
                                        .font(.callout.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                if let eta = dl.formattedETA {
                                    Text(eta)
                                        .font(.callout.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if let pn {
                                    if pn.readyToStart, let url = PlayNowService.shared.streamURL(for: pn, jellyfin: jellyfin) {
                                        Button {
                                            let saved = PlayNowService.shared.savedProgressFor(hash: pn.hash, title: dl.title)
                                            playNowTarget = (
                                                title: dl.title,
                                                url: url,
                                                hash: pn.hash,
                                                tmdbId: dl.tmdbId,
                                                mediaType: dl.mediaType ?? "movie",
                                                durationSeconds: pn.durationSeconds,
                                                resumeSeconds: (saved?.positionSeconds ?? 0) > 15 ? saved?.positionSeconds : nil
                                            )
                                        } label: {
                                            Label("Play Now", systemImage: "play.fill")
                                        }
                                        .buttonStyle(.borderedProminent)
                                    } else if pn.readyThreshold < 0.96 {
                                        let contigPct = String(format: "%.1f", pn.contiguousProgress * 100)
                                        Text("Start buffer \(contigPct)% / \(pn.thresholdPercentText)\(pn.readyCountdownText.map { " (\($0))" } ?? "")")
                                            .font(.callout)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        .padding(24)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
                    }
                }
            }
            .padding(60)
        }
        .background(tvObsidianBackground.ignoresSafeArea())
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

struct TVSettingsTab: View {
    @Environment(TVSeerrService.self) private var seerr
    @Environment(JellyfinService.self) private var jellyfin
    @Environment(NetworkRouteManager.self) private var routeManager
    @State private var showAdvanced = false
    @State private var qualityPreset: QualityPreset = QualityPreset.preferred
    @State private var preferHDR: Bool = QualityPreset.preferHDR

    var body: some View {
        List {
            Section("Playback & Downloads") {
                Picker("Default Download Quality", selection: $qualityPreset) {
                    ForEach(QualityPreset.allCases) { preset in
                        Text(preset.label).tag(preset)
                    }
                }
                .onChange(of: qualityPreset) { _, newValue in
                    QualityPreset.preferred = newValue
                }

                Toggle("Prefer 4K HDR on Apple TV", isOn: $preferHDR)
                    .onChange(of: preferHDR) { _, newValue in
                        QualityPreset.preferHDR = newValue
                        CineraServerClient.shared.syncDeviceHDR(preferHDR: newValue, jellyfin: jellyfin)
                    }
            }

            Section("Account") {
                if let user = jellyfin.username, !user.isEmpty {
                    HStack {
                        Text("Signed in as")
                        Spacer()
                        Text(user).foregroundStyle(.secondary)
                    }
                }
                Button("Sign Out", role: .destructive) {
                    seerr.signOut()
                    jellyfin.signOut()
                }
            }

            Section("Advanced") {
                Button(showAdvanced ? "Hide Server Details" : "Server Details") {
                    showAdvanced.toggle()
                }
                if showAdvanced {
                    HStack {
                        Text("Network")
                        Spacer()
                        Text(routeManager.activeRoute.rawValue).foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("Catalog Server")
                        Spacer()
                        Text(seerr.baseURL).foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("Media Server")
                        Spacer()
                        Text(jellyfin.normalizedBaseURL).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(40)
        .background(tvObsidianBackground.ignoresSafeArea())
    }
}
