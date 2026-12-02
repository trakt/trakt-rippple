//
//  BrowseTableViewCell.swift
//  Rippple
//
//  Created by Kevin Cador on 16/06/2023.
//  Copyright © Trakt. All rights reserved.
//

import LRUCache
import Receiver
import TinyStorage
import UIKit

class BrowseTableViewCell: TintedCanvasTableViewCell {
    private struct CacheKey: Hashable {
        let section: String
        let path: String
        let query: String
        let limit: Int?
        let usesUSCatalogue: Bool
        /// A list that lands after a sign-out is saved under the account it was loaded for, where no other account reads it.
        let account: String

        init(filter: SavedFilter) {
            let filter = filter.normalized
            section = filter.section
            path = filter.path
            query = filter.query
            limit = filter.limit
            usesUSCatalogue = StreamingServicesManager.shared.usesUSCatalogue(path: filter.path, query: filter.query)
            account = UserManager.shared.currentUser?.slug ?? ""
        }

        var storageKey: String {
            [account, section, path, query, limit.map(String.init) ?? "", String(usesUSCatalogue)].joined(separator: "\n")
        }
    }

    private struct CacheEntry: Codable {
        let items: [MediaModel]
        let notes: [String?]?
        let expirationDate: Date
    }

    /// Rails reload on their own triggers, such as a watch, and on a pull to refresh.
    private static let cacheLifetime: TimeInterval = 30 * 60
    /// This Week's lists are all replaced when a new week is published, and last week's must not show after that:
    /// they keep a short life, and a saved one never shows while the new one loads.
    private static let weeklyListCacheLifetime: TimeInterval = 2 * 60
    private static let weeklyListPaths = Set(BrowseConfigManager.shared.newAndHot
        .components(separatedBy: .newlines)
        .compactMap { line -> String? in
            guard let data = line.data(using: .utf8),
                  let module = try? JSONDecoder().decode(BrowseViewController.ModuleType.self, from: data),
                  module.filter.path.isEmpty == false else { return nil }
            return module.filter.path
        })

    private static func isWeeklyList(_ filter: SavedFilter) -> Bool {
        weeklyListPaths.contains(filter.path)
    }

    private static func expirationDate(for filter: SavedFilter) -> Date {
        Date().addingTimeInterval(isWeeklyList(filter) ? weeklyListCacheLifetime : cacheLifetime)
    }

    /// A saved list older than this is not worth showing while the new one loads.
    private static let maximumStaleAge: TimeInterval = 7 * 24 * 60 * 60
    private static let cache = LRUCache<CacheKey, CacheEntry>(countLimit: 30)
    /// The rails' last lists, so a rail fills in at launch before the network answers.
    private static let storage = TinyStorage(insideDirectory: URL.cachesDirectory, name: "rippple-browse-rails")
    /// A save writes the whole store again, so saves and removals stay off the main thread. Reads wait on this queue
    /// too, so a read never passes a save or a removal that was asked for before it.
    private static let storageQueue = DispatchQueue(label: "tv.trakt.rippple.browse-rails-storage", qos: .utility)
    /// Counts the removals, so a saved list being read while one happens is not kept. Removals and the saved lists
    /// put in memory take the lock, which the launch preload does off the main thread: no rail can find in memory a
    /// list that was just removed.
    private static var removalCount = 0
    private static let removalLock = NSLock()

    private static var currentRemovalCount: Int {
        removalLock.lock()
        defer { removalLock.unlock() }
        return removalCount
    }

    private static func keepSavedEntry(_ entry: CacheEntry, forKey key: CacheKey, unlessRemovedSince removalCount: Int) {
        removalLock.lock()
        defer { removalLock.unlock() }
        // Another cell of the same rail may have loaded a newer list in the meantime.
        guard removalCount == BrowseTableViewCell.removalCount, cache.value(forKey: key) == nil else { return }
        cache.setValue(entry, forKey: key, cost: entry.items.count)
    }

    @IBOutlet var collectionView: UICollectionView!

    @IBOutlet var pageControl: UIPageControl?

    weak var presentingViewController: UIViewController?

    var savedFilter: SavedFilter? {
        didSet {
            fetchItems()
        }
    }

    var actionButtonStyle: ShelfBrowseActionButtonStyle = .none {
        didSet {
            if actionButtonStyle != oldValue {
                collectionView?.reloadData()
            }
        }
    }

    private var task: Task<Void, Error>? {
        willSet {
            task?.cancel()
        }
    }

    deinit {
        task?.cancel()
    }

    var notes: [String?]?
    private var items: [MediaModel]? {
        didSet {
            DispatchQueue.main.async {
                self.collectionView?.reloadData()
                self.pageControl?.numberOfPages = self.items?.count ?? 0
            }
        }
    }

    private let disposeBag = DisposeBag()
    private var fetchedUSCatalogue = false

    private let contextMenu = ContextMenuHelper()
    private var didConfigureCollectionView = false

    private var isPosterRail: Bool {
        reuseIdentifier == "L1" || reuseIdentifier == "L2" || reuseIdentifier == "XL1"
    }

    /// A new cell still has the size from its XIB when it loads its poster, too small for the bigger rails. With notes
    /// under it the poster is a little smaller than this.
    private var railPosterSize: CGSize {
        CGSize(width: collectionView.bounds.height * 2 / 3, height: collectionView.bounds.height)
    }

    private func note(at indexPath: IndexPath) -> String? {
        guard let notes = notes, notes.indices.contains(indexPath.row) else { return nil }
        return notes[indexPath.row]
    }

    private func media(at indexPath: IndexPath) -> MediaModel? {
        guard let items = items, items.indices.contains(indexPath.row) else { return nil }
        return items[indexPath.row]
    }

    override func awakeFromNib() {
        super.awakeFromNib()

        configureCollectionViewIfNeeded()
    }

    func configureCollectionViewIfNeeded() {
        guard !didConfigureCollectionView, collectionView != nil else { return }
        didConfigureCollectionView = true

        collectionView?.allowsFocus = false
        collectionView?.delegate = self
        collectionView?.dataSource = self
        collectionView?.dragDelegate = self

        backgroundColor = .clear
        collectionView.backgroundColor = .clear

        if reuseIdentifier == "C1" {
            collectionView.collectionViewLayout = carouselBannerSection()
            collectionView.prefetchDataSource = self
        } else if reuseIdentifier == "L3" {
            collectionView.collectionViewLayout = L3Section()
        } else if isPosterRail {
            collectionView.collectionViewLayout = LSection()
        } else if reuseIdentifier == "G1" {
            collectionView.collectionViewLayout = GSection()
        } else if reuseIdentifier == "List" {
            collectionView.collectionViewLayout = listSection()
        }

        collectionView?.dragInteractionEnabled = UserDefaults.standard.bool(forKey: "GeneralSettings.dragging")

        dragEnabledReceiver.listen { [weak self] _ in
            guard let self = self else { return }
            self.collectionView?.dragInteractionEnabled = UserDefaults.standard.bool(forKey: "GeneralSettings.dragging")
        }.disposed(by: disposeBag)

        toWatchTitlesReceiver.listen { [weak self] _ in
            guard let self = self else { return }
            self.collectionView?.reloadData()
        }.disposed(by: disposeBag)

        episodeImagesReceiver.listen { [weak self] _ in
            guard let self = self else { return }
            self.collectionView?.reloadData()
        }.disposed(by: disposeBag)

        collectionView.register(UINib(nibName: "L1BrowseCollectionViewCell", bundle: nil), forCellWithReuseIdentifier: "cell")
        collectionView.register(UINib(nibName: "C2BrowseCollectionViewCell", bundle: nil), forCellWithReuseIdentifier: "C2")
        collectionView.register(UINib(nibName: "TopBrowseCollectionViewCell", bundle: nil), forCellWithReuseIdentifier: "T1")
        collectionView.register(UINib(nibName: "ToWatchBrowseCollectionViewCell", bundle: nil), forCellWithReuseIdentifier: "ToWatch")
        collectionView.register(UINib(nibName: "StandardHistoryBrowseCollectionViewCell", bundle: nil), forCellWithReuseIdentifier: "History")
        collectionView.register(UINib(nibName: "L2BrowseCollectionViewCell", bundle: nil), forCellWithReuseIdentifier: "cell with notes")
        collectionView.register(UINib(nibName: "G1BrowseCollectionViewCell", bundle: nil), forCellWithReuseIdentifier: "G1")
        collectionView.register(ListBrowseCollectionViewCell.self, forCellWithReuseIdentifier: "List")

        if let pageControl = pageControl {
            pageControl.numberOfPages = items?.count ?? 0
            let progress = UIPageControlTimerProgress(preferredDuration: 8)
            progress.delegate = self
            progress.resetsToInitialPageAfterEnd = true
            pageControl.progress = progress
            progress.resumeTimer()
        }

        onListChangedReceiver.hotOnly().listen { [weak self] lists in
            guard let self = self, let savedFilter = self.savedFilter else { return }
            // Smart list items depend on their definition, which may have just changed.
            if lists.contains(where: { $0.isSmartList && $0.isSource(of: savedFilter) }) {
                self.fetchItems(ignoringCache: true)
            }
        }.disposed(by: disposeBag)

        onLastWatchedEpisodeActivitiesChangedReceiver.listen { [weak self] _ in
            guard let self = self else { return }
            if self.reuseIdentifier != "History" { return }
            self.fetchItems(ignoringCache: true)
        }.disposed(by: disposeBag)

        onLastWatchedMovieActivitiesChangedReceiver.listen { [weak self] _ in
            guard let self = self else { return }
            if self.reuseIdentifier != "History" { return }
            self.fetchItems(ignoringCache: true)
        }.disposed(by: disposeBag)

        applicationLifecycleReceiver.listen { [weak self] applicationLifecycle in
            guard let self = self else { return }
            switch applicationLifecycle {
            case .didFinishLaunching:
                break
            case .didBecomeActive(let time):
                if time > 60 * 60 * 1 {
                    self.fetchItems(ignoringCache: true)
                }
            case .didEnterBackground:
                break
            }
        }.disposed(by: disposeBag)

        onEpisodeToWatchChangedReceiver.hotOnly().listen { [weak self] _ in
            guard let self = self else { return }
            if self.savedFilter?.section == "episodes_to_watch" {
                self.fetchItems()
            } else if self.savedFilter?.section == "pinned_to_watch" {
                self.fetchItems()
            } else if self.savedFilter?.section == "unpinned_to_watch" {
                self.fetchItems()
            }
        }.disposed(by: disposeBag)

        onMovieToWatchChangedReceiver.hotOnly().listen { [weak self] _ in
            guard let self = self else { return }
            if self.savedFilter?.section == "movies_to_watch" {
                self.fetchItems()
            }
        }.disposed(by: disposeBag)

        onCompletedShowsChangedReceiver.hotOnly().listen { [weak self] _ in
            guard let self = self else { return }
            if self.savedFilter?.section != "CompletedShows" { return }
            self.fetchItems()
        }.disposed(by: disposeBag)

        onDroppedShowsChangedReceiver.hotOnly().listen { [weak self] _ in
            guard let self = self else { return }
            if self.savedFilter?.section != "DroppedShows" { return }
            self.fetchItems()
        }.disposed(by: disposeBag)

        onPinnedShowsToWatchChangedReceiver.hotOnly().listen { [weak self] _ in
            guard let self = self else { return }
            if self.savedFilter?.section != "PinnedShows" { return }
            self.fetchItems()
        }.disposed(by: disposeBag)

        onPinnedMoviesToWatchChangedReceiver.hotOnly().listen { [weak self] _ in
            guard let self = self else { return }
            if self.savedFilter?.section != "PinnedMovies" { return }
            self.fetchItems()
        }.disposed(by: disposeBag)

        onSyncWatchedMoviesChangedReceiver.hotOnly().listen { [weak self] _ in
            guard let self = self else { return }
            if self.savedFilter?.path != "/users/me/watched/movies" { return }
            self.fetchItems(ignoringCache: true)
        }.disposed(by: disposeBag)

        onSyncWatchedMoviesChangedReceiver.hotOnly().listen { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.displayItemsAgainAfterWatch()
            }
        }.disposed(by: disposeBag)

        onSyncWatchedShowsChangedReceiver.hotOnly().listen { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.displayItemsAgainAfterWatch()
            }
        }.disposed(by: disposeBag)

        onCompletedShowsChangedReceiver.hotOnly().listen { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.displayItemsAgainAfterWatch()
            }
        }.disposed(by: disposeBag)

        onSyncWatchedShowsChangedReceiver.hotOnly().listen { [weak self] _ in
            guard let self = self else { return }
            if self.savedFilter?.path != "/users/me/watched/shows" { return }
            self.fetchItems(ignoringCache: true)
        }.disposed(by: disposeBag)

        // Results fetched before the user's country was known may be unfiltered; replacing the task drops them.
        onStreamingServicesChangedReceiver.listen { [weak self] in
            guard let self = self,
                  let filter = self.savedFilter,
                  StreamingServicesManager.shared.usesUSCatalogue(path: filter.path, query: filter.query) != self.fetchedUSCatalogue else {
                return
            }
            self.fetchItems()
        }.disposed(by: disposeBag)
    }

    private func fetchItems(ignoringCache: Bool = false) {
        task = nil
        notes = nil

        guard let filter = savedFilter else { return }
        fetchedUSCatalogue = StreamingServicesManager.shared.usesUSCatalogue(path: filter.path, query: filter.query)

        if reuseIdentifier == "History" {
            fetchHistory(filter: filter, ignoringCache: ignoringCache)
            return
        }

        if filter.section == "episodes_to_watch" {
            items = EpisodeToWatchManager.shared.filteredMediaModels
            return
        }
        if filter.section == "movies_to_watch" {
            items = MovieToWatchManager.shared.filteredMediaModels
            return
        }
        if filter.section == "pinned_to_watch" {
            items = EpisodeToWatchManager.shared.filteredMediaModels.filter { $0.show?.isPinned == true }
            return
        }
        if filter.section == "unpinned_to_watch" {
            items = EpisodeToWatchManager.shared.filteredMediaModels.filter { $0.show?.isPinned == false }
            return
        }
        if filter.section == "CompletedShows" {
            items = CompletedShowsManager.shared.completedShowsModels
            return
        }
        if filter.section == "DroppedShows" {
            items = DroppedShowsManager.shared.droppedShowsModels
            return
        }
        if filter.section == "PinnedShows" {
            items = PinnedShowsManager.shared.pinnedShows.compactMap { $0.mediaModel }
            return
        }
        if filter.section == "PinnedMovies" {
            items = PinnedMoviesManager.shared.pinnedMovies.compactMap { $0.mediaModel }
            return
        }

        let cacheKey = CacheKey(filter: filter)
        let readsSavedEntry: Bool
        if ignoringCache {
            BrowseTableViewCell.removeEntry(forKey: cacheKey)
            readsSavedEntry = false
        } else if let entry = BrowseTableViewCell.cache.value(forKey: cacheKey) {
            if show(entry, for: filter) { return }
            readsSavedEntry = false
        } else {
            readsSavedEntry = true
        }

        task = Task {
            if readsSavedEntry {
                let savedEntry = await BrowseTableViewCell.savedEntry(forKey: cacheKey)
                if Task.isCancelled { return }
                if let savedEntry, self.show(savedEntry, for: filter) { return }
            }

            let entry: CacheEntry
            if filter.section == "trending_and_recommended" {
                entry = try await CacheEntry(items: self.fetchTrendingAndRecommended(),
                                             notes: nil,
                                             expirationDate: Date().addingTimeInterval(BrowseTableViewCell.cacheLifetime))
            } else if filter.path.localizedStandardContains("27798283") || filter.path.localizedStandardContains("27798281") || filter.path.localizedStandardContains("27798291") || filter.path.localizedStandardContains("27798288") || filter.path.localizedStandardContains("27798292") {
                let mediaItems = try await StreamingServicesManager.shared.removingWatched(from: self.fetch(filter: filter), filter: filter)
                entry = CacheEntry(items: mediaItems.compactMap { MediaModel(item: $0) },
                                   notes: mediaItems.map { $0.notes },
                                   expirationDate: BrowseTableViewCell.expirationDate(for: filter))
            } else {
                let items = try await self.fetchRemovingWatched(filter: filter).compactMap { MediaModel(item: $0) }
                entry = CacheEntry(items: items,
                                   notes: nil,
                                   expirationDate: BrowseTableViewCell.expirationDate(for: filter))
            }
            if Task.isCancelled { return }

            BrowseTableViewCell.store(entry, forKey: cacheKey)
            self.notes = entry.notes
            self.items = BrowseTableViewCell.displayedItems(of: entry, for: filter)
        }
    }

    /// Shows a stored list and tells whether it is still current. A list past its time shows while the new one loads.
    private func show(_ entry: CacheEntry, for filter: SavedFilter) -> Bool {
        let isCurrent = entry.expirationDate > Date()
        if isCurrent || BrowseTableViewCell.isWeeklyList(filter) == false {
            let displayedItems = BrowseTableViewCell.displayedItems(of: entry, for: filter)
            // Showing the list that is already there would reload the rail and blank its posters for a moment.
            if displayedItems != items || entry.notes != notes {
                notes = entry.notes
                items = displayedItems
            }
        }
        return isCurrent
    }

    /// A watch only takes titles out of the rails that leave the watched ones out when they display their list: the
    /// stored list is displayed again, without loading a new one.
    private func displayItemsAgainAfterWatch() {
        guard let filter = savedFilter,
              filter.section == "trending_and_recommended" || StreamingServicesManager.shared.removesWatchedLocally(filter: filter) else {
            return
        }
        fetchItems()
    }

    /// The watched titles are left out when a list is displayed, not only when it loads: a stored list can be shown
    /// for a while after a watch. The mix keeps every title it ranked for this.
    private static func displayedItems(of entry: CacheEntry, for filter: SavedFilter) -> [MediaModel] {
        // Notes go with their titles by position.
        if entry.notes == nil, StreamingServicesManager.shared.removesWatchedLocally(filter: filter) {
            return StreamingServicesManager.shared.removingWatched(from: entry.items)
        }
        guard filter.section == "trending_and_recommended" else { return entry.items }

        let unwatched = entry.items.filter { media in
            switch media {
            case .movie(let movie):
                return movie.isWatched == false
            case .show(let show):
                return show.isCompleted == false
            default:
                return true
            }
        }
        return Array(unwatched.prefix(30))
    }

    private func fetchHistory(filter: SavedFilter, ignoringCache: Bool) {
        let cacheKey = CacheKey(filter: filter)
        let readsSavedEntry: Bool
        if ignoringCache {
            BrowseTableViewCell.removeEntry(forKey: cacheKey)
            readsSavedEntry = false
        } else if let entry = BrowseTableViewCell.cache.value(forKey: cacheKey) {
            if show(entry, for: filter) { return }
            readsSavedEntry = false
        } else {
            readsSavedEntry = true
        }

        task = Task { () async throws in
            if readsSavedEntry {
                let savedEntry = await BrowseTableViewCell.savedEntry(forKey: cacheKey)
                if Task.isCancelled { return }
                if let savedEntry, self.show(savedEntry, for: filter) { return }
            }
            self.requestHistory(cacheKey: cacheKey)
        }
    }

    private func requestHistory(cacheKey: CacheKey) {
        TraktAPIProvider.provider.request(.history(slug: "me",
                                                   type: nil,
                                                   id: nil,
                                                   pageInfo: PageInfo.firstPage(with: 25),
                                                   endDate: nil), callbackQueue: .global(qos: .userInitiated)) { [weak self] result in
            guard let self = self else { return }

            switch result {
            case .success(let moyaResponse):
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()

                    let fetchedActivities = try response.map([HistoryItem].self, using: TraktAPIProvider.decoder)
                    let items = fetchedActivities.compactMap { MediaModel(item: $0) }
                    let entry = CacheEntry(items: items,
                                           notes: nil,
                                           expirationDate: Date().addingTimeInterval(Self.cacheLifetime))
                    BrowseTableViewCell.store(entry, forKey: cacheKey)

                    DispatchQueue.main.async {
                        self.items = items
                    }
                } catch {
                    print("Error Fetching History \(error)")
                }
            case .failure(let error):
                print("Error Fetching History \(error)")
            }
        }
    }

    /// The rail's saved list, which can be past its expiration date. It is read off the main thread, where the store
    /// can be busy saving or cleaning up.
    private static func savedEntry(forKey key: CacheKey) async -> CacheEntry? {
        let removalCount = currentRemovalCount
        let savedEntry = await withCheckedContinuation { continuation in
            storageQueue.async {
                continuation.resume(returning: storage.retrieve(type: CacheEntry.self, forKey: key.storageKey))
            }
        }
        if let savedEntry, savedEntry.expirationDate.addingTimeInterval(maximumStaleAge) > Date() {
            keepSavedEntry(savedEntry, forKey: key, unlessRemovedSince: removalCount)
        }
        // After a removal the saved list was not kept, and only a list loaded since is there.
        return cache.value(forKey: key)
    }

    private static func store(_ entry: CacheEntry, forKey key: CacheKey) {
        cache.setValue(entry, forKey: key, cost: entry.items.count)
        storageQueue.async {
            storage.store(entry, forKey: key.storageKey)
        }
    }

    private static func removeEntry(forKey key: CacheKey) {
        removalLock.lock()
        removalCount += 1
        cache.removeValue(forKey: key)
        removalLock.unlock()
        storageQueue.async {
            storage.remove(key: key.storageKey)
        }
    }

    static func removeCachedItems(for filter: SavedFilter) {
        removeEntry(forKey: CacheKey(filter: filter))
    }

    static func removeAllCachedItems() {
        removalLock.lock()
        removalCount += 1
        cache.removeAll()
        removalLock.unlock()
        storageQueue.async {
            storage.reset()
        }
    }

    /// Reads the saved lists of the rails Browse opens on into memory before they are asked for. At launch the main
    /// thread is busy, and a rail that has to wait for its turn there twice shows up most of a second late.
    static func preloadSavedItems() {
        let keys = BrowseConfigManager.shared.startingConfig
            .components(separatedBy: .newlines)
            .compactMap { line -> CacheKey? in
                guard let data = line.data(using: .utf8),
                      let module = try? JSONDecoder().decode(BrowseViewController.ModuleType.self, from: data) else {
                    return nil
                }
                return CacheKey(filter: module.filter)
            }
        let removalCount = currentRemovalCount

        storageQueue.async(qos: .userInitiated) {
            for key in keys where cache.value(forKey: key) == nil {
                guard let entry = storage.retrieve(type: CacheEntry.self, forKey: key.storageKey),
                      entry.expirationDate.addingTimeInterval(maximumStaleAge) > Date() else { continue }
                keepSavedEntry(entry, forKey: key, unlessRemovedSince: removalCount)
            }
        }
    }

    /// Rails that are no longer shown would stay saved forever: their lists go once they are too old to show. It waits
    /// for launch to be over, when rails read their saved lists on the same queue.
    static func removeStaleSavedItems() {
        storageQueue.asyncAfter(deadline: .now() + 10) {
            let staleKeys = storage.allKeys.map(\.rawValue).filter { storageKey in
                guard let entry = storage.retrieve(type: CacheEntry.self, forKey: storageKey) else { return true }
                return entry.expirationDate.addingTimeInterval(maximumStaleAge) <= Date()
            }
            guard staleKeys.isEmpty == false else { return }

            let removals: [String: (any Codable)?] = Dictionary(uniqueKeysWithValues: staleKeys.map { ($0, nil) })
            storage.bulkStore(items: removals)
        }
    }

    /// Watched titles are removed locally from US catalogue results, so a few more pages keep the rail filled.
    private func fetchRemovingWatched(filter: SavedFilter) async throws -> [MediaItem] {
        let limit = filter.limit ?? 30
        var items = try await StreamingServicesManager.shared.removingWatched(from: fetch(filter: filter), filter: filter)
        guard StreamingServicesManager.shared.removesWatchedLocally(filter: filter) else { return items }

        for page in 2...4 where items.count < limit && !Task.isCancelled {
            // A later page failing keeps the titles already loaded.
            guard let pageItems = try? await fetch(filter: filter, page: page), !pageItems.isEmpty else { break }
            items += StreamingServicesManager.shared.removingWatched(from: pageItems, filter: filter)
        }
        return Array(items.prefix(limit))
    }

    /// What's trending mixed with what Trakt recommends, the best placed in both lists first. The fully watched titles
    /// are left out when the list is displayed.
    private func fetchTrendingAndRecommended() async throws -> [MediaModel] {
        async let trendingItems = fetch(filter: SavedFilter(section: "movies,shows", name: "", path: "/media/trending", query: "", limit: 40))
        async let recommendedItems = try? fetch(filter: SavedFilter(section: "movies,shows", name: "", path: "/media/recommendations", query: "", limit: 40))
        let trending = try await trendingItems.compactMap { MediaModel(item: $0) }
        let recommended = await(recommendedItems ?? []).compactMap { MediaModel(item: $0) }

        // A title scores for its place in each list, so one in both lists passes the ones around it that are in a single list.
        var scores = [MediaModel: Double]()
        for (place, media) in recommended.enumerated() {
            scores[media, default: 0] += 1 / (Double(place) + 10)
        }
        // Half a place behind, so at the same place the recommended title comes first.
        for (place, media) in trending.enumerated() {
            scores[media, default: 0] += 1 / (Double(place) + 10.5)
        }

        return scores.keys.sorted { scores[$0, default: 0] > scores[$1, default: 0] }
    }

    private func fetch(filter: SavedFilter, page: Int = 1) async throws -> [MediaItem] {
        let filter = filter.normalized
        var pageInfo = PageInfo.firstPage(with: filter.limit ?? 30)
        pageInfo.page = page
        return try await withCheckedThrowingContinuation { continuation in
            TraktAPIProvider.provider.request(.savedFilter(section: filter.section,
                                                           path: filter.path,
                                                           query: filter.query,
                                                           pageInfo: pageInfo),
                                              callbackQueue: DispatchQueue.global(qos: .userInitiated)) { result in
                switch result {
                case .success(let moyaResponse):
                    do {
                        let response = try moyaResponse.filterSuccessfulStatusCodes()

                        if filter.path == "/shows/popular" {
                            let items = try response.map([Show].self, using: TraktAPIProvider.decoder).map { MediaItem(movie: nil, show: $0, episode: nil, season: nil, list: nil, watchers: nil, listedAt: nil, collectedAt: nil, lastCollectedAt: nil, hiddenAt: nil, notes: nil) }
                            continuation.resume(returning: items)
                        } else if filter.path == "/movies/popular" {
                            let items = try response.map([Movie].self, using: TraktAPIProvider.decoder).map { MediaItem(movie: $0, show: nil, episode: nil, season: nil, list: nil, watchers: nil, listedAt: nil, collectedAt: nil, lastCollectedAt: nil, hiddenAt: nil, notes: nil) }
                            continuation.resume(returning: items)
                        } else if filter.path == "/recommendations/shows" {
                            let items = try response.map([Show].self, using: TraktAPIProvider.decoder).map { MediaItem(movie: nil, show: $0, episode: nil, season: nil, list: nil, watchers: nil, listedAt: nil, collectedAt: nil, lastCollectedAt: nil, hiddenAt: nil, notes: nil) }
                            continuation.resume(returning: items)
                        } else if filter.path == "/recommendations/movies" {
                            let items = try response.map([Movie].self, using: TraktAPIProvider.decoder).map { MediaItem(movie: $0, show: nil, episode: nil, season: nil, list: nil, watchers: nil, listedAt: nil, collectedAt: nil, lastCollectedAt: nil, hiddenAt: nil, notes: nil) }
                            continuation.resume(returning: items)
                        } else if filter.section == "WatchedItem" {
                            let items = try response.map([WatchedItem].self, using: TraktAPIProvider.decoder).map { MediaItem(movie: $0.movie, show: $0.show, episode: nil, season: nil, list: nil, watchers: nil, listedAt: nil, collectedAt: nil, lastCollectedAt: nil, hiddenAt: nil, notes: nil) }
                            continuation.resume(returning: items)
                        } else {
                            let items = try response.map([MediaItem].self, using: TraktAPIProvider.decoder).filter { media in
                                media.movie != nil || media.season != nil || media.episode != nil || media.show != nil
                            }
                            continuation.resume(returning: items)
                        }
                    } catch {
                        continuation.resume(throwing: error)
                    }
                case .failure(let error):
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        if superview == nil {
            if let progress = pageControl?.progress as? UIPageControlTimerProgress {
                progress.pauseTimer()
            }
        } else {
            if let progress = pageControl?.progress as? UIPageControlTimerProgress {
                progress.resumeTimer()
            }
        }
    }

    fileprivate var shouldUpdatePageControl = true
    private func carouselBannerSection() -> UICollectionViewLayout {
        let itemSize = NSCollectionLayoutSize(
            widthDimension: .fractionalWidth(1),
            heightDimension: .fractionalHeight(1)
        )
        let item = NSCollectionLayoutItem(layoutSize: itemSize)
        item.contentInsets = NSDirectionalEdgeInsets(top: 0,
                                                     leading: 5,
                                                     bottom: 0,
                                                     trailing: 5)
        let groupSize = NSCollectionLayoutSize(
            widthDimension: .fractionalWidth(0.95),
            heightDimension: .fractionalHeight(1)
        )
        let group = NSCollectionLayoutGroup.horizontal(
            layoutSize: groupSize,
            subitems: [item]
        )
        let section = NSCollectionLayoutSection(group: group)
        section.orthogonalScrollingBehavior = .groupPagingCentered
        section.visibleItemsInvalidationHandler = { [weak self] _, _, _ in
            guard let self = self else { return }
            if self.shouldUpdatePageControl == false { return }
            guard let progress = self.pageControl?.progress as? UIPageControlTimerProgress else { return }
            if progress.isProgressVisible == false { return }

            progress.delegate = nil
            progress.pauseTimer()
            if let indexPath = self.collectionView.indexPathForItem(at: self.collectionView.center) {
                self.pageControl?.currentPage = indexPath.row
            }
            progress.delegate = self
            progress.resumeTimer()
        }

        return UICollectionViewCompositionalLayout(section: section)
    }

    private func L3Section() -> UICollectionViewLayout {
        let smallItemSize = NSCollectionLayoutSize(widthDimension: .estimated(50),
                                                   heightDimension: .fractionalHeight(0.5))
        let smallItem = NSCollectionLayoutItem(layoutSize: smallItemSize)

        let nestedGroupSize = NSCollectionLayoutSize(widthDimension: .estimated(50),
                                                     heightDimension: .fractionalHeight(1))
        let nestedGroup = NSCollectionLayoutGroup.vertical(layoutSize: nestedGroupSize,
                                                           repeatingSubitem: smallItem,
                                                           count: 2)
        nestedGroup.interItemSpacing = .fixed(6)

        let outerGroupSize = NSCollectionLayoutSize(widthDimension: .estimated(collectionView.bounds.width),
                                                    heightDimension: .fractionalHeight(1))
        let outerGroup = NSCollectionLayoutGroup.horizontal(layoutSize: outerGroupSize,
                                                            subitems: [nestedGroup])

        let section = NSCollectionLayoutSection(group: outerGroup)
        section.orthogonalScrollingBehavior = .continuous
        section.interGroupSpacing = 6
        section.contentInsets = .init(top: 0, leading: 12, bottom: 0, trailing: 12)

        return UICollectionViewCompositionalLayout(section: section)
    }

    private func LSection() -> UICollectionViewLayout {
        let itemSize = NSCollectionLayoutSize(widthDimension: .estimated(50),
                                              heightDimension: .fractionalHeight(1))
        let item = NSCollectionLayoutItem(layoutSize: itemSize)

        let groupSize = NSCollectionLayoutSize(widthDimension: .estimated(collectionView.bounds.width),
                                               heightDimension: .fractionalHeight(1))
        let group = NSCollectionLayoutGroup.horizontal(layoutSize: groupSize,
                                                       subitems: [item])
        group.interItemSpacing = .fixed(8)

        let section = NSCollectionLayoutSection(group: group)
        section.orthogonalScrollingBehavior = .continuous
        section.interGroupSpacing = 6
        section.contentInsets = .init(top: 0, leading: 12, bottom: 0, trailing: 12)

        return UICollectionViewCompositionalLayout(section: section)
    }

    private func GSection() -> UICollectionViewLayout {
        let itemSize = NSCollectionLayoutSize(widthDimension: .fractionalHeight(1.6),
                                              heightDimension: .fractionalHeight(1))
        let item = NSCollectionLayoutItem(layoutSize: itemSize)

        let groupSize = NSCollectionLayoutSize(widthDimension: .estimated(collectionView.bounds.width),
                                               heightDimension: .fractionalHeight(1))
        let group = NSCollectionLayoutGroup.horizontal(layoutSize: groupSize,
                                                       subitems: [item])
        group.interItemSpacing = .fixed(8)

        let section = NSCollectionLayoutSection(group: group)
        section.orthogonalScrollingBehavior = .continuous
        section.interGroupSpacing = 6
        section.contentInsets = .init(top: 0, leading: 12, bottom: 0, trailing: 12)

        return UICollectionViewCompositionalLayout(section: section)
    }

    private func listSection() -> UICollectionViewLayout {
        return UICollectionViewCompositionalLayout { _, environment in
            let width = environment.container.effectiveContentSize.width
            let isCompact = environment.traitCollection.horizontalSizeClass == .compact
            let groupWidth: CGFloat

            if isCompact {
                groupWidth = max(280, width - 64)
            } else {
                let twoColumnWidth = floor((width - 56) / 2)
                groupWidth = min(430, max(340, twoColumnWidth))
            }

            let itemSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1),
                                                  heightDimension: .fractionalHeight(1.0 / 3.0))
            let item = NSCollectionLayoutItem(layoutSize: itemSize)

            let groupSize = NSCollectionLayoutSize(widthDimension: .absolute(groupWidth),
                                                   heightDimension: .fractionalHeight(1))
            let group = NSCollectionLayoutGroup.vertical(layoutSize: groupSize,
                                                         repeatingSubitem: item,
                                                         count: 3)

            let section = NSCollectionLayoutSection(group: group)
            section.orthogonalScrollingBehavior = isCompact ? .groupPaging : .continuous
            section.interGroupSpacing = isCompact ? 16 : 32
            section.contentInsets = .init(top: 0, leading: 12, bottom: 0, trailing: 12)

            return section
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()

        notes = nil
        items = nil

        task?.cancel()

        guard let progress = pageControl?.progress as? UIPageControlTimerProgress else { return }
        progress.currentProgress = 0
    }
}

extension BrowseTableViewCell: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        if let progress = pageControl?.progress as? UIPageControlTimerProgress {
            progress.pauseTimer()
        }

        if let cell = collectionView.cellForItem(at: indexPath) as? L1BrowseCollectionViewCell {
            contextMenu.cell = cell
            contextMenu.controller = presentingViewController

            return UIContextMenuConfiguration(identifier: nil, previewProvider: {
                self.contextMenu.previewViewController
            }, actionProvider: { _ in
                self.contextMenu.menu
            })
        }

        if let cell = collectionView.cellForItem(at: indexPath) as? TopBrowseCollectionViewCell {
            contextMenu.cell = cell
            contextMenu.controller = presentingViewController

            return UIContextMenuConfiguration(identifier: nil, previewProvider: {
                nil
                // return self.contextMenu.previewViewController
            }, actionProvider: { _ in
                self.contextMenu.menu
            })
        }

        if let cell = collectionView.cellForItem(at: indexPath) as? ToWatchBrowseCollectionViewCell {
            contextMenu.cell = cell
            contextMenu.controller = presentingViewController

            return UIContextMenuConfiguration(identifier: nil, previewProvider: {
                nil
                // return self.contextMenu.previewViewController
            }, actionProvider: { [weak self] _ in
                guard let self = self else { return UIMenu(children: []) }
                let dynamicAction = UIDeferredMenuElement.uncached { [weak self] completion in
                    guard let self = self else {
                        completion([])
                        return
                    }
                    Task { [weak self] in
                        guard let self = self else {
                            completion([])
                            return
                        }
                        guard let progress = await self.contextMenu.media.progress() else {
                            completion(self.contextMenu.toWatchMenu.children)
                            return
                        }

                        if let nextToRewatch = progress.nextToRewatch {
                            TraktAPIProvider.provider.request(TraktAPIService.episode(id: String(self.contextMenu.media.show!.identifiers.trakt!),
                                                                                      season: nextToRewatch.0.number,
                                                                                      episode: nextToRewatch.1.number),
                                                              callbackQueue: DispatchQueue.global(qos: .userInitiated)) { [weak self] result in
                                guard let self = self else { return }
                                switch result {
                                case .success(let moyaResponse):
                                    do {
                                        let response = try moyaResponse.filterSuccessfulStatusCodes()

                                        let episode = try response.map(Episode.self, using: TraktAPIProvider.decoder)

                                        DispatchQueue.main.async {
                                            self.contextMenu.media = episode.mediaModel(given: self.contextMenu.media.show!)
                                            completion(self.contextMenu.toWatchMenu.children)
                                        }
                                    } catch {
                                        print("Error fetching episode \(error)")
                                        DispatchQueue.main.async {
                                            completion(self.contextMenu.toWatchMenu.children)
                                        }
                                    }
                                case .failure(let error):
                                    print("Failed fetching episode \(error)")
                                    DispatchQueue.main.async {
                                        completion(self.contextMenu.toWatchMenu.children)
                                    }
                                }
                            }
                        } else {
                            completion(self.contextMenu.toWatchMenu.children)
                        }
                    }
                }
                return UIMenu(title: "Up Next", image: nil, children: [dynamicAction])
            })
        }

        if let cell = collectionView.cellForItem(at: indexPath) as? StandardHistoryBrowseCollectionViewCell {
            contextMenu.cell = cell
            contextMenu.controller = presentingViewController

            return UIContextMenuConfiguration(identifier: nil, previewProvider: {
                nil
                // return self.contextMenu.previewViewController
            }, actionProvider: { _ in
                self.contextMenu.menu
            })
        }

        if let cell = collectionView.cellForItem(at: indexPath) as? C1BrowseCollectionViewCell {
            contextMenu.cell = cell
            contextMenu.controller = presentingViewController

            return UIContextMenuConfiguration(identifier: nil, previewProvider: {
                nil
                // return self.contextMenu.previewViewController
            }, actionProvider: { _ in
                self.contextMenu.menu
            })
        }

        if let cell = collectionView.cellForItem(at: indexPath) as? G1BrowseCollectionViewCell {
            contextMenu.cell = cell
            contextMenu.controller = presentingViewController

            return UIContextMenuConfiguration(identifier: nil, previewProvider: {
                nil
                // return self.contextMenu.previewViewController
            }, actionProvider: { _ in
                self.contextMenu.menu
            })
        }

        if let cell = collectionView.cellForItem(at: indexPath) as? ListBrowseCollectionViewCell {
            contextMenu.cell = cell
            contextMenu.controller = presentingViewController

            return UIContextMenuConfiguration(identifier: nil, previewProvider: {
                self.contextMenu.previewViewController
            }, actionProvider: { _ in
                self.contextMenu.menu
            })
        }

        return nil
    }

    func collectionView(_ collectionView: UICollectionView, previewForHighlightingContextMenuWithConfiguration configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        guard let poster = contextMenu.previewView else { return nil }
        return UITargetedPreview(view: poster, parameters: UIPreviewParameters())
    }

    func collectionView(_ collectionView: UICollectionView, previewForDismissingContextMenuWithConfiguration configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        if let progress = pageControl?.progress as? UIPageControlTimerProgress {
            progress.resumeTimer()
        }
        guard let poster = contextMenu.previewView else { return nil }
        return UITargetedPreview(view: poster, parameters: UIPreviewParameters())
    }

    func collectionView(_ collectionView: UICollectionView, willPerformPreviewActionForMenuWith configuration: UIContextMenuConfiguration, animator: UIContextMenuInteractionCommitAnimating) {
        guard let controller = contextMenu.commitViewController else { return }
        guard let presentingViewController = presentingViewController else { return }
        presentingViewController.navigationController?.show(controller, sender: self)
    }
}

extension BrowseTableViewCell: UICollectionViewDataSource {
    func numberOfSections(in collectionView: UICollectionView) -> Int {
        return 1
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        if let items = items {
            return items.count
        }

        return 0
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        guard let media = media(at: indexPath) else {
            return collectionView.dequeueReusableCell(withReuseIdentifier: "cell", for: indexPath) as! L1BrowseCollectionViewCell
        }

        if reuseIdentifier == "ToWatch" {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "ToWatch", for: indexPath) as! ToWatchBrowseCollectionViewCell

            cell.presentingViewController = presentingViewController
            cell.actionButtonStyle = actionButtonStyle
            cell.media = media

            return cell
        }

        if reuseIdentifier == "History" {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "History", for: indexPath) as! StandardHistoryBrowseCollectionViewCell

            cell.media = media

            return cell
        }

        if reuseIdentifier == "T1" {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "T1", for: indexPath) as! TopBrowseCollectionViewCell

            cell.notes = note(at: indexPath)
            cell.media = media
            cell.rank?.text = "\(indexPath.row + 1)"

            return cell
        }
        if reuseIdentifier == "C1" {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "C2", for: indexPath) as! C1BrowseCollectionViewCell

            // A new cell's views still have the sizes from its XIB here, too small for the banner on iPad and Mac.
            cell.layoutIfNeeded()
            cell.notes = note(at: indexPath)
            cell.media = media

            return cell
        }
        if reuseIdentifier == "G1" {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "G1", for: indexPath) as! G1BrowseCollectionViewCell

            cell.presentingViewController = presentingViewController
            cell.actionButtonStyle = actionButtonStyle
            cell.media = media

            return cell
        }
        if reuseIdentifier == "List" {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "List", for: indexPath) as! ListBrowseCollectionViewCell

            cell.presentingViewController = presentingViewController
            cell.actionButtonStyle = actionButtonStyle
            cell.media = media
            cell.showsSeparator = indexPath.row % 3 != 2 && indexPath.row + 1 < (items?.count ?? 0)

            return cell
        }
        if notes != nil {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "cell with notes", for: indexPath) as! L1BrowseCollectionViewCell

            if isPosterRail {
                cell.poster.layoutSize = railPosterSize
            }
            cell.notes = note(at: indexPath)
            cell.media = media

            return cell
        }
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "cell", for: indexPath) as! L1BrowseCollectionViewCell

        if isPosterRail {
            cell.poster.layoutSize = railPosterSize
        }
        cell.media = media

        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let presentingViewController = presentingViewController else {
            return
        }

        guard let media = media(at: indexPath) else { return }
        let zoomSourceView = zoomSourceView(in: collectionView, at: indexPath)
        let showProgressZoomSourceView = reuseIdentifier == "List" ? zoomSourceView : nil

        if case .showProgress(let show, let progress) = media {
            if let nextToRewatch = progress.nextToRewatch {
                TraktAPIProvider.provider.request(TraktAPIService.episode(id: String(show.identifiers.trakt!),
                                                                          season: nextToRewatch.0.number,
                                                                          episode: nextToRewatch.1.number),
                                                  callbackQueue: DispatchQueue.global(qos: .userInitiated)) { result in
                    switch result {
                    case .success(let moyaResponse):
                        do {
                            let response = try moyaResponse.filterSuccessfulStatusCodes()

                            let episode = try response.map(Episode.self, using: TraktAPIProvider.decoder)

                            DispatchQueue.main.async {
                                self.present(media: episode.mediaModel(given: show),
                                             from: presentingViewController,
                                             zoomSourceView: showProgressZoomSourceView)
                            }
                        } catch {
                            print("Error fetching episode \(error)")
                            DispatchQueue.main.async {
                                self.present(media: show.mediaModel,
                                             from: presentingViewController,
                                             zoomSourceView: showProgressZoomSourceView)
                            }
                        }
                    case .failure(let error):
                        print("Failed fetching episode \(error)")
                        DispatchQueue.main.async {
                            self.present(media: show.mediaModel,
                                         from: presentingViewController,
                                         zoomSourceView: showProgressZoomSourceView)
                        }
                    }
                }
            } else if let episode = progress.nextEpisodeToWatch {
                present(media: episode.mediaModel(given: show),
                        from: presentingViewController,
                        zoomSourceView: showProgressZoomSourceView)
            } else {
                present(media: show.mediaModel,
                        from: presentingViewController,
                        zoomSourceView: showProgressZoomSourceView)
            }
            return
        }

        present(media: media,
                from: presentingViewController,
                zoomSourceView: zoomSourceView)
    }

    private func zoomSourceView(in collectionView: UICollectionView, at indexPath: IndexPath) -> UIView? {
        if let cell = collectionView.cellForItem(at: indexPath) as? ListBrowseCollectionViewCell {
            return cell.poster
        }
        return collectionView.cellForItem(at: indexPath)
    }

    private func present(media: MediaModel, from presentingViewController: UIViewController, zoomSourceView: UIView?) {
        if UIDevice.current.userInterfaceIdiom == .phone, let zoomSourceView {
            presentingViewController.performSegue(withIdentifier: "details-zoom",
                                                  sender: MediaSegueObject(media: media,
                                                                           zoomSourceView: zoomSourceView))
        } else {
            presentingViewController.performSegue(withIdentifier: "details", sender: media)
        }
    }
}

extension BrowseTableViewCell: UICollectionViewDragDelegate {
    func collectionView(_ collectionView: UICollectionView, itemsForBeginning session: UIDragSession, at indexPath: IndexPath) -> [UIDragItem] {
        return UIDragItem.mediaItems(from: collectionView.cellForItem(at: indexPath) as? MediaDragSource)
    }

    func collectionView(_ collectionView: UICollectionView, itemsForAddingTo session: UIDragSession, at indexPath: IndexPath, point: CGPoint) -> [UIDragItem] {
        return UIDragItem.mediaItems(from: collectionView.cellForItem(at: indexPath) as? MediaDragSource)
    }

    func collectionView(_ collectionView: UICollectionView, dragPreviewParametersForItemAt indexPath: IndexPath) -> UIDragPreviewParameters? {
        guard let cell = collectionView.cellForItem(at: indexPath), let source = cell as? MediaDragSource else { return nil }
        return UIDragItem.dragPreviewParameters(from: source.dragPreviewView, in: cell)
    }
}

extension BrowseTableViewCell: UIPageControlTimerProgressDelegate {
    private func scroll(to page: Int) {
        shouldUpdatePageControl = false
        contentView.isUserInteractionEnabled = false
        collectionView.scrollToItem(at: IndexPath(row: page, section: 0),
                                    at: .centeredVertically,
                                    animated: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            self.shouldUpdatePageControl = true
            self.contentView.isUserInteractionEnabled = true
        }
    }

    func pageControlTimerProgress(_ progress: UIPageControlTimerProgress, shouldAdvanceToPage page: Int) -> Bool {
        return true
    }

    func pageControlProgressVisibilityDidChange(_ progress: UIPageControlProgress) {
        if progress.isProgressVisible {
            (progress as? UIPageControlTimerProgress)?.resumeTimer()
        } else {
            (progress as? UIPageControlTimerProgress)?.pauseTimer()
        }
    }

    func pageControlProgress(_ progress: UIPageControlProgress, initialProgressForPage page: Int) -> Float {
        if pageControl!.numberOfPages == 0 { return 0 }
        scroll(to: page)
        return 0
    }
}

extension BrowseTableViewCell: UICollectionViewDataSourcePrefetching {
    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {}
}
