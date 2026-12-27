// PreferencesSections.swift
// SeerrClient
//
// Profile/Settings sections for Default Request Resolution (4K Compact 5-15GB)
// and Local Download/Availability Notifications.

import SwiftUI
import UserNotifications

// MARK: - RequestQualityPreferencesSection

struct RequestQualityPreferencesSection: View {
    @Bindable var preferences: RequestPreferencesStore

    var body: some View {
        Section {
            Picker("Default Resolution", selection: $preferences.defaultPreset) {
                ForEach(QualityResolutionPreset.allCases) { preset in
                    Text("\(preset.shortTitle) (\(preset.badgeText))")
                        .tag(preset)
                }
            }

            HStack(spacing: 10) {
                Image(systemName: preferences.defaultPreset.systemImage)
                    .foregroundStyle(.blue)
                Text(preferences.defaultPreset.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Request Quality")
        } footer: {
            Text("Pre-selected whenever you request a movie or TV show. You can still override resolution on any individual request.")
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
                Toggle("Notify when ready in Infuse", isOn: $preferences.notifyOnAvailable)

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
                Text("Notifications are disabled in iOS Settings. Enable them under Settings → Seerr → Notifications.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        } header: {
            Text("Notifications")
        } footer: {
            Text("Uses iOS Background App Refresh to check your NAS for newly downloaded titles and offers a 1-tap Watch in Infuse button.")
        }
        .task {
            await notificationManager.refreshAuthorizationStatus()
        }
    }
}

// MARK: - LiveDownloadTelemetrySection

struct LiveDownloadTelemetrySection: View {
    @Environment(AppState.self) private var appState
    @Bindable var qbit: QBittorrentService
    @State private var testResult: String?
    @State private var isTesting = false

    var body: some View {
        Section {
            Toggle(isOn: $qbit.enabled) {
                Label("Live Speed & Accurate ETA", systemImage: "gauge.with.dots.needle.67percent")
            }

            if qbit.enabled {
                TextField("http://192.168.0.64:8080", text: $qbit.serverURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)

                TextField("Username", text: $qbit.username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                SecureField("Password", text: $qbit.password)

                Button {
                    Task {
                        isTesting = true
                        let ok = await qbit.testConnection()
                        isTesting = false
                        testResult = ok ? "Connected" : (qbit.lastError ?? "Failed")
                    }
                } label: {
                    HStack {
                        Label("Test qBittorrent Connection", systemImage: "bolt.horizontal.circle")
                        Spacer()
                        if isTesting {
                            ProgressView()
                        } else if let testResult {
                            Text(testResult)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(testResult == "Connected" ? .green : .orange)
                        }
                    }
                }
            }
        } header: {
            Text("qBittorrent Live Telemetry")
        } footer: {
            Text("Optional: connects directly to qBittorrent on your NAS for exact 0.1% progress, live MB/s speed, accurate ETA, and seeder counts.")
        }
        .onAppear {
            qbit.prefillIfNeeded(fromSeerrBaseURL: appState.activeServer?.baseURL)
        }
    }
}

// MARK: - RemoteAccessPreferencesSection

struct RemoteAccessPreferencesSection: View {
    @Bindable var routeManager: NetworkRouteManager
    @Bindable var sharePlayManager: SharePlayManager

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
                TextField("LAN Seerr URL", text: $routeManager.localSeerrURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)

                TextField("Remote Funnel Seerr URL", text: $routeManager.remoteSeerrURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)

                TextField("LAN Jellyfin URL", text: $routeManager.localJellyfinURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)

                TextField("Remote Funnel Jellyfin URL", text: $routeManager.remoteJellyfinURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)

                Button {
                    Task { _ = await routeManager.resolveBestRoute() }
                } label: {
                    Label("Re-check Connection Now", systemImage: "antenna.radiowaves.left.and.right")
                }
            }

            SecureField("SharePlay Guest Token (Read-Only)", text: $sharePlayManager.guestStreamToken)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        } header: {
            Text("Away-From-Home & SharePlay")
        } footer: {
            Text("Uses fast Home LAN Wi-Fi when at home and automatically switches to Tailscale Funnel HTTPS when away. SharePlay lets FaceTime guests with the app stream remotely via Funnel.")
        }
    }
}
