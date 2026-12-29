import SwiftUI

struct AboutSection: View {
    var body: some View {
        Section("About") {
            LabeledContent("Version", value: bundleValue(for: "CFBundleShortVersionString"))
            LabeledContent("Build", value: bundleValue(for: "CFBundleVersion"))
            if let url = URL(string: "https://seerrclient.dev/legal/privacy/") {
                Link("Privacy Policy", destination: url)
            }
        }

        Section("Documentation") {
            if let url = URL(string: "https://docs.seerr.dev/") {
                Link("Seerr Setup Guide", destination: url)
            }
        }

        Section("Acknowledgements") {
            if let url = URL(string: "https://github.com/seerr-team/seerr") {
                Link("Seerr", destination: url)
            }
            if let url = URL(string: "https://github.com/Fallenbagel/jellyseerr") {
                Link("Jellyseerr", destination: url)
            }
            if let url = URL(string: "https://github.com/sct/overseerr") {
                Link("Overseerr", destination: url)
            }
            if let url = URL(string: "https://www.themoviedb.org/") {
                Link("The Movie Database (TMDB)", destination: url)
            }
        }
    }

    private func bundleValue(for key: String) -> String {
        Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "—"
    }
}
