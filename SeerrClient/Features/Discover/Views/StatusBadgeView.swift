// StatusBadgeView.swift
// SeerrClient
//
// Translucent iOS 26 Liquid Glass status capsule overlaid on media cards
// and detail heroes.

import SwiftUI

// MARK: - StatusBadgeView

struct StatusBadgeView: View {

    let statusCode: Int?

    var body: some View {
        if let code = statusCode,
           let status = MediaStatusCode(rawValue: code),
           status.showsBadge {
            let tint = accentColor(for: status)
            HStack(spacing: 4) {
                Circle()
                    .fill(tint)
                    .frame(width: 6, height: 6)
                Text(status.label)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.primary)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .liquidGlassPill(tint: tint.opacity(0.32), interactive: false)
        }
    }

    // MARK: - Colors

    private func accentColor(for status: MediaStatusCode) -> Color {
        switch status {
        case .pending:              return Color(red: 0.96, green: 0.62, blue: 0.05)
        case .processing:           return Color(red: 0.58, green: 0.28, blue: 0.98)
        case .partiallyAvailable:   return Color(red: 0.58, green: 0.28, blue: 0.98)
        case .available:            return Color(red: 0.13, green: 0.78, blue: 0.36)
        default:                    return .clear
        }
    }
}

// MARK: - Previews

#Preview("All Statuses") {
    VStack(spacing: 12) {
        StatusBadgeView(statusCode: 2)
        StatusBadgeView(statusCode: 3)
        StatusBadgeView(statusCode: 4)
        StatusBadgeView(statusCode: 5)
        StatusBadgeView(statusCode: 1)
        StatusBadgeView(statusCode: nil)
    }
    .padding()
}
