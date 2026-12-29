#if targetEnvironment(macCatalyst)
import Foundation
import Moya
import Receiver
import TinyStorage

/// Keeps the Trakt Library in step with the video files in the folders the user picked.
/// All state is confined to the main actor; only folder listings and network calls leave it.
@MainActor
final class LibrarySyncManager {
    static let shared = LibrarySyncManager()
    /// A scan that would remove more than this waits for the user.
    static let removalLimit = 25

    private static let enabledKey = "LibrarySync.enabled"
    private static let modeKey = "LibrarySync.mode"
    private static let foldersKey = "LibrarySync.folders"
    private static let lastSyncKey = "LibrarySync.lastSync"
    private static let filesKey = "LibrarySync.files"
    private static let logKey = "LibrarySync.log"
    private static let logLimit = 2000
    private static let batchSize = 200
    /// 1990: drives that keep no creation date report 1970 or earlier.
    private static let oldestCreationDate = Date(timeIntervalSince1970: 631152000)
    private static let settleInterval: TimeInterval = 5
    private static let rescanInterval: TimeInterval = 900

    struct Snapshot {
        let enabled: Bool
        let mode: LibrarySyncMode
        let folders: [LibrarySyncFolder]
        let log: [LibrarySyncLogEntry]
        let isScanning: Bool
        let lastSync: Date?
        let pendingRemovalCount: Int
        let removalsPausedReason: String?
        let progress: String?
    }

    private struct Sighting {
        var size: Int64
        var date: Date
    }

    private struct FileKey: Hashable {
        let folderID: UUID
        let name: String
    }

    private let onChange = Receiver<Snapshot>.make(with: .hot)
    private let disposeBag = DisposeBag()
    var onChangeReceiver: Receiver<Snapshot> {
        onChange.1
    }

    private var enabled = UserDefaults.standard.bool(forKey: LibrarySyncManager.enabledKey)
    private var mode = UserDefaults.standard.string(forKey: LibrarySyncManager.modeKey).flatMap(LibrarySyncMode.init(rawValue:)) ?? .addOnly
    private var folders = [LibrarySyncFolder]()
    private var log = [LibrarySyncLogEntry]()
    private var lastSync = UserDefaults.standard.object(forKey: LibrarySyncManager.lastSyncKey) as? Date
    private var watchers = [UUID: LibrarySyncFolderWatcher]()
    private var sightings = [FileKey: Sighting]()
    private let matcher = LibrarySyncMatcher()
    private var didSetup = false
    private var isScanning = false
    private var rescanRequested = false
    private var retryRequested = false
    private var scheduledScan: DispatchWorkItem?
    private var timer: Timer?
    private var pendingRemovalCount = 0
    private var approvedRemovalCount: Int?
    private var removalsPausedReason: String?
    private var progress: String?
    private var isClearingLibrary = false
    /// Scans wait while an undo is being sent, or they could add back what it removes.
    private var activeUndos = 0
    private var newlyNotFound = 0
    /// Each item is given its file's date once per launch, in case Trakt keeps another date.
    private var redateAttempts = Set<LibrarySyncMedia>()
    /// Changes when sync stops, so that work already running sends nothing more to Trakt.
    private var generation = 0
    /// Changes when the account signs out: what the user asked for on one account never runs on the next.
    private var session = 0

    private init() {}

    var snapshot: Snapshot {
        Snapshot(enabled: enabled, mode: mode, folders: folders, log: log, isScanning: isScanning, lastSync: lastSync, pendingRemovalCount: pendingRemovalCount, removalsPausedReason: removalsPausedReason, progress: progress)
    }

    // MARK: - Lifecycle

    func setup() {
        guard !didSetup else { return }
        didSetup = true
        if let data = UserDefaults.standard.data(forKey: LibrarySyncManager.foldersKey), let stored = try? JSONDecoder().decode([LibrarySyncFolder].self, from: data) {
            let files = TinyStorage.cache.retrieve(type: [String: [LibrarySyncFile]].self, forKey: LibrarySyncManager.filesKey) ?? [:]
            folders = stored.map { folder in
                var folder = folder
                folder.files = files[folder.id.uuidString] ?? []
                return folder
            }
        }
        log = TinyStorage.cache.retrieve(type: [LibrarySyncLogEntry].self, forKey: LibrarySyncManager.logKey) ?? []
        pruneLog()

        onUserLoggedOutReceiver.listen { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.signedOut()
            }
        }.disposed(by: disposeBag)
        applicationLifecycleReceiver.listen { [weak self] lifecycle in
            guard case .didBecomeActive = lifecycle else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.scan()
            }
        }.disposed(by: disposeBag)
        onLibrarySyncOwnerChangedReceiver.listen { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.yieldToOtherOwner()
            }
        }.disposed(by: disposeBag)
        // A missing claim at launch is taken at the next scan; another Mac's claim or a turn-off from another device stops this one.
        if enabled, LibrarySyncLock.shared.otherOwner != nil || LibrarySyncLock.shared.wasTurnedOff {
            setEnabled(false)
        }
        if enabled { start() }
    }

    /// Another device took over or turned Library Sync off.
    private func yieldToOtherOwner() {
        guard enabled, LibrarySyncLock.shared.owner?.deviceID != LibrarySyncLock.shared.deviceID else { return }
        setEnabled(false)
    }

    private func claim() {
        guard enabled else { return }
        LibrarySyncLock.shared.claim(removesItems: mode == .addAndRemove, lastSync: lastSync)
    }

    private func start() {
        timer?.invalidate()
        // Folder events are unreliable on network volumes, so a timer backs them up.
        timer = Timer.scheduledTimer(withTimeInterval: LibrarySyncManager.rescanInterval, repeats: true) { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.scan()
            }
        }
        scan()
    }

    private func stop() {
        generation += 1
        timer?.invalidate()
        timer = nil
        scheduledScan?.cancel()
        watchers.removeAll()
        sightings.removeAll()
    }

    /// File records and the log describe one account's Library, and sync must not start writing to the next account.
    private func signedOut() {
        session += 1
        LibrarySyncLock.shared.release()
        enabled = false
        mode = .addOnly
        UserDefaults.standard.set(false, forKey: LibrarySyncManager.enabledKey)
        UserDefaults.standard.set(mode.rawValue, forKey: LibrarySyncManager.modeKey)
        stop()
        forget()
        persist()
        publish()
    }

    /// Drops the log and what is known about every file. The folders stay.
    private func forget() {
        forgetFiles()
        log.removeAll()
        sightings.removeAll()
        lastSync = nil
        UserDefaults.standard.removeObject(forKey: LibrarySyncManager.lastSyncKey)
        pendingRemovalCount = 0
        approvedRemovalCount = nil
        removalsPausedReason = nil
        redateAttempts.removeAll()
        matcher.reset()
    }

    private func forgetFiles() {
        for index in folders.indices {
            folders[index].files.removeAll()
        }
    }

    // MARK: - Settings

    func setEnabled(_ value: Bool) {
        guard enabled != value else { return }
        guard !(value && isClearingLibrary) else {
            SwiftMessages.show(message: String(localized: "Your Trakt Library is being cleared"))
            publish()
            return
        }
        enabled = value
        UserDefaults.standard.set(value, forKey: LibrarySyncManager.enabledKey)
        if value {
            claim()
            start()
        } else {
            LibrarySyncLock.shared.release()
            stop()
        }
        publish()
    }

    /// `approvedRemovals` is the count the user saw before confirming Add and Remove.
    func setMode(_ value: LibrarySyncMode, approvedRemovals: Int? = nil) {
        mode = value
        UserDefaults.standard.set(value.rawValue, forKey: LibrarySyncManager.modeKey)
        approvedRemovalCount = value == .addAndRemove ? approvedRemovals : nil
        pendingRemovalCount = 0
        removalsPausedReason = nil
        claim()
        publish()
        scan()
    }

    func approvePendingRemovals() {
        guard pendingRemovalCount > 0 else { return }
        approvedRemovalCount = pendingRemovalCount
        scan()
    }

    func addFolders(_ urls: [URL]) {
        // A scan already running has not read the new folder and would take its items for unmatched.
        generation += 1
        for url in urls {
            let path = url.path
            guard !folders.contains(where: { $0.path == path }) else { continue }
            do {
                let bookmark = try LibrarySyncFolderWatcher.bookmark(for: url)
                folders.append(LibrarySyncFolder(id: UUID(), bookmark: bookmark, path: path, files: [], isReachable: true))
            } catch {
                SwiftMessages.show(message: String(format: NSLocalizedString("Could not keep access to %@", comment: ""), "\(url.lastPathComponent)"), style: .error(error))
            }
        }
        persist()
        publish()
        scan()
    }

    /// Add and Remove takes the folder's items out of the Library here: a scan removes nothing once no folder is left.
    func removeFolder(_ folderID: UUID) {
        guard let folder = folders.first(where: { $0.id == folderID }) else { return }
        // A scan already running must not go on adding this folder's files.
        generation += 1
        folders.removeAll { $0.id == folderID }
        watchers[folderID] = nil
        sightings = sightings.filter { $0.key.folderID != folderID }
        log.removeAll { $0.folderID == folderID }
        persist()
        publish()

        let session = session
        let removals = Set(folder.files.filter { $0.status == .synced || $0.status == .pending }.flatMap { $0.media })
        guard mode == .addAndRemove, SessionManager.shared.isLoggedIn, !removals.isEmpty else {
            scan()
            return
        }
        _Concurrency.Task {
            await self.scanEnd()
            let library = try? await self.fetchLibrary()
            // Read after the wait: the scan may just have identified another copy in a folder that stays.
            let kept = Set(self.folders.flatMap { $0.files.flatMap { $0.media } })
            // Without the Library nothing tells what a Plex or Jellyfin server holds: the next scan removes the rest.
            let held = library.map { library in removals.subtracting(kept).filter { library.contains($0) && !library.isOnMediaServer($0) } } ?? []
            // Tied to the account, not to the scan: removing another folder must not cancel this one.
            if await self.remove(Array(held), from: library, message: "Folder \(folder.name) removed", isCurrent: { session == self.session }) {
                CollectionManager.shared.refresh()
            }
            self.persist()
            self.publish()
            self.scan()
        }
    }

    /// Puts a file excluded by an undo back in the sync.
    func includeFile(named name: String, in folderID: UUID) {
        updateFile(FileKey(folderID: folderID, name: name)) { file in
            guard file.status == .excluded else { return }
            file.status = .pending
            file.media = []
            file.detail = nil
        }
        persist()
        publish()
        scan()
    }

    // MARK: - Scanning

    /// `retry` also matches again the files Trakt did not know or that failed.
    func scan(retry: Bool = false) {
        guard enabled, SessionManager.shared.isLoggedIn else { return }
        retryRequested = retryRequested || retry
        guard !isScanning, activeUndos == 0 else {
            rescanRequested = true
            return
        }
        isScanning = true
        publish()
        _Concurrency.Task {
            let retry = self.retryRequested
            self.retryRequested = false
            if retry { self.matcher.reset() }
            let start = Date()
            self.newlyNotFound = 0
            await self.runScan(retry: retry)
            self.progress = nil
            self.showSummary(since: start)
            self.isScanning = false
            self.lastSync = Date()
            UserDefaults.standard.set(self.lastSync, forKey: LibrarySyncManager.lastSyncKey)
            self.claim()
            self.pruneLog()
            self.persist()
            self.publish()
            if self.rescanRequested {
                self.rescanRequested = false
                self.scan()
            }
        }
    }

    private func showSummary(since start: Date) {
        let changes = log.filter { $0.date >= start }
        let counts = [(changes.filter { $0.action == .added }.count, "added"), (changes.filter { $0.action == .removed }.count, "removed"), (newlyNotFound, "not found")]
        let parts = counts.filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }
        guard !parts.isEmpty else { return }
        SwiftMessages.show(message: String(format: NSLocalizedString("Library Sync: %@", comment: ""), "\(parts.joined(separator: ", "))"))
    }

    /// A batch already sent cannot be recalled: waiting for the scan lets it land before the Library is read.
    private func scanEnd() async {
        while isScanning {
            try? await _Concurrency.Task.sleep(nanoseconds: 200000000)
        }
    }

    private func scheduleScan(after delay: TimeInterval) {
        scheduledScan?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.scan()
        }
        scheduledScan = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func runScan(retry: Bool) async {
        let generation = generation
        let unsettled = await listFolders()
        publish()
        if unsettled {
            scheduleScan(after: LibrarySyncManager.settleInterval + 1)
        }
        await matchFiles(retry: retry)
        publish()
        guard enabled, mode == .addAndRemove || folders.contains(where: { $0.files.contains { $0.status == .pending && !$0.media.isEmpty } }) else {
            removalsPausedReason = nil
            return
        }
        do {
            var library = try await fetchLibrary()
            let changed = await addMissing(to: &library, generation: generation)
            let removed = await removeUnmatched(from: library, generation: generation)
            let redated = await redateMatched(in: &library, generation: generation)
            if changed || removed || redated { CollectionManager.shared.refresh() }
        } catch {
            record(LibrarySyncLogEntry(action: .failed, message: "Could not read the Trakt Library: \(error.localizedDescription)"))
        }
    }

    /// Returns true when a file is still being written and needs another look.
    private func listFolders() async -> Bool {
        var unsettled = false
        let now = Date()
        for folder in folders {
            guard let watcher = watcher(for: folder), let listing = await _Concurrency.Task.detached(operation: { try? watcher.videoFiles() }).value else {
                updateFolder(folder.id) { $0.isReachable = false }
                continue
            }
            updateFolder(folder.id) { folder in
                folder.isReachable = true
                let known = Dictionary(folder.files.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
                folder.files = listing.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }.map { item in
                    let key = FileKey(folderID: folder.id, name: item.name)
                    if var file = known[item.name] {
                        file.created = item.created
                        if file.size != item.size {
                            // A changed file is not a new file: only its size is refreshed.
                            file.size = item.size
                            if self.sightings[key] != nil { self.sightings[key] = Sighting(size: item.size, date: now) }
                        }
                        if let sighting = self.sightings[key], file.status == .pending, now.timeIntervalSince(sighting.date) < LibrarySyncManager.settleInterval {
                            unsettled = true
                        }
                        return file
                    }
                    self.sightings[key] = Sighting(size: item.size, date: now)
                    unsettled = true
                    return LibrarySyncFile(name: item.name, size: item.size, created: item.created, status: .pending, media: [], detail: nil)
                }
                let names = Set(folder.files.map(\.name))
                self.sightings = self.sightings.filter { $0.key.folderID != folder.id || names.contains($0.key.name) }
            }
        }
        return unsettled
    }

    private func watcher(for folder: LibrarySyncFolder) -> LibrarySyncFolderWatcher? {
        if let watcher = watchers[folder.id] { return watcher }
        let watcher = try? LibrarySyncFolderWatcher(bookmark: folder.bookmark) { [weak self] in
            guard let self = self else { return }
            self.scheduleScan(after: 2)
        }
        guard let watcher = watcher else { return nil }
        watchers[folder.id] = watcher
        if let bookmark = watcher.refreshedBookmark {
            updateFolder(folder.id) { $0.bookmark = bookmark }
        }
        return watcher
    }

    private func isSettled(_ key: FileKey) -> Bool {
        guard let sighting = sightings[key] else { return true }
        return Date().timeIntervalSince(sighting.date) >= LibrarySyncManager.settleInterval
    }

    private func matchFiles(retry: Bool) async {
        var keys = [FileKey]()
        for folder in folders where folder.isReachable {
            for file in folder.files {
                let key = FileKey(folderID: folder.id, name: file.name)
                let needsMatch = (file.status == .pending && file.media.isEmpty) || (retry && (file.status == .notFound || file.status == .failed))
                if needsMatch, isSettled(key) { keys.append(key) }
            }
        }
        for (index, key) in keys.enumerated() {
            guard enabled else { return }
            if keys.count > 1 {
                progress = String(format: NSLocalizedString("Identifying %@ of %@", comment: ""), "\(index + 1)", "\(keys.count)")
                publish()
            }
            let wasNotFound = file(key)?.status == .notFound
            defer {
                if !wasNotFound, file(key)?.status == .notFound { newlyNotFound += 1 }
            }
            guard let parsed = LibrarySyncFileNameParser.parse((key.name as NSString).lastPathComponent) else {
                updateFile(key) { file in
                    file.status = .notFound
                    file.detail = "No title could be read from the file name."
                }
                continue
            }
            do {
                let outcome = try await matcher.match(parsed)
                updateFile(key) { file in
                    switch outcome {
                    case .matched(let media):
                        file.status = .pending
                        file.media = media
                        file.quality = parsed.quality
                        file.detail = nil
                    case .notFound(let reason):
                        file.status = .notFound
                        file.media = []
                        file.detail = reason
                    }
                }
            } catch {
                updateFile(key) { file in
                    file.status = .failed
                    file.detail = error.localizedDescription
                }
            }
            sightings[key] = nil
            publish()
        }
    }

    // MARK: - Trakt Library

    private func fetchLibrary() async throws -> LibrarySyncLibrary {
        // The cached provider could still list an item this sync just removed.
        let provider = TraktAPIProvider.noChacheProvider
        let movies = try await LibrarySyncMatcher.request(.collectionMinimal(type: .movies), as: [String: Date].self, provider: provider)
        let shows = try await LibrarySyncMatcher.request(.collectionMinimal(type: .shows), as: [String: [String: [String: Date]]].self, provider: provider)
        var library = LibrarySyncLibrary(movies: [:], episodes: [:])
        for (key, collectedAt) in movies {
            if let movieID = Int64(key) { library.movies[movieID] = collectedAt }
        }
        for seasons in shows.values {
            for episodes in seasons.values {
                for (key, collectedAt) in episodes {
                    if let episodeID = Int64(key) { library.episodes[episodeID] = collectedAt }
                }
            }
        }
        // Only the ids are read: these values are not plain dates.
        let moviesOnMediaServers = try await LibrarySyncMatcher.request(.collectionMinimal(type: .movies, onMediaServers: true), as: [String: String].self, provider: provider)
        let showsOnMediaServers = try await LibrarySyncMatcher.request(.collectionMinimal(type: .shows, onMediaServers: true), as: [String: [String: [String: String]]].self, provider: provider)
        library.movieIDsOnMediaServers = Set(moviesOnMediaServers.keys.compactMap { Int64($0) })
        library.episodeIDsOnMediaServers = Set(showsOnMediaServers.values.flatMap { $0.values.flatMap { $0.keys.compactMap { Int64($0) } } })
        return library
    }

    private func addMissing(to library: inout LibrarySyncLibrary, generation: Int) async -> Bool {
        var additions = [(key: FileKey, media: LibrarySyncMedia)]()
        var queued = Set<LibrarySyncMedia>()
        var qualities = [LibrarySyncMedia: CollectionSyncItems.Metadata]()
        for folder in folders {
            for file in folder.files where !file.media.isEmpty {
                // Add and Remove restores a synced item that was removed on Trakt; Add Only leaves that choice alone.
                guard file.status == .pending || (file.status == .synced && mode == .addAndRemove) else { continue }
                let key = FileKey(folderID: folder.id, name: file.name)
                let missing = file.media.filter { !library.contains($0) }
                if missing.isEmpty {
                    updateFile(key) { file in
                        file.status = .synced
                        file.heldQualities = nil
                    }
                    continue
                }
                for media in missing where queued.insert(media).inserted {
                    additions.append((key, media))
                    qualities[media] = file.heldQualities?[media] ?? file.quality ?? CollectionSyncItems.Metadata()
                }
            }
        }
        guard !additions.isEmpty else { return false }
        let session = session
        let created = creationDates()
        progress = String(format: NSLocalizedString("Adding %@ %@", comment: ""), "\(additions.count)", "\(additions.count == 1 ? "item" : "items")")
        publish()

        var changed = false
        for queued in LibrarySyncManager.batches(additions) {
            guard enabled, generation == self.generation else { break }
            // An undo may have left a queued item out since the batches were made.
            let batch = queued.filter { addition in
                guard let file = file(addition.key) else { return false }
                return file.status != .excluded && file.media.contains(addition.media)
            }
            guard !batch.isEmpty else { continue }
            do {
                let result = try await LibrarySyncMatcher.send(.syncCollection(items: LibrarySyncManager.items(batch.map { ($0.media, created[$0.media]) }, metadata: qualities), remove: false))
                // What Trakt accepted is recorded even if sync stopped meanwhile, unless the account signed out.
                guard session == self.session else { break }
                let now = Date()
                for addition in batch {
                    let unknown = addition.media.type == .movie ? result?.notFoundMovies : result?.notFoundEpisodes
                    if unknown?.contains(addition.media.traktID) ?? false {
                        updateFile(addition.key) { file in
                            file.status = .notFound
                            file.detail = "Trakt could not add \(addition.media.title)."
                        }
                        continue
                    }
                    changed = true
                    switch addition.media.type {
                    case .movie: library.movies[addition.media.traktID] = created[addition.media] ?? now
                    case .episode: library.episodes[addition.media.traktID] = created[addition.media] ?? now
                    }
                    record(LibrarySyncLogEntry(action: .added, media: addition.media, fileName: addition.key.name, folder: folders.first { $0.id == addition.key.folderID }))
                }
            } catch {
                guard session == self.session else { break }
                let reason = LibrarySyncManager.describe(error)
                for key in Set(batch.map { $0.key }) {
                    updateFile(key) { file in
                        // Items removed to get a new date were in the Library: every scan tries again until they are back.
                        guard file.heldQualities == nil else { return }
                        file.status = .failed
                        file.detail = reason
                    }
                }
                record(LibrarySyncLogEntry(action: .failed, message: "Could not add \(batch.count) \(batch.count == 1 ? "item" : "items") to the Library: \(reason)"))
            }
        }
        for folder in folders {
            for file in folder.files where file.status == .pending && !file.media.isEmpty && file.media.allSatisfy({ library.contains($0) }) {
                updateFile(FileKey(folderID: folder.id, name: file.name)) { file in
                    file.status = .synced
                    file.heldQualities = nil
                }
            }
        }
        publish()
        return changed
    }

    /// The oldest file of each item decides its date. A date no file system should report is left out, and Trakt
    /// then uses the time of the addition.
    private func creationDates() -> [LibrarySyncMedia: Date] {
        let now = Date()
        var dates = [LibrarySyncMedia: Date]()
        for file in folders.flatMap(\.files) where file.status != .excluded {
            guard let created = file.created, created <= now, created >= LibrarySyncManager.oldestCreationDate else { continue }
            for media in file.media where dates[media].map({ created < $0 }) ?? true {
                dates[media] = created
            }
        }
        return dates
    }

    /// Add and Remove only. Removes what Trakt holds and no synced file accounts for.
    private func removeUnmatched(from library: LibrarySyncLibrary, generation: Int) async -> Bool {
        guard mode == .addAndRemove, enabled else {
            removalsPausedReason = nil
            pendingRemovalCount = 0
            return false
        }
        // Any doubt about what is on disk would turn into removals, so every doubt pauses them.
        if folders.isEmpty {
            removalsPausedReason = "Waiting for a folder"
        } else if folders.contains(where: { !$0.isReachable }) {
            removalsPausedReason = "Removals paused: a folder is unavailable"
        } else if folders.contains(where: { $0.files.contains { $0.status == .pending || $0.status == .failed } }) {
            removalsPausedReason = "Removals paused: files left to scan"
        } else {
            removalsPausedReason = nil
        }
        guard removalsPausedReason == nil else {
            pendingRemovalCount = 0
            return false
        }

        let (movieIDs, episodeIDs) = unaccounted(in: library) { $0.status == .synced }
        let count = movieIDs.count + episodeIDs.count
        guard count > 0 else {
            pendingRemovalCount = 0
            approvedRemovalCount = nil
            return false
        }
        guard count <= max(LibrarySyncManager.removalLimit, approvedRemovalCount ?? 0) else {
            pendingRemovalCount = count
            return false
        }
        pendingRemovalCount = 0
        approvedRemovalCount = nil

        let titles = await removalTitles(movies: !movieIDs.isEmpty, episodes: !episodeIDs.isEmpty)
        var removals = movieIDs.map { LibrarySyncMedia(type: .movie, traktID: $0, title: titles.movies[$0] ?? "Movie \($0)") }
        removals += episodeIDs.map { LibrarySyncMedia(type: .episode, traktID: $0, title: titles.episodes[$0] ?? "Episode \($0)") }

        return await remove(removals, from: library, message: "Not found in your folders", isCurrent: { generation == self.generation })
    }

    /// Add and Remove only. Gives what Trakt already held the date of its file, under the same doubts that pause
    /// removals. Trakt keeps the date of an item sent again, so each batch is removed, then added with its date and
    /// the quality Trakt held.
    private func redateMatched(in library: inout LibrarySyncLibrary, generation: Int) async -> Bool {
        guard mode == .addAndRemove, enabled, removalsPausedReason == nil else { return false }
        var qualities = [LibrarySyncMedia: CollectionSyncItems.Metadata]()
        for file in folders.flatMap(\.files) where file.status == .synced {
            for media in file.media where qualities[media] == nil {
                qualities[media] = file.quality ?? CollectionSyncItems.Metadata()
            }
        }
        let created = creationDates()
        let outdated = qualities.keys.filter { media in
            guard let date = created[media], let collectedAt = library.collectedAt(media) else { return false }
            return abs(collectedAt.timeIntervalSince(date)) > 1 && !library.isOnMediaServer(media) && !redateAttempts.contains(media)
        }
        guard !outdated.isEmpty else { return false }
        let session = session
        progress = String(format: NSLocalizedString("Updating the date of %@ %@", comment: ""), "\(outdated.count)", "\(outdated.count == 1 ? "item" : "items")")
        publish()
        do {
            for type in [LibrarySyncMedia.MediaType.movie, .episode] where outdated.contains(where: { $0.type == type }) {
                let stored = try await storedQualities(type)
                for media in outdated where media.type == type {
                    if let quality = stored[media.traktID] { qualities[media] = quality }
                }
            }
        } catch {
            record(LibrarySyncLogEntry(action: .failed, message: "Could not read the Trakt Library: \(error.localizedDescription)"))
            return false
        }

        var redated = 0
        var changed = false
        var unrestored = Set<LibrarySyncMedia>()
        for batch in LibrarySyncManager.batches(outdated) {
            guard enabled, mode == .addAndRemove, generation == self.generation else { break }
            redateAttempts.formUnion(batch)
            // Pending is saved first: if the items are removed and not added back, any later scan adds them, in either mode.
            let items = Set(batch)
            let keys = folders.flatMap { folder in
                // A file left pending by an earlier batch may hold more items in this one.
                folder.files.filter { ($0.status == .synced || $0.status == .pending) && !items.isDisjoint(with: $0.media) }.map { FileKey(folderID: folder.id, name: $0.name) }
            }
            for key in keys {
                updateFile(key) { file in
                    file.status = .pending
                    let held = qualities.filter { items.contains($0.key) && file.media.contains($0.key) }
                    file.heldQualities = (file.heldQualities ?? [:]).merging(held) { _, new in new }
                }
            }
            persist()
            do {
                try await LibrarySyncMatcher.send(.syncCollection(items: LibrarySyncManager.items(batch.map { ($0, nil) }), remove: true))
                changed = true
                // Sent even if sync stopped meanwhile, unless the account signed out: these items have their files.
                guard session == self.session else { break }
                let result = try await LibrarySyncMatcher.send(.syncCollection(items: LibrarySyncManager.items(batch.map { ($0, created[$0]) }, metadata: qualities), remove: false))
                guard session == self.session else { break }
                // What Trakt did not take back stays pending: the next scan adds it again or reports it.
                let rejected = Set(batch.filter { media in
                    (media.type == .movie ? result?.notFoundMovies : result?.notFoundEpisodes)?.contains(media.traktID) ?? false
                })
                for media in batch {
                    switch media.type {
                    case .movie: library.movies[media.traktID] = rejected.contains(media) ? nil : created[media]
                    case .episode: library.episodes[media.traktID] = rejected.contains(media) ? nil : created[media]
                    }
                }
                unrestored.formUnion(rejected)
                for key in keys where file(key).map({ unrestored.isDisjoint(with: $0.media) }) ?? false {
                    updateFile(key) { file in
                        file.status = .synced
                        file.heldQualities = nil
                    }
                }
                if !rejected.isEmpty { rescanRequested = true }
                redated += batch.count - rejected.count
            } catch {
                guard session == self.session else { break }
                unrestored.formUnion(batch)
                rescanRequested = true
                record(LibrarySyncLogEntry(action: .failed, message: "Could not update the date of \(batch.count) \(batch.count == 1 ? "item" : "items"): \(LibrarySyncManager.describe(error))"))
            }
        }
        if redated > 0 {
            record(LibrarySyncLogEntry(action: .redated, message: "Updated the date of \(redated) \(redated == 1 ? "item" : "items") to match \(redated == 1 ? "its file" : "their files")"))
        }
        return changed
    }

    /// The quality Trakt holds for each of its items of one type, keyed by Trakt id.
    private func storedQualities(_ type: LibrarySyncMedia.MediaType) async throws -> [Int64: CollectionSyncItems.Metadata] {
        var qualities = [Int64: CollectionSyncItems.Metadata]()
        var listed = Set<Int64>()
        var pageInfo = PageInfo.firstPage(with: 250)
        while true {
            let target = TraktAPIService.collection(slug: "me", type: type == .movie ? .movies : .episodes, extended: .metadata, sort: nil, pageInfo: pageInfo)
            let items = try await LibrarySyncMatcher.request(target, as: [LibrarySyncStoredItem].self, provider: TraktAPIProvider.noChacheProvider)
            let known = listed.count
            for item in items {
                guard let traktID = (type == .movie ? item.movie : item.episode)?.ids.trakt else { continue }
                listed.insert(traktID)
                qualities[traktID] = item.metadata.map { CollectionSyncItems.Metadata(resolution: $0.resolution, hdr: $0.hdr, audio: $0.audio, audioChannels: $0.audioChannels, mediaType: $0.mediaType, is3D: $0.is3D) }
            }
            // A page that brings nothing new is the end, whatever its size.
            guard items.count == pageInfo.limit, listed.count > known else { return qualities }
            pageInfo = pageInfo.nextPage
        }
    }

    /// The mode is read again before each batch: the user may have switched to Add Only while this was waiting.
    private func remove(_ removals: [LibrarySyncMedia], from library: LibrarySyncLibrary?, message: String, isCurrent: () -> Bool) async -> Bool {
        let session = session
        var changed = false
        for batch in LibrarySyncManager.batches(removals) {
            guard mode == .addAndRemove, isCurrent() else { break }
            do {
                try await LibrarySyncMatcher.send(.syncCollection(items: LibrarySyncManager.items(batch.map { ($0, nil) }), remove: true))
                changed = true
                guard session == self.session else { break }
                for media in batch {
                    record(LibrarySyncLogEntry(action: .removed, media: media, message: message, collectedAt: library?.collectedAt(media)))
                }
            } catch {
                guard session == self.session else { break }
                record(LibrarySyncLogEntry(action: .failed, message: "Could not remove \(batch.count) \(batch.count == 1 ? "item" : "items") from the Library: \(LibrarySyncManager.describe(error))"))
            }
        }
        return changed
    }

    /// The Library ids that none of the files accepted by `counts` stand for and no Plex or Jellyfin server holds.
    private func unaccounted(in library: LibrarySyncLibrary, counts: (LibrarySyncFile) -> Bool) -> (movies: [Int64], episodes: [Int64]) {
        let wanted = folders.flatMap { folder in folder.files.filter(counts).flatMap { $0.media } }
        let wantedMovies = Set(wanted.filter { $0.type == .movie }.map { $0.traktID })
        let wantedEpisodes = Set(wanted.filter { $0.type == .episode }.map { $0.traktID })
        return (library.movies.keys.filter { !wantedMovies.contains($0) && !library.movieIDsOnMediaServers.contains($0) },
                library.episodes.keys.filter { !wantedEpisodes.contains($0) && !library.episodeIDsOnMediaServers.contains($0) })
    }

    /// Removals are found by id; the names are only for the log, so a failure here does not stop the sync.
    private func removalTitles(movies: Bool, episodes: Bool) async -> (movies: [Int64: String], episodes: [Int64: String]) {
        var movieTitles = [Int64: String]()
        var episodeTitles = [Int64: String]()
        if movies, let items = try? await collectionItems(.movies) {
            for item in items {
                guard let movie = item.movie, let movieID = movie.identifiers.trakt else { continue }
                movieTitles[movieID] = movie.releaseYear.map { "\(movie.title) (\($0))" } ?? movie.title
            }
        }
        if episodes, let items = try? await collectionItems(.episodes) {
            for item in items {
                guard let episode = item.episode, let episodeID = episode.identifiers.trakt else { continue }
                let code = String(format: "S%02dE%02d", episode.season, episode.number)
                episodeTitles[episodeID] = [item.show?.title, code, episode.title].compactMap { $0 }.joined(separator: " · ")
            }
        }
        return (movieTitles, episodeTitles)
    }

    private func collectionItems(_ type: ListMediaType) async throws -> [CollectionItem] {
        try await withCheckedThrowingContinuation { continuation in
            TraktAPIProvider.fetchAllCollectionItems(slug: "me", type: type, extended: nil, sort: nil) { result in
                continuation.resume(with: result)
            }
        }
    }

    /// How many Library items Add and Remove would remove now, judged from the files already identified.
    func removalCount() async throws -> Int {
        let unaccounted = try await unaccounted(in: fetchLibrary()) { !$0.media.isEmpty && $0.status != .excluded }
        return unaccounted.movies.count + unaccounted.episodes.count
    }

    // MARK: - Danger Zone

    /// Forgets the log and what is known about every file, then reads the folders and Trakt again.
    func reset() {
        // A scan already running would find no file left and take the whole Library for unmatched.
        generation += 1
        forget()
        persist()
        publish()
        scan()
    }

    func libraryItemCount() async throws -> Int {
        let library = try await fetchLibrary()
        return library.movies.count + library.episodes.count
    }

    /// Removes everything from the Trakt Library. Library Sync is turned off first, or it would add its files back.
    func clearLibrary() async throws -> Int {
        let session = session
        setEnabled(false)
        isClearingLibrary = true
        defer { isClearingLibrary = false }
        await scanEnd()
        guard session == self.session else { throw CancellationError() }
        forgetFiles()
        persist()
        publish()

        let library = try await fetchLibrary()
        guard session == self.session else { throw CancellationError() }
        var removals = library.movies.keys.map { LibrarySyncMedia(type: .movie, traktID: $0, title: "") }
        removals += library.episodes.keys.map { LibrarySyncMedia(type: .episode, traktID: $0, title: "") }
        var removed = 0
        defer {
            if removed > 0 {
                record(LibrarySyncLogEntry(action: .removed, message: "Library cleared: \(removed) \(removed == 1 ? "item" : "items") removed"))
                persist()
                publish()
                CollectionManager.shared.refresh()
            }
        }
        for batch in LibrarySyncManager.batches(removals) {
            guard session == self.session else { throw CancellationError() }
            try await LibrarySyncMatcher.send(.syncCollection(items: LibrarySyncManager.items(batch.map { ($0, nil) }), remove: true))
            guard session == self.session else { throw CancellationError() }
            removed += batch.count
        }
        return removed
    }

    // MARK: - Undo

    func undo(_ entryID: UUID) {
        guard let entry = log.first(where: { $0.id == entryID }), entry.canUndo, let media = entry.media else { return }
        if entry.action == .removed, mode == .addAndRemove {
            SwiftMessages.show(message: String(localized: "Switch to Add Only first: Add and Remove would remove it again."))
            return
        }
        activeUndos += 1
        generation += 1
        _Concurrency.Task {
            defer {
                self.activeUndos -= 1
                self.persist()
                self.publish()
                self.scan()
            }
            await self.scanEnd()
            // Signing out or a reset empties the log: nothing of the previous account is sent or goes back into it.
            guard self.log.contains(where: { $0.id == entryID }) else { return }
            do {
                let isAdd = entry.action == .added
                try await LibrarySyncMatcher.send(.syncCollection(items: LibrarySyncManager.items([(media, isAdd ? nil : entry.collectedAt)]), remove: isAdd))
                guard let index = self.log.firstIndex(where: { $0.id == entryID }) else { return }
                self.log[index].isUndone = true
                if isAdd { self.leaveOut(media) }
                self.record(LibrarySyncLogEntry(action: isAdd ? .undidAdd : .undidRemove, media: media, fileName: entry.fileName, folder: self.folders.first { $0.id == entry.folderID }))
                CollectionManager.shared.refresh()
            } catch {
                SwiftMessages.show(message: String(localized: "Could not undo"), style: .error(error))
            }
        }
    }

    /// Without this the next scan would add the item again. A file that stands for other items too keeps them,
    /// or Add and Remove would remove those.
    private func leaveOut(_ media: LibrarySyncMedia) {
        for folderIndex in folders.indices {
            for fileIndex in folders[folderIndex].files.indices where folders[folderIndex].files[fileIndex].media.contains(media) {
                if folders[folderIndex].files[fileIndex].media.count > 1 {
                    folders[folderIndex].files[fileIndex].media.removeAll { $0 == media }
                } else {
                    folders[folderIndex].files[fileIndex].status = .excluded
                    folders[folderIndex].files[fileIndex].detail = "Left out because you undid its addition. Include it to add it again."
                }
            }
        }
    }

    // MARK: - State

    private static func items(_ media: [(LibrarySyncMedia, Date?)], metadata: [LibrarySyncMedia: CollectionSyncItems.Metadata] = [:]) -> CollectionSyncItems {
        CollectionSyncItems(movies: media.filter { $0.0.type == .movie }.map { CollectionSyncItems.Item(traktID: $0.0.traktID, collectedAt: $0.1, metadata: metadata[$0.0]) },
                            episodes: media.filter { $0.0.type == .episode }.map { CollectionSyncItems.Item(traktID: $0.0.traktID, collectedAt: $0.1, metadata: metadata[$0.0]) })
    }

    /// Trakt takes a limited number of items per request.
    private static func batches<T>(_ items: [T]) -> [[T]] {
        stride(from: 0, to: items.count, by: LibrarySyncManager.batchSize).map { Array(items[$0..<min($0 + LibrarySyncManager.batchSize, items.count)]) }
    }

    private static func describe(_ error: Error) -> String {
        if let error = error as? MoyaError, error.response?.statusCode == 420 {
            return "Your Trakt account has reached its Library limit."
        }
        return error.localizedDescription
    }

    private func updateFolder(_ folderID: UUID, _ update: (inout LibrarySyncFolder) -> Void) {
        guard let index = folders.firstIndex(where: { $0.id == folderID }) else { return }
        update(&folders[index])
    }

    private func file(_ key: FileKey) -> LibrarySyncFile? {
        folders.first { $0.id == key.folderID }?.files.first { $0.name == key.name }
    }

    private func updateFile(_ key: FileKey, _ update: (inout LibrarySyncFile) -> Void) {
        guard let folderIndex = folders.firstIndex(where: { $0.id == key.folderID }),
              let fileIndex = folders[folderIndex].files.firstIndex(where: { $0.name == key.name }) else { return }
        update(&folders[folderIndex].files[fileIndex])
    }

    private func record(_ entry: LibrarySyncLogEntry) {
        // A failure that repeats on every scan is logged once.
        if entry.action == .failed, let last = log.first, last.action == .failed, last.message == entry.message { return }
        log.insert(entry, at: 0)
        if log.count > LibrarySyncManager.logLimit {
            log.removeLast(log.count - LibrarySyncManager.logLimit)
        }
    }

    /// A month is enough to undo or look into a change, and keeps the log small after years of use.
    private func pruneLog() {
        guard let cutoff = Calendar.current.date(byAdding: .month, value: -1, to: Date()) else { return }
        log.removeAll { $0.date < cutoff }
    }

    private func persist() {
        let stored = folders.map { folder -> LibrarySyncFolder in
            var folder = folder
            folder.files = []
            return folder
        }
        if let data = try? JSONEncoder().encode(stored) {
            UserDefaults.standard.set(data, forKey: LibrarySyncManager.foldersKey)
        }
        TinyStorage.cache.store(Dictionary(uniqueKeysWithValues: folders.map { ($0.id.uuidString, $0.files) }), forKey: LibrarySyncManager.filesKey)
        TinyStorage.cache.store(log, forKey: LibrarySyncManager.logKey)
    }

    private func publish() {
        onChange.0.broadcast(snapshot)
    }
}
#endif
