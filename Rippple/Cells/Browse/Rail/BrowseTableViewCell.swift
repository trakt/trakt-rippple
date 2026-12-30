//
//  BrowseTableViewCell.swift
//  Rippple
//
//  Created by Kevin Cador on 16/06/2023.
//  Copyright © Trakt. All rights reserved.
//

import LRUCache
import Receiver
import UIKit

class BrowseTableViewCell: TintedCanvasTableViewCell {
    private struct CacheKey: Hashable {
        let section: String
        let path: String
        let query: String
        let limit: Int?
        let usesUSCatalogue: Bool

        init(filter: SavedFilter) {
            let filter = filter.normalized
            section = filter.section
            path = filter.path
            query = filter.query
            limit = filter.limit
            usesUSCatalogue = StreamingServicesManager.shared.usesUSCatalogue(path: filter.path, query: filter.query)
        }
    }

    private struct CacheEntry {
        let items: [MediaModel]
        let notes: [String?]?
        let expirationDate: Date
    }

    /// Rails reload on their own triggers, such as a watch, and on a pull to refresh.
    private static let cacheLifetime: TimeInterval = 30 * 60
    /// This Week's lists are all replaced when a new week is published, and last week's must not show after that:
    /// they keep a short life.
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

    private static let cache = LRUCache<CacheKey, CacheEntry>(countLimit: 30)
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
            if animatesForYouChanges {
                // A list filling the rail just shows: only one changing on screen is animated.
                let changesOnScreen = window != nil && oldValue?.isEmpty == false && items?.isEmpty == false
                railDataSource?.apply(railSnapshot(), animatingDifferences: changesOnScreen)
                pageControl?.numberOfPages = items?.count ?? 0
                return
            }
            if animatesToWatchChanges {
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    let changesOnScreen = self.window != nil && oldValue?.isEmpty == false && self.items?.isEmpty == false
                    var snapshot = self.railSnapshot()
                    self.reconfigureChangedToWatchItems(in: &snapshot)
                    self.railDataSource?.apply(snapshot, animatingDifferences: changesOnScreen)
                    self.pageControl?.numberOfPages = self.items?.count ?? 0
                }
                return
            }
            DispatchQueue.main.async {
                self.railDataSource?.applySnapshotUsingReloadData(self.railSnapshot())
                self.pageControl?.numberOfPages = self.items?.count ?? 0
            }
        }
    }

    /// A list can hold a title twice, such as an episode watched again in History, and the data source refuses two
    /// equal items: the second one is told apart by its count.
    private struct RailItem: Hashable {
        let media: MediaModel
        let occurrence: Int
    }

    /// The collection view keeps this data source for as long as the cell lives: it can't be given another one.
    private var railDataSource: UICollectionViewDiffableDataSource<Int, RailItem>?

    /// For You loses titles on its own as they get watched. Reloading it deals every poster to another cell, so its
    /// changes are animated: the title leaves and the next ones close the gap. Top and List draw a title's place in
    /// the list, so they reload to draw it again.
    private var animatesForYouChanges: Bool {
        savedFilter?.section == "trending_and_recommended" && reuseIdentifier != "T1" && reuseIdentifier != "List"
    }

    /// To Watch rails change every second while a refresh streams in: a reload would deal every poster to another cell each time.
    private var animatesToWatchChanges: Bool {
        guard reuseIdentifier != "T1", reuseIdentifier != "List" else { return false }
        return savedFilter?.section == "episodes_to_watch" ||
            savedFilter?.section == "pinned_to_watch" ||
            savedFilter?.section == "unpinned_to_watch"
    }

    /// A rail item keeps its identity while its show and next episode stay the same, so a new "N behind" alone would not redraw it.
    private func reconfigureChangedToWatchItems(in snapshot: inout NSDiffableDataSourceSnapshot<Int, RailItem>) {
        guard let railDataSource = railDataSource else { return }
        var currentItems = [RailItem: RailItem]()
        for item in railDataSource.snapshot().itemIdentifiers {
            currentItems[item] = item
        }
        let changedItems = snapshot.itemIdentifiers.filter { item in
            guard case .showProgress(_, let progress) = item.media,
                  let currentItem = currentItems[item],
                  case .showProgress(_, let currentProgress) = currentItem.media else { return false }
            return !progress.hasSameDisplayedProgress(as: currentProgress)
        }
        if !changedItems.isEmpty {
            snapshot.reconfigureItems(changedItems)
        }
    }

    private func railSnapshot() -> NSDiffableDataSourceSnapshot<Int, RailItem> {
        var occurrences = [MediaModel: Int]()
        let railItems = (items ?? []).map { media in
            let occurrence = occurrences[media, default: 0]
            occurrences[media] = occurrence + 1
            return RailItem(media: media, occurrence: occurrence)
        }
        var snapshot = NSDiffableDataSourceSnapshot<Int, RailItem>()
        snapshot.appendSections([0])
        snapshot.appendItems(railItems)
        return snapshot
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
        railDataSource = UICollectionViewDiffableDataSource(collectionView: collectionView) { [weak self] collectionView, indexPath, _ in
            guard let self = self else { return nil }
            return self.collectionView(collectionView, cellForItemAt: indexPath)
        }
        collectionView?.dragDelegate = self

        backgroundColor = .clear
        collectionView.backgroundColor = .clear

        if reuseIdentifier == "C1" {
            collectionView.collectionViewLayout = carouselLayout()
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

        pageControl?.numberOfPages = items?.count ?? 0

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

        onEpisodeToWatchPreviewChangedReceiver.listen { [weak self] _ in
            guard let self = self else { return }
            if self.animatesToWatchChanges {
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

        onForYouRailChangedReceiver.listen { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.savedFilter?.section == "trending_and_recommended" else { return }
                self.fetchItems()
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

        if filter.section == "trending_and_recommended" {
            let forYouItems = ForYouRailManager.shared.items
            // Showing the list that is already there would reload the rail and blank its posters for a moment.
            if forYouItems != items {
                items = forYouItems
            }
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
        if ignoringCache {
            BrowseTableViewCell.cache.removeValue(forKey: cacheKey)
        } else if let cachedEntry = BrowseTableViewCell.cachedEntry(forKey: cacheKey) {
            show(cachedEntry, for: filter)
            return
        }

        task = Task {
            let entry: CacheEntry
            if filter.path.localizedStandardContains("27798283") || filter.path.localizedStandardContains("27798281") || filter.path.localizedStandardContains("27798291") || filter.path.localizedStandardContains("27798288") || filter.path.localizedStandardContains("27798292") {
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

            BrowseTableViewCell.cache.setValue(entry, forKey: cacheKey, cost: entry.items.count)
            self.notes = entry.notes
            self.items = BrowseTableViewCell.displayedItems(of: entry, for: filter)
        }
    }

    private func show(_ entry: CacheEntry, for filter: SavedFilter) {
        let displayedItems = BrowseTableViewCell.displayedItems(of: entry, for: filter)
        // Showing the list that is already there would reload the rail and blank its posters for a moment.
        if displayedItems != items || entry.notes != notes {
            notes = entry.notes
            items = displayedItems
        }
    }

    /// A watch only takes titles out of the rails that leave the watched ones out when they display their list: the
    /// cached list is displayed again, without loading a new one.
    private func displayItemsAgainAfterWatch() {
        guard let filter = savedFilter, StreamingServicesManager.shared.removesWatchedLocally(filter: filter) else { return }
        fetchItems()
    }

    /// The watched titles are left out when a list is displayed, not only when it loads: a cached list can be shown
    /// for a while after a watch.
    private static func displayedItems(of entry: CacheEntry, for filter: SavedFilter) -> [MediaModel] {
        // Notes go with their titles by position.
        if entry.notes == nil, StreamingServicesManager.shared.removesWatchedLocally(filter: filter) {
            return StreamingServicesManager.shared.removingWatched(from: entry.items)
        }
        return entry.items
    }

    private func fetchHistory(filter: SavedFilter, ignoringCache: Bool) {
        let cacheKey = CacheKey(filter: filter)
        if ignoringCache {
            BrowseTableViewCell.cache.removeValue(forKey: cacheKey)
        } else if let cachedEntry = BrowseTableViewCell.cachedEntry(forKey: cacheKey) {
            show(cachedEntry, for: filter)
            return
        }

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
                    BrowseTableViewCell.cache.setValue(entry, forKey: cacheKey, cost: items.count)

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

    private static func cachedEntry(forKey key: CacheKey) -> CacheEntry? {
        guard let entry = cache.value(forKey: key) else { return nil }
        guard entry.expirationDate > Date() else {
            cache.removeValue(forKey: key)
            return nil
        }
        return entry
    }

    static func removeCachedItems(for filter: SavedFilter) {
        cache.removeValue(forKey: CacheKey(filter: filter))
    }

    static func removeAllCachedItems() {
        cache.removeAll()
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

    override func layoutSubviews() {
        super.layoutSubviews()

        guard let pageControl = pageControl else { return }
        let pagesBanners = pagesBanners
        guard pagesBanners != appliedPagesBanners else { return }
        appliedPagesBanners = pagesBanners

        // Not isHidden: the page control sets it itself when its number of pages changes.
        pageControl.alpha = pagesBanners ? 1 : 0
        if pagesBanners {
            startPagingBanners()
        } else {
            stopPagingBanners()
        }
        // A resize alone doesn't always make the layout ask for its section again.
        collectionView.collectionViewLayout.invalidateLayout()
    }

    /// The banner is at most 300 points tall. On a wider screen one banner a page would be stretched, so the banners
    /// sit side by side like any other rail.
    private static let widestPagedBanner: CGFloat = 300 * 16 / 9

    private var pagesBanners: Bool {
        bounds.width <= BrowseTableViewCell.widestPagedBanner
    }

    /// What the page control and the layout were last set up for.
    private var appliedPagesBanners: Bool?

    private func startPagingBanners() {
        guard let pageControl = pageControl else { return }
        let progress = UIPageControlTimerProgress(preferredDuration: 8)
        progress.delegate = self
        progress.resetsToInitialPageAfterEnd = true
        pageControl.progress = progress
        progress.resumeTimer()
    }

    private func stopPagingBanners() {
        guard let pageControl = pageControl else { return }
        (pageControl.progress as? UIPageControlTimerProgress)?.pauseTimer()
        pageControl.progress = nil
    }

    private func carouselLayout() -> UICollectionViewLayout {
        return UICollectionViewCompositionalLayout { [weak self] _, _ in
            guard let self = self else { return nil }
            return self.pagesBanners ? self.pagedBannerSection() : BrowseTableViewCell.bannerRailSection()
        }
    }

    private static func bannerRailSection() -> NSCollectionLayoutSection {
        let itemSize = NSCollectionLayoutSize(widthDimension: .fractionalHeight(16.0 / 9.0),
                                              heightDimension: .fractionalHeight(1))
        let item = NSCollectionLayoutItem(layoutSize: itemSize)

        let group = NSCollectionLayoutGroup.horizontal(layoutSize: itemSize,
                                                       subitems: [item])

        let section = NSCollectionLayoutSection(group: group)
        section.orthogonalScrollingBehavior = .continuous
        section.interGroupSpacing = 8
        section.contentInsets = .init(top: 0, leading: 12, bottom: 0, trailing: 12)

        return section
    }

    fileprivate var shouldUpdatePageControl = true
    private func pagedBannerSection() -> NSCollectionLayoutSection {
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

        return section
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

        scrollToStart()
        notes = nil
        items = nil

        task?.cancel()

        guard let progress = pageControl?.progress as? UIPageControlTimerProgress else { return }
        progress.currentProgress = 0
    }

    /// The rails scroll sideways in the layout's own scroll view, which keeps its offset when the cell is reused: the
    /// next row's posters would load under the old offset and flicker as it scrolls.
    private func scrollToStart() {
        guard let collectionView = collectionView, collectionView.numberOfSections > 0,
              collectionView.numberOfItems(inSection: 0) > 0 else { return }
        collectionView.scrollToItem(at: IndexPath(item: 0, section: 0), at: .centeredHorizontally, animated: false)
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
                return UIMenu(title: String(localized: "Up Next"), image: nil, children: [dynamicAction])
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

extension BrowseTableViewCell {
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
