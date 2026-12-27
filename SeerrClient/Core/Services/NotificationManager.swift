// NotificationManager.swift
// SeerrClient
//
// Manages local iOS notifications for download progress and availability alerts,
// foreground banner presentation, Infuse deep-link action handling, and
// BGAppRefreshTask scheduling so users get notified even when the app is closed.

import BackgroundTasks
import Foundation
import Observation
import UIKit
import UserNotifications

// MARK: - NotificationManager

@Observable
@MainActor
public final class NotificationManager: NSObject {

    public static let shared = NotificationManager()

    public nonisolated static let backgroundRefreshTaskID = "com.kuna.SeerrClient.refresh"
    public nonisolated static let availableCategoryID = "SEERR_MEDIA_AVAILABLE"
    public nonisolated static let openInfuseActionID = "SEERR_OPEN_INFUSE"

    public private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined
    public var lastNotificationError: String?

    private override init() {
        super.init()
    }

    /// Configures notification categories, delegate, and refreshes authorization state.
    public func configure() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self

        let openInfuse = UNNotificationAction(
            identifier: Self.openInfuseActionID,
            title: "Watch in Infuse",
            options: [.foreground]
        )
        let availableCategory = UNNotificationCategory(
            identifier: Self.availableCategoryID,
            actions: [openInfuse],
            intentIdentifiers: [],
            options: []
        )
        center.setNotificationCategories([availableCategory])

        Task {
            await refreshAuthorizationStatus()
        }
    }

    public func refreshAuthorizationStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        authorizationStatus = settings.authorizationStatus
    }

    @discardableResult
    public func requestAuthorization() async -> Bool {
        do {
            let granted = try await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound, .badge])
            await refreshAuthorizationStatus()
            lastNotificationError = nil
            return granted
        } catch {
            lastNotificationError = error.localizedDescription
            AppLogger.warning("NotificationManager: authorization failed — \(error)")
            return false
        }
    }

    /// Sends a local notification when a requested title starts downloading.
    public func notifyDownloadStarted(title: String, qualityLabel: String?, requestID: Int) {
        guard RequestPreferencesStore.shared.notificationsEnabled,
              RequestPreferencesStore.shared.notifyOnDownloadStart else { return }

        let content = UNMutableNotificationContent()
        content.title = "Downloading Started"
        if let qualityLabel, !qualityLabel.isEmpty {
            content.body = "\(title) (\(qualityLabel)) is now downloading on your NAS."
        } else {
            content.body = "\(title) is now downloading on your NAS."
        }
        content.sound = .default
        content.userInfo = ["requestID": requestID]

        schedule(identifier: "seerr-dl-start-\(requestID)", content: content)
    }

    /// Sends a local notification when a requested title finishes importing and is ready to watch.
    public func notifyMediaAvailable(title: String, isPartial: Bool, requestID: Int) {
        guard RequestPreferencesStore.shared.notificationsEnabled,
              RequestPreferencesStore.shared.notifyOnAvailable else { return }

        let content = UNMutableNotificationContent()
        content.title = isPartial ? "New Episodes Ready" : "Ready to Watch"
        content.body = "\(title) is now available in Jellyfin & Infuse."
        content.sound = .default
        content.categoryIdentifier = Self.availableCategoryID
        content.userInfo = ["requestID": requestID, "available": true]

        schedule(identifier: "seerr-avail-\(requestID)-\(isPartial ? "partial" : "full")", content: content)
    }

    /// Sends an immediate test notification so the user can confirm alerts work on device.
    public func sendTestNotification() async {
        if authorizationStatus == .notDetermined {
            _ = await requestAuthorization()
        }
        let content = UNMutableNotificationContent()
        content.title = "Seerr Alerts Active"
        content.body = "You'll be notified when 4K Compact downloads start and finish in Infuse."
        content.sound = .default
        content.categoryIdentifier = Self.availableCategoryID

        schedule(identifier: "seerr-test-\(UUID().uuidString)", content: content, delay: 1)
    }

    /// Schedules iOS Background App Refresh to poll Seerr for newly completed downloads.
    public func scheduleBackgroundRefresh() {
        guard RequestPreferencesStore.shared.notificationsEnabled else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.backgroundRefreshTaskID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        do {
            try BGTaskScheduler.shared.submit(request)
            AppLogger.debug("NotificationManager: scheduled BGAppRefreshTask")
        } catch {
            AppLogger.debug("NotificationManager: BGAppRefreshTask submit skipped — \(error.localizedDescription)")
        }
    }

    /// Attempts to open the Infuse iOS app directly.
    public func openInfuseApp() {
        guard let url = URL(string: "infuse://") else { return }
        UIApplication.shared.open(url)
    }

    private func schedule(identifier: String, content: UNMutableNotificationContent, delay: TimeInterval = 0.5) {
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(delay, 0.2), repeats: false)
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                AppLogger.warning("NotificationManager: failed to schedule \(identifier) — \(error)")
            }
        }
    }
}

// MARK: - UNUserNotificationCenterDelegate

extension NotificationManager: UNUserNotificationCenterDelegate {

    public nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }

    public nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        if response.actionIdentifier == Self.openInfuseActionID {
            await MainActor.run {
                NotificationManager.shared.openInfuseApp()
            }
        }
    }
}
