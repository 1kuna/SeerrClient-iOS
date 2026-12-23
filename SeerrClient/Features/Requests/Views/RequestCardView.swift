// RequestCardView.swift
// SeerrClient
//
// Reusable Liquid Glass request row card with poster, metadata, status badge,
// 4K indicator, and inline live download progress bar when actively downloading.

import SwiftUI

// MARK: - RequestPresentation

enum RequestPresentation {
    static func statusTitle(for status: Int) -> String {
        switch status {
        case 1:
            return "Pending"
        case 2:
            return "Approved"
        case 3:
            return "Declined"
        default:
            return "Unknown"
        }
    }

    static func statusColor(for status: Int) -> Color {
        switch status {
        case 1:
            return .orange
        case 2:
            return .green
        case 3:
            return .red
        default:
            return .gray
        }
    }

    static func requesterName(for request: MediaRequest) -> String {
        request.requestedBy?.username
            ?? request.requestedBy?.plexUsername
            ?? request.requestedBy?.email
            ?? "User #\(request.requestedBy?.id ?? 0)"
    }

    static func mediaType(for request: MediaRequest, explicitType: MediaRequestMediaType?) -> MediaRequestMediaType? {
        if let explicitType {
            return explicitType
        }
        return request.inferredMediaType
    }

    static func mediaTypeLabel(for request: MediaRequest, explicitType: MediaRequestMediaType?) -> String {
        switch mediaType(for: request, explicitType: explicitType) {
        case .movie:
            return "Movie"
        case .tv:
            return "TV"
        case .none:
            return "Media"
        }
    }

    static func title(for request: MediaRequest, preferredTitle: String?, explicitType: MediaRequestMediaType?) -> String {
        if let preferredTitle, !preferredTitle.isEmpty {
            return preferredTitle
        }

        let mediaLabel = mediaTypeLabel(for: request, explicitType: explicitType)
        if let tmdbId = request.media?.tmdbId {
            return "\(mediaLabel) #\(tmdbId)"
        }

        return "Requested Media"
    }

    static func relativeDate(for request: MediaRequest) -> String {
        let relative = SeerrDateFormatter.relativeDate(request.createdAt)
        if relative != "Unknown" {
            return relative
        }
        return SeerrDateFormatter.displayDate(request.createdAt)
    }
}

// MARK: - RequestStatusBadgeView

struct RequestStatusBadgeView: View {
    let status: Int

    var body: some View {
        let color = RequestPresentation.statusColor(for: status)
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(RequestPresentation.statusTitle(for: status))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .liquidGlassPill(tint: color.opacity(0.28), interactive: false)
    }
}

// MARK: - RequestCardView

struct RequestCardView: View {
    let request: MediaRequest
    var title: String? = nil
    var posterPath: String? = nil
    var mediaType: MediaRequestMediaType? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                posterThumbnail

                VStack(alignment: .leading, spacing: 6) {
                    Text(RequestPresentation.title(for: request, preferredTitle: title, explicitType: mediaType))
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(2)

                    HStack(spacing: 6) {
                        Text(RequestPresentation.mediaTypeLabel(for: request, explicitType: mediaType))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)

                        if request.is4k == true {
                            Text("4K")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.blue)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .liquidGlassPill(tint: .blue.opacity(0.22), interactive: false)
                        }
                    }

                    Text("Requested by \(RequestPresentation.requesterName(for: request))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    HStack(spacing: 8) {
                        Text(RequestPresentation.relativeDate(for: request))
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        RequestStatusBadgeView(status: request.status)

                        if request.media?.status == 5 {
                            Label("Ready", systemImage: "checkmark.circle.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.green)
                        }
                    }
                }

                Spacer(minLength: 0)
            }

            if let downloads = request.media?.activeDownloads, !downloads.isEmpty {
                InlineDownloadProgressStrip(items: downloads)
            }
        }
        .padding(14)
        .liquidGlassCard(cornerRadius: 18, interactive: true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }

    // MARK: - Poster

    @ViewBuilder
    private var posterThumbnail: some View {
        AsyncImage(url: TMDBImageURL.poster(path: posterPath, size: .w185)) { phase in
            switch phase {
            case .success(let image):
                image
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            default:
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(.systemGray5))
                    .overlay {
                        Image(systemName: "film")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
            }
        }
        .frame(width: 60, height: 90)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - Accessibility

    private var accessibilityLabel: String {
        let labelTitle = RequestPresentation.title(for: request, preferredTitle: title, explicitType: mediaType)
        let type = RequestPresentation.mediaTypeLabel(for: request, explicitType: mediaType)
        let status = RequestPresentation.statusTitle(for: request.status)
        let requester = RequestPresentation.requesterName(for: request)
        let created = RequestPresentation.relativeDate(for: request)
        return "\(labelTitle), \(type), \(status), requested by \(requester), \(created)"
    }
}
