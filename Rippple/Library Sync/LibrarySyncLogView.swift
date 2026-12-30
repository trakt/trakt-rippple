#if targetEnvironment(macCatalyst)
import SwiftUI

struct LibrarySyncLogView: View {
    private enum Filter: String, CaseIterable {
        case added = "Added"
        case removed = "Removed"
        case undone = "Undone"
        case redated = "Dates"
        case failed = "Failed"

        init(_ action: LibrarySyncLogEntry.Action) {
            switch action {
            case .added: self = .added
            case .removed: self = .removed
            case .undidAdd, .undidRemove: self = .undone
            case .redated: self = .redated
            case .failed: self = .failed
            }
        }
    }

    @ObservedObject var filter: LibrarySyncFilter
    @StateObject private var store = LibrarySyncStore()
    @State private var search = ""

    private var snapshot: LibrarySyncManager.Snapshot {
        store.snapshot
    }

    var body: some View {
        RipppleForm {
            Section {
                LibrarySyncInfoCell(symbol: "clock.arrow.circlepath", title: String(localized: "About the Activity Log"), paragraphs: [
                    String(localized: "Everything Rippple adds to or removes from your Trakt Library is listed here for one month."),
                    String(localized: "Changed your mind? Undo an addition to take the item out of your Trakt Library. Its file is then left out of the next scans."),
                    String(localized: "Undo a removal to put the item back with its original date. Switch to Add Only first, or it would be removed again.")
                ])
            }

            Section {
                let entries = visibleEntries
                if snapshot.log.isEmpty {
                    Text("Library Sync has not changed anything yet.").foregroundStyle(.secondary)
                } else if entries.isEmpty {
                    Text("No activity matches.").foregroundStyle(.secondary)
                }
                ForEach(entries) { entry in
                    HStack(alignment: .firstTextBaseline) {
                        Image(systemName: symbol(for: entry.action)).foregroundStyle(color(for: entry.action))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.media?.title ?? entry.message ?? "")
                            Text(subtitle(for: entry)).font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if entry.canUndo {
                            Button("Undo") {
                                LibrarySyncManager.shared.undo(entry.id)
                            }.buttonStyle(.borderless)
                        } else if entry.isUndone {
                            Text("Undone").font(.footnote).foregroundStyle(.secondary)
                        }
                    }.padding(.vertical, 6)
                }
            }
        }.contentMargins(.top, 6, for: .scrollContent)
            .searchable(text: $search, prompt: "Find a file, movie or episode")
    }

    static func makeFilter() -> LibrarySyncFilter {
        LibrarySyncFilter(accessibilityLabel: String(localized: "Filter Activity"), options: Filter.allCases.map { filter in
            LibrarySyncFilter.Option(id: filter.rawValue, title: filter.rawValue) {
                LibrarySyncManager.shared.snapshot.log.filter { Filter($0.action) == filter }.count
            }
        })
    }

    private var visibleEntries: [LibrarySyncLogEntry] {
        let query = search.trimmingCharacters(in: .whitespaces)
        return snapshot.log.filter { entry in
            guard !filter.hidden.contains(Filter(entry.action).rawValue) else { return false }
            guard !query.isEmpty else { return true }
            return [entry.media?.title, entry.fileName, entry.message].contains { $0?.localizedCaseInsensitiveContains(query) ?? false }
        }
    }

    private func subtitle(for entry: LibrarySyncLogEntry) -> String {
        var parts = [label(for: entry.action)]
        if entry.media != nil, let message = entry.message { parts.append(message) }
        if let fileName = entry.fileName { parts.append(fileName) }
        parts.append(entry.date.formatted(date: .abbreviated, time: .shortened))
        return parts.joined(separator: " · ")
    }

    private func label(for action: LibrarySyncLogEntry.Action) -> String {
        switch action {
        case .added: return String(localized: "Added to Library")
        case .removed: return String(localized: "Removed from Library")
        case .undidAdd: return String(localized: "Addition undone")
        case .undidRemove: return String(localized: "Removal undone")
        case .redated: return String(localized: "Dates updated")
        case .failed: return String(localized: "Failed")
        }
    }

    private func symbol(for action: LibrarySyncLogEntry.Action) -> String {
        switch action {
        case .added: return "plus.circle.fill"
        case .removed: return "minus.circle.fill"
        case .undidAdd, .undidRemove: return "arrow.uturn.backward.circle.fill"
        case .redated: return "calendar.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }

    private func color(for action: LibrarySyncLogEntry.Action) -> Color {
        switch action {
        case .added: return .green
        case .removed, .failed: return .red
        case .undidAdd, .undidRemove, .redated: return .blue
        }
    }
}
#endif
