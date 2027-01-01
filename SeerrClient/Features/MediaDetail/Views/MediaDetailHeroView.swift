import SwiftUI

struct MediaDetailHeroView: View {

    /// Relative path to the backdrop image (from TMDB).
    let backdropPath: String?
    /// Relative path to the poster image (from TMDB).
    let posterPath: String?
    /// Optional media info for the status badge.
    let mediaInfo: MediaInfo?

    var body: some View {
        Color(.systemBackground)
            .aspectRatio(1.25, contentMode: .fit)
            .overlay {
                AsyncImage(url: TMDBImageURL.backdrop(path: backdropPath ?? posterPath, size: .w780)) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() }
                    else { Color.secondary.opacity(0.12) }
                }
            }
            .clipped()
            .overlay(LinearGradient(colors: [.clear, .clear, Color(.systemBackground)],
                                    startPoint: .top, endPoint: .bottom))
            .overlay(alignment: .bottomLeading) {
                StatusBadgeView(statusCode: mediaInfo?.status).padding(.horizontal)
            }
    }
}
