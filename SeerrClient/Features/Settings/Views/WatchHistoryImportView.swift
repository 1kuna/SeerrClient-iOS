import SwiftUI
import UniformTypeIdentifiers

struct WatchHistoryImportView: View {
    @Environment(JellyfinService.self) private var jellyfin
    @State private var provider: CineraImportProvider = .netflix
    @State private var pickingFile = false
    @State private var importing = false
    @State private var result: CineraImportResult?
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Source", selection: $provider) {
                ForEach(CineraImportProvider.allCases) { provider in
                    Text(provider.label).tag(provider)
                }
            }
            .disabled(importing)

            Button("Choose Export File…") { pickingFile = true }
                .disabled(importing)

            if importing {
                ProgressView("Importing watch history…")
            } else if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.secondary)
            } else if let result {
                Text(result.skipped == 0
                     ? "Imported \(result.imported)"
                     : "Imported \(result.imported) · \(result.skipped) duplicates")
                    .foregroundStyle(.secondary)
            }
        }
        .fileImporter(
            isPresented: $pickingFile,
            allowedContentTypes: [provider.isCSV ? .commaSeparatedText : .json],
            onCompletion: importFile
        )
    }

    private func importFile(_ selection: Result<URL, Error>) {
        let provider = self.provider
        importing = true
        result = nil
        errorMessage = nil
        Task {
            defer { importing = false }
            do {
                let url = try selection.get()
                let data = try await Task.detached(priority: .userInitiated) {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    return try Data(contentsOf: url)
                }.value
                let client = CineraServerClient.shared
                result = try await client.importHistory(provider: provider, data: data, jellyfin: jellyfin)
                Task { await client.refreshRecommendations(jellyfin: jellyfin) }
            } catch let error as CineraServerClient.RequestError {
                errorMessage = error.localizedDescription
            } catch {
                errorMessage = "The export could not be imported. Check the file and your connection, then try again."
            }
        }
    }
}
