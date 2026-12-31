import SwiftUI

struct AboutSection: View {
    var body: some View {
        Section("About Cinera") {
            LabeledContent("Version", value: bundleValue(for: "CFBundleShortVersionString"))
            LabeledContent("Build", value: bundleValue(for: "CFBundleVersion"))
        }

        Section("Metadata") {
            if let url = URL(string: "https://www.themoviedb.org/") {
                Link("The Movie Database (TMDB)", destination: url)
            }
        }
    }

    private func bundleValue(for key: String) -> String {
        Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "—"
    }
}
