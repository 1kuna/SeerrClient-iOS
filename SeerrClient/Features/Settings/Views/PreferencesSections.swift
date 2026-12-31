// PreferencesSections.swift
// SeerrClient
//
// Profile/Settings sections for Default Request Resolution (4K Compact 5-15GB)
// and Local Download/Availability Notifications.

import SwiftUI
import UserNotifications

// MARK: - RequestQualityPreferencesSection

struct RequestQualityPreferencesSection: View {
    @Environment(JellyfinService.self) private var jellyfin
    @Bindable var preferences: RequestPreferencesStore

    var body: some View {
        Section {
            Picker("Download Quality", selection: $preferences.defaultPreset) {
                ForEach(QualityResolutionPreset.allCases) { preset in
                    Text("\(preset.shortTitle) (\(preset.badgeText))")
                        .tag(preset)
                }
            }

            Toggle("Prefer 4K HDR on This Device", isOn: $preferences.preferHDR)
                .onChange(of: preferences.preferHDR) { _, newValue in
                    CineraServerClient.shared.syncDeviceHDR(preferHDR: newValue, jellyfin: jellyfin)
                }

            HStack(spacing: 10) {
                Image(systemName: preferences.defaultPreset.systemImage)
                    .foregroundStyle(.blue)
                Text(preferences.defaultPreset.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Playback & Downloads")
        } footer: {
            Text("Used automatically whenever you tap Add to Library while browsing. HDR preference is saved per device.")
        }
    }
}

// MARK: - NotificationPreferencesSection

struct NotificationPreferencesSection: View {
    @Bindable var preferences: RequestPreferencesStore
    @State private var notificationManager = NotificationManager.shared
    @State private var sentTestBanner = false

    var body: some View {
        Section {
            Toggle(isOn: Binding(
                get: { preferences.notificationsEnabled && notificationManager.authorizationStatus != .denied },
                set: { newValue in
                    preferences.notificationsEnabled = newValue
                    if newValue {
                        Task {
                            let granted = await notificationManager.requestAuthorization()
                            if granted {
                                notificationManager.scheduleBackgroundRefresh()
                            }
                        }
                    }
                }
            )) {
                Label("Download & Ready Alerts", systemImage: "bell.badge.fill")
            }

            if preferences.notificationsEnabled {
                Toggle("Notify when download starts", isOn: $preferences.notifyOnDownloadStart)
                Toggle("Notify when ready to watch", isOn: $preferences.notifyOnAvailable)

                Button {
                    Task {
                        await notificationManager.sendTestNotification()
                        sentTestBanner = true
                    }
                } label: {
                    HStack {
                        Label("Send Test Notification", systemImage: "paperplane.fill")
                        Spacer()
                        if sentTestBanner {
                            Text("Sent")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.green)
                        }
                    }
                }
            }

            if notificationManager.authorizationStatus == .denied {
                Text("Notifications are disabled in iOS Settings. Enable them under Settings → Cinera → Notifications.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        } header: {
            Text("Notifications")
        } footer: {
            Text("Uses Background App Refresh to notify you when newly downloaded titles are ready to watch in Cinera.")
        }
        .task {
            await notificationManager.refreshAuthorizationStatus()
        }
    }
}

// MARK: - RemoteAccessPreferencesSection

struct RemoteAccessPreferencesSection: View {
    @Bindable var routeManager: NetworkRouteManager

    var body: some View {
        Section {
            HStack {
                Label("Active Route", systemImage: routeManager.activeRoute.systemImage)
                Spacer()
                Text(routeManager.activeRoute.rawValue)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(routeManager.activeRoute == .lan ? .green : .blue)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .liquidGlassPill(
                        tint: (routeManager.activeRoute == .lan ? Color.green : Color.blue).opacity(0.22),
                        interactive: false
                    )
            }

            Toggle(isOn: $routeManager.autoSwitchEnabled) {
                Label("Auto-Switch LAN ↔ Funnel", systemImage: "arrow.triangle.2.circlepath")
            }

            if routeManager.autoSwitchEnabled {
                TextField("Local Discovery URL", text: $routeManager.localSeerrURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)

                TextField("Remote Discovery URL", text: $routeManager.remoteSeerrURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)

                TextField("Local Media URL", text: $routeManager.localJellyfinURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)

                TextField("Remote Media URL", text: $routeManager.remoteJellyfinURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)

                Button {
                    Task { _ = await routeManager.resolveBestRoute() }
                } label: {
                    Label("Re-check Connection Now", systemImage: "antenna.radiowaves.left.and.right")
                }
            }
        } header: {
            Text("Away-From-Home Access")
        } footer: {
            Text("Uses fast Home LAN Wi-Fi when at home and automatically switches to Tailscale Funnel HTTPS when away—no VPN toggle needed.")
        }
    }
}
