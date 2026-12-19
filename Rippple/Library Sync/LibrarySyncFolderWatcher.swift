#if targetEnvironment(macCatalyst)
import Foundation

/// Holds sandbox access to one user-picked folder, lists its video files and reports changes to its top level.
final class LibrarySyncFolderWatcher {
    struct Listing {
        /// The path inside the folder.
        let name: String
        let size: Int64
        let created: Date?
    }

    static let videoExtensions: Set<String> = ["mkv", "mp4", "m4v", "avi", "mov", "wmv", "mpg", "mpeg", "ts", "m2ts", "webm", "flv", "divx"]

    /// Library Sync never writes to a folder, so its bookmarks do not ask for more than reading.
    private static let bookmarkOptions: URL.BookmarkCreationOptions = [.withSecurityScope, .securityScopeAllowOnlyReadAccess]

    /// Release folders keep clips there that are not the movie or the episode.
    private static let skippedFolders: Set<String> = ["sample", "samples", "extras", "featurettes", "trailers"]

    let url: URL
    /// Set when the system asks for the bookmark to be saved again.
    let refreshedBookmark: Data?
    private let isAccessing: Bool
    private var source: DispatchSourceFileSystemObject?

    static func bookmark(for url: URL) throws -> Data {
        let isAccessing = url.startAccessingSecurityScopedResource()
        defer {
            if isAccessing { url.stopAccessingSecurityScopedResource() }
        }
        return try url.bookmarkData(options: LibrarySyncFolderWatcher.bookmarkOptions, includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    init(bookmark: Data, onChange: @escaping () -> Void) throws {
        var isStale = false
        url = try URL(resolvingBookmarkData: bookmark, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &isStale)
        isAccessing = url.startAccessingSecurityScopedResource()
        refreshedBookmark = isStale ? try? url.bookmarkData(options: LibrarySyncFolderWatcher.bookmarkOptions, includingResourceValuesForKeys: nil, relativeTo: nil) : nil

        let descriptor = open(url.path, O_EVTONLY)
        // Without a descriptor the folder is still scanned on the timer and on activation.
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler(handler: onChange)
        source.setCancelHandler { close(descriptor) }
        source.resume()
        self.source = source
    }

    deinit {
        source?.cancel()
        if isAccessing { url.stopAccessingSecurityScopedResource() }
    }

    /// Every video file in the folder and its sub-folders. Throws when the folder or anything in it cannot be read,
    /// for example an unplugged drive: what cannot be read must never look like it was deleted.
    func videoFiles() throws -> [Listing] {
        _ = try FileManager.default.contentsOfDirectory(atPath: url.path)
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .fileSizeKey, .creationDateKey]
        var readError: Error?
        let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]) { _, error in
            readError = error
            return false
        }
        guard let enumerator = enumerator else {
            throw CocoaError(.fileReadUnknown)
        }
        let root = url.standardizedFileURL.path
        var listings = [Listing]()
        for case let fileURL as URL in enumerator {
            let values = try fileURL.resourceValues(forKeys: Set(keys))
            let name = fileURL.lastPathComponent
            if values.isDirectory == true {
                if LibrarySyncFolderWatcher.skippedFolders.contains(name.lowercased()) { enumerator.skipDescendants() }
                continue
            }
            let path = fileURL.standardizedFileURL.path
            guard values.isRegularFile == true, path.hasPrefix(root + "/"),
                  LibrarySyncFolderWatcher.videoExtensions.contains(fileURL.pathExtension.lowercased()),
                  name.range(of: #"(?<![a-z])sample(?![a-z])"#, options: [.regularExpression, .caseInsensitive]) == nil else { continue }
            listings.append(Listing(name: String(path.dropFirst(root.count + 1)), size: Int64(values.fileSize ?? 0), created: values.creationDate))
        }
        if let readError = readError { throw readError }
        return listings
    }
}
#endif
