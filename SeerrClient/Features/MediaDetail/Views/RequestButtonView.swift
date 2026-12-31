// RequestButtonView.swift
// SeerrClient
//
// Liquid Glass status-aware request button with live inline download progress
// and 1-tap "Watch in Infuse" button when available.

import SwiftUI

// MARK: - RequestButtonView

struct RequestButtonView: View {

    let mediaInfo: MediaInfo?
    var isTvShow: Bool = false
    @Binding var showRequestSheet: Bool
    var onDirectRequest: (() -> Void)? = nil
    var isSubmittingDirectRequest: Bool = false
    var activeRequestId: Int? = nil
    var liveDownloads: [DownloadingItem] = []
    var liveEntries: [ActiveDownloadEntry] = []

    private var effectiveDownloads: [DownloadingItem] {
        if !liveEntries.isEmpty {
            return liveEntries.map(\.item)
        }
        let fromInfo = mediaInfo?.activeDownloads ?? []
        return !liveDownloads.isEmpty ? liveDownloads : fromInfo
    }

    var body: some View {
        let config = buttonConfig(for: mediaInfo?.status)

        AdaptiveGlassGroup(spacing: 10) {
            VStack(spacing: 10) {
                if !effectiveDownloads.isEmpty {
                    InlineDownloadProgressStrip(items: effectiveDownloads, entries: liveEntries)
                } else if mediaInfo?.status == 3 {
                    HStack(spacing: 10) {
                        ProgressView()
                            .scaleEffect(0.85)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Searching indexers & queuing download…")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text("Live progress will appear here automatically")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(12)
                    .liquidGlassCard(cornerRadius: 14, tint: .blue.opacity(0.18))
                }

                if mediaInfo?.status == 5 {
                    EmptyView()
                } else if isTvShow || (mediaInfo?.status != 3 && effectiveDownloads.isEmpty) {
                    Button {
                        if config.isActionable {
                            if let onDirectRequest, !isTvShow {
                                onDirectRequest()
                            } else {
                                showRequestSheet = true
                            }
                        }
                    } label: {
                        if isSubmittingDirectRequest {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text("Adding…")
                            }
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                        } else {
                            Label(config.label, systemImage: config.icon)
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                        }
                    }
                    .liquidGlassProminentButton(tint: config.tint)
                    .disabled(!config.isActionable || isSubmittingDirectRequest)
                    .accessibilityLabel(config.accessibilityLabel)
                }

                if let requestId = activeRequestId {
                    NavigationLink(value: RequestNavDestination(requestID: requestId)) {
                        Label("Manage Request", systemImage: "slider.horizontal.3")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                    }
                    .liquidGlassSecondaryButton()
                }
            }
        }
        .padding(.horizontal)
    }

    // MARK: - Button Configuration

    private struct ButtonConfig {
        let label: String
        let icon: String
        let tint: Color
        let isActionable: Bool
        let accessibilityLabel: String
    }

    private func buttonConfig(for status: Int?) -> ButtonConfig {
        guard let status else {
            return ButtonConfig(
                label: isTvShow ? "Get Show" : "Add to Library",
                icon: "plus.circle.fill",
                tint: Color(red: 0.90, green: 0.72, blue: 0.36),
                isActionable: true,
                accessibilityLabel: "Add to library"
            )
        }

        switch status {
        case 5:
            return ButtonConfig(
                label: "Available",
                icon: "checkmark.circle.fill",
                tint: .green,
                isActionable: false,
                accessibilityLabel: "Already available"
            )
        case 2:
            if isTvShow {
                return ButtonConfig(
                    label: "Request More",
                    icon: "plus.circle.fill",
                    tint: .blue,
                    isActionable: true,
                    accessibilityLabel: "Some seasons pending. Tap to request more."
                )
            }
            return ButtonConfig(
                label: "Pending",
                icon: "clock.fill",
                tint: .orange,
                isActionable: false,
                accessibilityLabel: "Request is pending approval"
            )
        case 3:
            if isTvShow {
                return ButtonConfig(
                    label: "Request More",
                    icon: "plus.circle.fill",
                    tint: .blue,
                    isActionable: true,
                    accessibilityLabel: "Some seasons requested. Tap to request more."
                )
            }
            return ButtonConfig(
                label: effectiveDownloads.isEmpty ? "Starting Download…" : "Downloading…",
                icon: effectiveDownloads.isEmpty ? "arrow.triangle.2.circlepath" : "arrow.down.circle.fill",
                tint: Color(red: 0.90, green: 0.72, blue: 0.36),
                isActionable: false,
                accessibilityLabel: "Download is in progress"
            )
        case 4:
            return ButtonConfig(
                label: "Request More",
                icon: "plus.circle.fill",
                tint: .blue,
                isActionable: true,
                accessibilityLabel: "Partially available. Tap to request remaining."
            )
        default:
            return ButtonConfig(
                label: isTvShow ? "Get Show" : "Add to Library",
                icon: "plus.circle.fill",
                tint: Color(red: 0.90, green: 0.72, blue: 0.36),
                isActionable: true,
                accessibilityLabel: "Add to library"
            )
        }
    }
}
