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
