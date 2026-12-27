// SeerrClientApp.swift
// SeerrClient
//
// App entry point. Bootstraps shared AppState, ServerStore, DownloadMonitor,
// RequestPreferencesStore, NotificationManager, and BGAppRefreshTask handling.

import BackgroundTasks
import SwiftUI

// MARK: - App Entry Point

@main
struct SeerrClientApp: App {

    // MARK: - Shared State

    @State private var serverStore: ServerStore
    @State private var appState: AppState
    @State private var downloadMonitor: DownloadMonitor
    @State private var requestPreferences: RequestPreferencesStore
    @State private var jellyfinService: JellyfinService
    @State private var qbitService: QBittorrentService
    @State private var routeManager: NetworkRouteManager
    @State private var sharePlayManager: SharePlayManager
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let store = ServerStore()
        _serverStore = State(initialValue: store)
        let state = AppState(serverStore: store)
        let uiTestConfiguration = UITestLaunchConfiguration.current

        if uiTestConfiguration.isEnabled {
            UITestAppBootstrapper.configureIfNeeded(appState: state, serverStore: store)
        } else if let defaultServer = store.defaultServer {
            // Auto-open directly into the default/last-used server on launch.
            state.selectServer(defaultServer)
        }
        _appState = State(initialValue: state)
        _downloadMonitor = State(initialValue: DownloadMonitor())
        _requestPreferences = State(initialValue: RequestPreferencesStore.shared)
        _jellyfinService = State(initialValue: JellyfinService.shared)
        _qbitService = State(initialValue: QBittorrentService.shared)
        _routeManager = State(initialValue: NetworkRouteManager.shared)
        _sharePlayManager = State(initialValue: SharePlayManager.shared)

        if !uiTestConfiguration.isEnabled {
            NotificationManager.shared.configure()
        }
    }

    // MARK: - Scene

    var body: some Scene {
        let monitor = downloadMonitor
        WindowGroup {
            ContentView()
                .environment(appState)
                .environment(serverStore)
                .environment(downloadMonitor)
                .environment(requestPreferences)
                .environment(jellyfinService)
                .environment(qbitService)
                .environment(routeManager)
                .environment(sharePlayManager)
                .onAppear {
                    downloadMonitor.attach(appState: appState)
                    routeManager.attach(appState: appState, jellyfin: jellyfinService)
                    sharePlayManager.startListening()
                }
                .onChange(of: scenePhase) { _, newPhase in
                    switch newPhase {
                    case .active:
                        routeManager.scheduleResolve()
                        downloadMonitor.startPollingIfNeeded()
                        Task { await downloadMonitor.refreshNow() }
                    case .background:
                        NotificationManager.shared.scheduleBackgroundRefresh()
                    default:
                        break
                    }
                }
        }
        .backgroundTask(.appRefresh(NotificationManager.backgroundRefreshTaskID)) {
            await MainActor.run {
                NotificationManager.shared.scheduleBackgroundRefresh()
            }
            _ = await monitor.refreshNow()
        }
    }
}
