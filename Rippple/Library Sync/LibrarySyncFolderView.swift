#if targetEnvironment(macCatalyst)
import SwiftUI

struct LibrarySyncFolderView: View {
    let folderID: UUID
    let navigation: LibrarySyncNavigation
    @ObservedObject var filter: LibrarySyncFilter

    @StateObject private var store = LibrarySyncStore()
    @State private var isConfirmingRemoval = false
    @State private var search = ""

    private var folder: LibrarySyncFolder? {
        snapshot.folders.first { $0.id == folderID }
    }

    private var snapshot: LibrarySyncManager.Snapshot {
        store.snapshot
    }

    var body: some View {
        RipppleForm {
            if let folder = folder {
                Section {
                    LibrarySyncInfoCell(symbol: "folder", title: String(localized: "About Scanned Folders"), paragraphs: [
                        "Rippple scans this folder and its sub-folders for video files (\(LibrarySyncFolderWatcher.videoExtensions.sorted().joined(separator: ", "))). Other files are ignored.",
                        String(localized: "Is a file not identified? Rename it with the movie title and year, or the show title, season and episode, like “Movie Title (2010).mkv” or “Show Title S01E02.mkv”. Rippple picks it up at the next scan.")
                    ])
                    Button("Remove Folder", role: .destructive) { isConfirmingRemoval = true }
                }

                Section {
                    if !folder.isReachable {
                        Label("This folder cannot be scanned. Is the drive connected?", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    } else if folder.files.isEmpty {
                        Text("No video files in this folder.").foregroundStyle(.secondary)
                    }
                    let files = visibleFiles(of: folder)
                    if files.isEmpty, !folder.files.isEmpty {
                        Text("No files match.").foregroundStyle(.secondary)
                    }
                    ForEach(files) { file in
                        row(for: file)
                    }
                } header: {
                    Text(folder.path).textCase(nil)
                }
            }
        }.contentMargins(.top, 6, for: .scrollContent)
            .searchable(text: $search, prompt: "Find a file, movie or episode")
            .alert("Remove this folder from Library Sync?", isPresented: $isConfirmingRemoval) {
                Button("Remove", role: .destructive) {
                    LibrarySyncManager.shared.removeFolder(folderID)
                    navigation.controller?.popViewController(animated: true)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(snapshot.mode == .addAndRemove
                    ? "The files stay on your Mac. Add and Remove takes this folder's movies and episodes out of your Trakt Library."
                    : "The files stay on your Mac and nothing is removed from your Trakt Library.")
            }
    }

    static func makeFilter(folderID: UUID) -> LibrarySyncFilter {
        let statuses: [LibrarySyncFile.Status] = [.synced, .notFound, .excluded, .pending, .failed]
        return LibrarySyncFilter(accessibilityLabel: String(localized: "Filter Files"), options: statuses.map { status in
            LibrarySyncFilter.Option(id: status.rawValue, title: LibrarySyncFolderView.label(for: status)) {
                LibrarySyncManager.shared.snapshot.folders.first { $0.id == folderID }?.files.filter { $0.status == status }.count ?? 0
            }
        })
    }

    private func visibleFiles(of folder: LibrarySyncFolder) -> [LibrarySyncFile] {
        let query = search.trimmingCharacters(in: .whitespaces)
        return folder.files.filter { file in
            guard !filter.hidden.contains(file.status.rawValue) else { return false }
            guard !query.isEmpty else { return true }
            return file.name.localizedCaseInsensitiveContains(query) || file.media.contains { $0.title.localizedCaseInsensitiveContains(query) }
        }
    }

    private func row(for file: LibrarySyncFile) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: symbol(for: file.status))
                .foregroundStyle(color(for: file.status))
                .accessibilityLabel(LibrarySyncFolderView.label(for: file.status))
                .help(LibrarySyncFolderView.label(for: file.status))
            VStack(alignment: .leading, spacing: 2) {
                Text(file.name)
                Text(subtitle(for: file)).font(.footnote).foregroundStyle(.secondary)
            }
            Spacer()
            if file.status == .excluded {
                Button("Include") {
                    LibrarySyncManager.shared.includeFile(named: file.name, in: folderID)
                }.buttonStyle(.borderless)
            }
        }.padding(.vertical, 6)
    }

    private func subtitle(for file: LibrarySyncFile) -> String {
        let titles = file.media.map(\.title).joined(separator: "\n")
        switch file.status {
        case .synced: return titles
        case .pending: return titles.isEmpty ? String(localized: "Waiting to be identified") : titles
        case .notFound, .failed, .excluded: return [titles, file.detail ?? LibrarySyncFolderView.label(for: file.status)].filter { !$0.isEmpty }.joined(separator: "\n")
        }
    }

    private func symbol(for status: LibrarySyncFile.Status) -> String {
        switch status {
        case .synced: return "checkmark.circle.fill"
        case .pending: return "clock.fill"
        case .notFound: return "questionmark.circle.fill"
        case .excluded: return "minus.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }

    private func color(for status: LibrarySyncFile.Status) -> Color {
        switch status {
        case .synced: return .green
        case .pending: return .purple
        case .excluded: return .blue
        case .notFound: return .orange
        case .failed: return .red
        }
    }

    private static func label(for status: LibrarySyncFile.Status) -> String {
        switch status {
        case .synced: return String(localized: "In your Trakt Library")
        case .pending: return String(localized: "Waiting")
        case .notFound: return String(localized: "Not found on Trakt")
        case .excluded: return String(localized: "Left out")
        case .failed: return String(localized: "Could not sync")
        }
    }
}
#endif
