// SearchFiltersView.swift
// SeerrClient
//
// Reusable Liquid Glass filter chip row for the Search screen.

import SwiftUI

// MARK: - SearchFilterChip

struct SearchFilterChip: View {

    let label: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.callout.weight(.semibold))
                .padding(.horizontal, 15)
                .padding(.vertical, 8)
                .foregroundStyle(isSelected ? .white : .primary)
                .liquidGlassPill(
                    tint: isSelected ? .accentColor : nil,
                    interactive: true
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(label) filter")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - SearchFiltersRow

struct SearchFiltersRow: View {

    let selectedType: SearchType
    let onSelect: (SearchType) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            AdaptiveGlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(SearchType.allCases, id: \.self) { type in
                        SearchFilterChip(
                            label: type.displayName,
                            isSelected: selectedType == type
                        ) {
                            withAnimation(.snappy(duration: 0.2)) {
                                onSelect(type)
                            }
                        }
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 2)
            }
        }
    }
}

// MARK: - Previews

#Preview("Filter Chips") {
    VStack(spacing: 20) {
        SearchFiltersRow(selectedType: .all) { _ in }
        SearchFiltersRow(selectedType: .movie) { _ in }
        SearchFiltersRow(selectedType: .person) { _ in }
    }
    .padding()
}
