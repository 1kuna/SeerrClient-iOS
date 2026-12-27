// CreateRequestView.swift
// SeerrClient
//
// Liquid Glass request sheet with front-and-center resolution/quality preset
// pills (defaulting to 4K Compact 5-15GB), TV season selection, and live
// DownloadMonitor + NotificationManager integration.

import SwiftUI

// MARK: - CreateRequestView

struct CreateRequestView: View {

    // MARK: - Dependencies

    @Environment(AppState.self) private var appState
    @Environment(DownloadMonitor.self) private var downloadMonitor
    @Environment(RequestPreferencesStore.self) private var preferences
    @Environment(\.dismiss) private var dismiss

    // MARK: - Input

    let mediaType: MediaRequestMediaType
    let mediaId: Int
    let tvdbId: Int?
    let seasons: [Season]?
    let mediaInfo: MediaInfo?
    let onSuccess: (@MainActor () -> Void)?
    let dismissOnSuccess: Bool

    // MARK: - State

    @State private var repository: RequestRepository?
    @State private var selectedPreset: QualityResolutionPreset = RequestPreferencesStore.shared.defaultPreset
    @State private var is4KServerSlot = false
    @State private var allSeasons = true
    @State private var selectedSeasonNumbers = Set<Int>()
    @State private var isSubmitting = false
    @State private var errorMessage: String?
    @State private var submitTask: Task<Void, Never>?
    @State private var qualityProfiles: [ServiceProfile] = []
    @State private var selectedProfileId: Int? = nil
    @State private var showAdvancedProfiles = false

    private let primaryPresets: [QualityResolutionPreset] = [.fourKCompact, .hd1080p, .fourKFull]

    // MARK: - Init

    init(
        mediaType: MediaRequestMediaType,
        mediaId: Int,
        tvdbId: Int? = nil,
        seasons: [Season]? = nil,
        mediaInfo: MediaInfo? = nil,
        dismissOnSuccess: Bool = true,
        onSuccess: (@MainActor () -> Void)? = nil
    ) {
        self.mediaType = mediaType
        self.mediaId = mediaId
        self.tvdbId = tvdbId
        self.seasons = seasons
        self.mediaInfo = mediaInfo
        self.dismissOnSuccess = dismissOnSuccess
        self.onSuccess = onSuccess
    }

    // MARK: - Body

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    resolutionPickerCard

                    if mediaType == .tv {
                        tvSeasonCard
                    }

                    if let errorMessage {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                            Text(errorMessage)
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .liquidGlassCard(cornerRadius: 14, tint: .red.opacity(0.2))
                    }

                    submitButton
                }
                .padding()
            }
            .navigationTitle("Request \(mediaType == .movie ? "Movie" : "TV Show")")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
            }
        }
        .task {
            guard repository == nil else { return }
            guard let client = appState.apiClient else { return }
            selectedPreset = preferences.defaultPreset
            let repo = RequestRepository(apiClient: client)
            repository = repo
            Task {
                do {
                    let profiles = try await mediaType == .movie
                        ? repo.fetchRadarrProfiles()
                        : repo.fetchSonarrProfiles()
                    qualityProfiles = profiles
                    applyPreset(selectedPreset, using: profiles)
                } catch {
                    AppLogger.warning("CreateRequestView: quality profiles fetch failed for \(mediaType.rawValue): \(error)")
                }
            }
        }
        .onAppear {
            if mediaType == .tv && !requestableSeasonNumbers.isEmpty && hasAnyRequestedOrAvailableSeasons {
                allSeasons = false
                if selectedSeasonNumbers.isEmpty {
                    selectedSeasonNumbers = Set(requestableSeasonNumbers)
                }
            }
        }
        .onDisappear {
            submitTask?.cancel()
        }
    }

    // MARK: - Resolution & Quality Card

    @ViewBuilder
    private var resolutionPickerCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Label("Resolution & Quality", systemImage: "4k.tv.fill")
                    .font(.headline)
                    .symbolRenderingMode(.hierarchical)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .layoutPriority(1)

                Spacer(minLength: 4)

                if let activeName = resolvedProfileName {
                    Text(activeName)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.blue)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .liquidGlassPill(tint: .blue.opacity(0.25), interactive: false)
                }
            }

            AdaptiveGlassGroup(spacing: 10) {
                HStack(spacing: 10) {
                    ForEach(primaryPresets) { preset in
                        let isSelected = selectedPreset == preset && !showAdvancedProfiles
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                showAdvancedProfiles = false
                                selectedPreset = preset
                                applyPreset(preset, using: qualityProfiles)
                            }
                        } label: {
                            VStack(spacing: 5) {
                                Image(systemName: preset.systemImage)
                                    .font(.title3)
                                    .frame(height: 26)
                                Text(preset.shortTitle)
                                    .font(.caption.weight(.bold))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                                Text(preset.badgeText)
                                    .font(.caption2)
                                    .foregroundStyle(isSelected ? .white.opacity(0.85) : .secondary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .padding(.vertical, 12)
                            .padding(.horizontal, 6)
                            .foregroundStyle(isSelected ? .white : .primary)
                            .liquidGlassCard(
                                cornerRadius: 16,
                                tint: isSelected ? .blue : nil,
                                interactive: true
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }

            Text(selectedPreset.subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if !qualityProfiles.isEmpty {
                DisclosureGroup("All Server Profiles & Options", isExpanded: $showAdvancedProfiles) {
                    VStack(alignment: .leading, spacing: 12) {
                        Picker("Quality Profile", selection: $selectedProfileId) {
                            Text("Server Default").tag(Optional<Int>.none)
                            ForEach(qualityProfiles, id: \.id) { profile in
                                Text(profile.name ?? "Profile \(profile.id ?? 0)")
                                    .tag(Optional(profile.id))
                            }
                        }
                        .pickerStyle(.menu)

                        Toggle("Use Separate 4K Seerr Slot", isOn: $is4KServerSlot)
                            .font(.subheadline)
                    }
                    .padding(.top, 8)
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .liquidGlassCard(cornerRadius: 22)
    }

    private var resolvedProfileName: String? {
        if let selectedProfileId,
           let matched = qualityProfiles.first(where: { $0.id == selectedProfileId })?.name {
            return matched
        }
        return selectedPreset.badgeText
    }

    private func applyPreset(_ preset: QualityResolutionPreset, using profiles: [ServiceProfile]) {
        if let match = preset.matchingProfile(in: profiles) {
            selectedProfileId = match.id
        } else {
            selectedProfileId = nil
        }
        // Keep standard Seerr slot so requests don't duplicate between HD and 4K slots
        // unless the user explicitly toggles the separate 4K slot in Advanced Options.
        is4KServerSlot = false
    }

    // MARK: - TV Seasons

    @ViewBuilder
    private var tvSeasonCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Seasons", systemImage: "rectangle.stack.fill")
                    .font(.headline)
                    .symbolRenderingMode(.hierarchical)
                Spacer()
                if !requestableSeasonNumbers.isEmpty {
                    let countText = allSeasons && !hasAnyRequestedOrAvailableSeasons
                        ? "All \(requestableSeasonNumbers.count)"
                        : "\(selectedSeasonNumbers.count) of \(requestableSeasonNumbers.count)"
                    Text(countText)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.blue)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .liquidGlassPill(tint: .blue.opacity(0.25), interactive: false)
                }
            }

            if requestableSeasonNumbers.isEmpty && hasAnyRequestedOrAvailableSeasons {
                Text("All seasons have already been requested or are available.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                if !hasAnyRequestedOrAvailableSeasons {
                    Picker("Season Scope", selection: $allSeasons) {
                        Text("All Seasons (\(requestableSeasonNumbers.count))").tag(true)
                        Text("Pick Seasons").tag(false)
                    }
                    .pickerStyle(.segmented)
                }

                if hasAnyRequestedOrAvailableSeasons || !allSeasons {
                    HStack(spacing: 8) {
                        Button {
                            selectedSeasonNumbers = Set(requestableSeasonNumbers)
                        } label: {
                            Label("Select All Missing (\(requestableSeasonNumbers.count))", systemImage: "checkmark.circle.fill")
                                .font(.caption.weight(.semibold))
                        }
                        .liquidGlassSecondaryButton()
                        .controlSize(.small)
                        .disabled(selectedSeasonNumbers.count == requestableSeasonNumbers.count)

                        if !selectedSeasonNumbers.isEmpty {
                            Button {
                                selectedSeasonNumbers.removeAll()
                            } label: {
                                Text("Clear")
                                    .font(.caption.weight(.semibold))
                            }
                            .liquidGlassSecondaryButton()
                            .controlSize(.small)
                        }
                    }

                    seasonListView
                }
            }
        }
        .padding(16)
        .liquidGlassCard(cornerRadius: 22)
    }

    @ViewBuilder
    private var seasonListView: some View {
        if availableSeasonNumbers.isEmpty {
            Text("No seasons available for selection.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else {
            VStack(spacing: 8) {
                ForEach(availableSeasonNumbers, id: \.self) { (seasonNumber: Int) in
                    let status = seasonStatus(for: seasonNumber)
                    Button {
                        if status == .requestable {
                            toggleSeason(seasonNumber)
                        }
                    } label: {
                        HStack {
                            Text("Season \(seasonNumber)")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(status == .requestable ? .primary : .secondary)
                            Spacer()
                            seasonStatusView(status: status, seasonNumber: seasonNumber)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(
                            selectedSeasonNumbers.contains(seasonNumber)
                                ? Color.accentColor.opacity(0.14)
                                : Color.primary.opacity(0.04),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(status != .requestable)
                }
            }
        }
    }

    @ViewBuilder
    private func seasonStatusView(status: SeasonAvailability, seasonNumber: Int) -> some View {
        switch status {
        case .available:
            Label("Available", systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
        case .partiallyAvailable:
            Label("Partial", systemImage: "circle.lefthalf.filled")
                .font(.caption)
                .foregroundStyle(.purple)
        case .requested:
            Label("Requested", systemImage: "arrow.triangle.2.circlepath")
                .font(.caption)
                .foregroundStyle(.purple)
        case .pending:
            Label("Pending", systemImage: "clock.fill")
                .font(.caption)
                .foregroundStyle(.orange)
        case .requestable:
            if selectedSeasonNumbers.contains(seasonNumber) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.tint)
            } else {
                Image(systemName: "circle")
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Submit Button

    @ViewBuilder
    private var submitButton: some View {
        Button {
            submitRequest()
        } label: {
            if isSubmitting {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Submitting…")
                }
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
            } else {
                Label("Request · \(resolvedProfileName ?? selectedPreset.shortTitle)", systemImage: "arrow.down.circle.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
            }
        }
        .liquidGlassProminentButton(tint: .blue)
        .disabled(isSubmitDisabled)
    }

    // MARK: - Season Status Logic

    private enum SeasonAvailability {
        case available
        case partiallyAvailable
        case requested
        case pending
        case requestable
    }

    private func seasonStatus(for seasonNumber: Int) -> SeasonAvailability {
        if let mediaSeasons = mediaInfo?.seasons {
            if let mediaSeason = mediaSeasons.first(where: { $0.seasonNumber == seasonNumber }) {
                switch mediaSeason.status {
                case 5: return .available
                case 4: return .partiallyAvailable
                default: break
                }
            }
        }

        if let requests = mediaInfo?.requests {
            for request in requests {
                guard request.status != 3 else { continue }
                if let seasonRequests = request.seasons {
                    if seasonRequests.contains(where: { $0.seasonNumber == seasonNumber }) {
                        return request.status == 1 ? .pending : .requested
                    }
                }
            }
        }

        return .requestable
    }

    private var hasAnyRequestedOrAvailableSeasons: Bool {
        availableSeasonNumbers.contains { seasonStatus(for: $0) != .requestable }
    }

    private var requestableSeasonNumbers: [Int] {
        availableSeasonNumbers.filter { seasonStatus(for: $0) == .requestable }
    }

    // MARK: - Helpers

    private var availableSeasonNumbers: [Int] {
        let numbers = (seasons ?? [])
            .compactMap { $0.seasonNumber }
            .filter { $0 > 0 }
        return Array(Set(numbers)).sorted()
    }

    private var isSubmitDisabled: Bool {
        if isSubmitting || repository == nil {
            return true
        }

        if mediaType == .tv {
            if tvdbId == nil {
                return true
            }
            if hasAnyRequestedOrAvailableSeasons {
                if selectedSeasonNumbers.isEmpty {
                    return true
                }
            } else if !allSeasons && selectedSeasonNumbers.isEmpty {
                return true
            }
            if requestableSeasonNumbers.isEmpty {
                return true
            }
        }

        return false
    }

    private func toggleSeason(_ season: Int) {
        if selectedSeasonNumbers.contains(season) {
            selectedSeasonNumbers.remove(season)
        } else {
            selectedSeasonNumbers.insert(season)
        }
    }

    private func submitRequest() {
        guard let repository else { return }

        if mediaType == .tv, tvdbId == nil {
            errorMessage = "TV requests require a TVDB identifier."
            return
        }

        let seasonsToRequest: [Int]?
        let requestAllSeasons: Bool?

        if mediaType == .tv {
            if hasAnyRequestedOrAvailableSeasons {
                let selected = selectedSeasonNumbers.sorted()
                if selected.isEmpty {
                    errorMessage = "Select at least one season to request."
                    return
                }
                seasonsToRequest = selected
                requestAllSeasons = false
            } else if allSeasons {
                seasonsToRequest = nil
                requestAllSeasons = true
            } else {
                let selected = selectedSeasonNumbers.sorted()
                if selected.isEmpty {
                    errorMessage = "Select at least one season, or choose All Seasons."
                    return
                }
                seasonsToRequest = selected
                requestAllSeasons = false
            }
        } else {
            seasonsToRequest = nil
            requestAllSeasons = nil
        }

        isSubmitting = true
        errorMessage = nil

        let requestBody = MediaRequestBody(
            mediaType: mediaType,
            mediaId: mediaId,
            tvdbId: mediaType == .tv ? tvdbId : nil,
            seasons: seasonsToRequest,
            seasonsAll: requestAllSeasons,
            is4k: is4KServerSlot,
            serverId: nil,
            profileId: selectedProfileId,
            rootFolder: nil,
            languageProfileId: nil,
            userId: nil
        )

        submitTask?.cancel()
        submitTask = Task { @MainActor in
            defer { isSubmitting = false }

            do {
                _ = try await repository.createRequest(body: requestBody)
                guard !Task.isCancelled else { return }
                Task { await downloadMonitor.refreshNow() }
                downloadMonitor.burstPollAfterRequest()
                AppLogger.info("CreateRequestView: request created for mediaID \(mediaId) type \(mediaType.rawValue) profile=\(String(describing: selectedProfileId))")

                // Gently prompt for notifications if enabled and not yet asked
                if preferences.notificationsEnabled && NotificationManager.shared.authorizationStatus == .notDetermined {
                    _ = await NotificationManager.shared.requestAuthorization()
                }
                Task { await downloadMonitor.refreshNow() }

                onSuccess?()
                if dismissOnSuccess {
                    dismiss()
                }
            } catch {
                guard !Task.isCancelled else { return }
                AppLogger.warning("CreateRequestView: failed to create request for mediaID \(mediaId): \(error)")
                errorMessage = mapError(error)
            }
        }
    }

    private func mapError(_ error: Error) -> String {
        if let apiError = error as? SeerrAPIError {
            switch apiError {
            case .unauthorized:
                return "Your session expired. Please sign in again."
            case .conflict(let message):
                return message ?? "A request already exists for this media."
            case .forbidden:
                return "You don't have permission to create this request."
            case .httpError(let statusCode, let message):
                if let message, !message.isEmpty {
                    return message
                }
                return "Server error (\(statusCode))."
            case .networkError:
                return "Unable to submit request. Check your connection."
            default:
                return "Unable to submit request right now."
            }
        }
        return "Unable to submit request right now."
    }
}
