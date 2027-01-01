import SwiftUI

// MARK: - Downloads Tab

struct TVDownloadsTab: View {
    @Environment(TVSeerrService.self) private var seerr
    @Environment(JellyfinService.self) private var jellyfin

    var body: some View {
        ScrollView {
            let groups = seerr.groupedDownloads
            VStack(alignment: .leading, spacing: 32) {
                if groups.isEmpty {
                    TVEmptyState(title: "No Downloads", systemImage: "arrow.down.circle",
                                 message: "Movies and shows you add appear here while they download.")
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 240, maximum: 260), spacing: 40)], spacing: 56) {
                    ForEach(groups) { DownloadPoster(group: $0) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, tvMargin).padding(.vertical, 54)
        }
        .ignoresSafeArea(edges: .horizontal)
        .scrollClipDisabled()
        .background(tvObsidianBackground.ignoresSafeArea())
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
        .padding(.top, 40)
        .background(tvObsidianBackground.ignoresSafeArea())
    }
}
