// CastCarouselView.swift
// SeerrClient
//
// Horizontal scrolling carousel of cast members. Reuses CastCardView for each entry.

import SwiftUI

// MARK: - CastCarouselView

/// Horizontal carousel showing cast members.
struct CastCarouselView: View {

    /// The credits object containing cast and crew.
    let credits: Credits?

    var body: some View {
        let castList = credits?.cast ?? []
        if !castList.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Cast")
                    .font(.title3.bold())
                    .padding(.horizontal)

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(Array(castList.enumerated()), id: \.offset) { _, member in
                            CastCardView(cast: member)
                        }
                    }
                    .padding(.horizontal)
                }
            }
        }
    }
}
