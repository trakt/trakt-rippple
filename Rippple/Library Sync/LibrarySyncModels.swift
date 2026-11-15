#if targetEnvironment(macCatalyst)
import Foundation

enum LibrarySyncMode: String, Codable {
    case addOnly
    case addAndRemove
}

struct LibrarySyncMedia: Codable, Hashable {
    enum MediaType: String, Codable {
        case movie
        case episode
    }

    let type: MediaType
    let traktID: Int64
    let title: String

    /// The title is only for display and changes on Trakt, so it is not part of what makes two items the same.
    static func == (lhs: LibrarySyncMedia, rhs: LibrarySyncMedia) -> Bool {
        lhs.type == rhs.type && lhs.traktID == rhs.traktID
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(type)
        hasher.combine(traktID)
    }
}

struct LibrarySyncFile: Codable, Identifiable, Equatable {
    enum Status: String, Codable {
        case pending
        case synced
        case notFound
        case excluded
        case failed
    }

    /// The path inside the synced folder, so two files with the same name in different sub-folders stay apart.
    let name: String
    var size: Int64
    /// When the file was created on disk: the date its items get in the Trakt Library.
    var created: Date?
    /// Read from the file name, and sent with the items when they are added.
    var quality: CollectionSyncItems.Metadata?
    /// The quality Trakt held for items removed to get a new date, kept until they are back in the Library.
    var heldQualities: [LibrarySyncMedia: CollectionSyncItems.Metadata]?
    var status: Status
    var media: [LibrarySyncMedia]
    var detail: String?

    var id: String {
        name
    }
}

struct LibrarySyncFolder: Codable, Identifiable, Equatable {
    let id: UUID
    var bookmark: Data
    var path: String
    var files: [LibrarySyncFile]
    var isReachable: Bool

    var name: String {
        (path as NSString).lastPathComponent
    }
}

struct LibrarySyncLogEntry: Codable, Identifiable, Equatable {
    enum Action: String, Codable {
        case added
        case removed
        case undidAdd
        case undidRemove
        case redated
        case failed
    }

    let id: UUID
    let date: Date
    let action: Action
    let media: LibrarySyncMedia?
    let fileName: String?
    let folderID: UUID?
    let folderPath: String?
    let message: String?
    /// When Trakt had the item collected, so an undone removal restores the original date.
    let collectedAt: Date?
    var isUndone: Bool

    init(action: Action, media: LibrarySyncMedia? = nil, fileName: String? = nil, folder: LibrarySyncFolder? = nil, message: String? = nil, collectedAt: Date? = nil) {
        id = UUID()
        date = Date()
        self.action = action
        self.media = media
        self.fileName = fileName
        folderID = folder?.id
        folderPath = folder?.path
        self.message = message
        self.collectedAt = collectedAt
        isUndone = false
    }

    var canUndo: Bool {
        media != nil && !isUndone && (action == .added || action == .removed)
    }
}

/// A Library item as Trakt lists it, read for the quality Trakt holds.
struct LibrarySyncStoredItem: Decodable {
    struct Media: Decodable {
        struct Identifiers: Decodable {
            let trakt: Int64?
        }

        let ids: Identifiers
    }

    struct Metadata: Decodable {
        let mediaType: String?
        let resolution: String?
        let hdr: String?
        let audio: String?
        let audioChannels: String?
        let is3D: Bool?

        enum CodingKeys: String, CodingKey {
            case mediaType = "media_type"
            case resolution
            case hdr
            case audio
            case audioChannels = "audio_channels"
            case is3D = "3d"
        }
    }

    let movie: Media?
    let episode: Media?
    let metadata: Metadata?
}

/// What Trakt holds, keyed by Trakt id.
struct LibrarySyncLibrary {
    var movies: [Int64: Date]
    var episodes: [Int64: Date]
    /// What Trakt syncs from a Plex or Jellyfin server. Trakt adds back whatever is removed from these, and only
    /// cleans up the items its own sync added, so Library Sync neither removes nor replaces them.
    var movieIDsOnMediaServers = Set<Int64>()
    var episodeIDsOnMediaServers = Set<Int64>()

    func contains(_ media: LibrarySyncMedia) -> Bool {
        collectedAt(media) != nil
    }

    func collectedAt(_ media: LibrarySyncMedia) -> Date? {
        switch media.type {
        case .movie: return movies[media.traktID]
        case .episode: return episodes[media.traktID]
        }
    }

    func isOnMediaServer(_ media: LibrarySyncMedia) -> Bool {
        switch media.type {
        case .movie: return movieIDsOnMediaServers.contains(media.traktID)
        case .episode: return episodeIDsOnMediaServers.contains(media.traktID)
        }
    }
}
#endif
