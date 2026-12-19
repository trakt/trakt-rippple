//
//  WatchedManager.swift
//  Rippple
//
//  Created by Kevin Cador on 10/01/2021.
//  Copyright © Trakt. All rights reserved.
//

import Foundation
import Receiver
import TinyStorage
import UIKit

extension TinyStorage {
    static let cache: TinyStorage = {
        let name = "rippple-tiny-cache"
        let containerURL = URL.applicationSupportDirectory
        let legacyDirectoryURL = URL.cachesDirectory.appending(path: name, directoryHint: .isDirectory)
        var directoryURL = containerURL.appending(path: name, directoryHint: .isDirectory)
        let fileManager = FileManager.default

        do {
            try fileManager.createDirectory(at: containerURL, withIntermediateDirectories: true)
            // Move the existing store before TinyStorage reads it; never replace a migrated store.
            if !fileManager.fileExists(atPath: directoryURL.path),
               fileManager.fileExists(atPath: legacyDirectoryURL.path) {
                try fileManager.moveItem(at: legacyDirectoryURL, to: directoryURL)
            }
            try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        } catch {
            print("Unable to migrate TinyStorage: \(error)")
            return .init(insideDirectory: URL.cachesDirectory, name: name)
        }

        do {
            var resourceValues = URLResourceValues()
            resourceValues.isExcludedFromBackup = true
            try directoryURL.setResourceValues(resourceValues)
        } catch {
            print("Unable to exclude TinyStorage from backup: \(error)")
        }

        return .init(insideDirectory: containerURL, name: name)
    }()
}

let (onWatchedMoviesChangedTransmitter, onWatchedMoviesChangedReceiver) = Receiver<Set<Int64>>.make(with: .warm(upTo: 1))
let (onWatchedShowsChangedTransmitter, onWatchedShowsChangedReceiver) = Receiver<Set<Int64>>.make(with: .warm(upTo: 1))
let (onWatchedSearchableDataSourceChangedTransmitter, onWatchedSearchableDataSourceChangedReceiver) = Receiver<ToWatchSearchableDataSource>.make(with: .warm(upTo: 1))

final class WatchedManager {
    private let disposeBag = DisposeBag()

    private var debouncedRefreshWatchedMovies: Debouncer!
    private var debouncedRefreshWatchedShows: Debouncer!
    private var debouncedRefreshWatchedEpisodes: Debouncer!

    private var lastRefreshedUser: User?

    private init() {
        debouncedRefreshWatchedMovies = Debouncer(delay: 1.0) { [weak self] in
            guard let self = self else { return }
            self.performRefreshWatchedMovies()
        }
        debouncedRefreshWatchedShows = Debouncer(delay: 1.0) { [weak self] in
            guard let self = self else { return }
            self.performRefreshWatchedShows()
        }
        debouncedRefreshWatchedEpisodes = Debouncer(delay: 1.0) { [weak self] in
            guard let self = self else { return }
            self.performRefreshWatchedEpisodes()
        }
    }

    private var lastShowsAndEpisodesCheck: Date = .now
    private var lastMoviesCheck: Date = .now

    /// Values restored at launch already match the cache, so they skip re-storing it.
    private var isRestoringFromCache = false

    private func loadCachedItems() {
        isRestoringFromCache = true
        defer { isRestoringFromCache = false }

        if let array = TinyStorage.cache.retrieve(type: [WatchedItem].self, forKey: "WatchedManager.showsHistoryItems") {
            showsHistoryItems = array
        }

        if let array = TinyStorage.cache.retrieve(type: [WatchedItem].self, forKey: "WatchedManager.moviesHistoryItems") {
            moviesHistoryItems = array
        }

        if let array = TinyStorage.cache.retrieve(type: [HistoryItem].self, forKey: "WatchedManager.episodeHistoryItems") {
            episodeHistoryItems = array
            let episodeIds = episodeHistoryItems.map { $0.episode!.identifiers.trakt! }
            watchedEpisodes = episodeIds
        }
    }

    func setup() {
        // Settings load at every launch; only a different signed-in user needs a new fetch.
        lastRefreshedUser = UserManager.shared.currentUser
        loadCachedItems()

        onUserLoggedOutReceiver.listen { [weak self] _ in
            guard let self = self else { return }
            self.lastShowsAndEpisodesCheck = .now
            self.lastMoviesCheck = .now
            self.showsHistoryItems.removeAll()
            self.moviesHistoryItems.removeAll()
            self.episodeHistoryItems.removeAll()
            self.watchedEpisodes.removeAll()
            self.watchedShows.removeAll()
            self.watchedMovies.removeAll()
            TinyStorage.cache.remove(key: "WatchedManager.showsHistoryItems")
            TinyStorage.cache.remove(key: "WatchedManager.moviesHistoryItems")
            TinyStorage.cache.remove(key: "WatchedManager.episodeHistoryItems")
            TinyStorage.cache.remove(key: "WatchedManager.lastShowsAndEpisodesCheck")
            TinyStorage.cache.remove(key: "WatchedManager.lastMoviesCheck")
            onWatchedMoviesChangedTransmitter.broadcast([])
        }.disposed(by: disposeBag)

        onLastWatchedEpisodeActivitiesChangedReceiver.listen { lastActivities in
            if self.lastShowsAndEpisodesCheck < lastActivities.watchedAt {
                self.lastShowsAndEpisodesCheck = .now
                self.refreshWatchedShows()
                self.refreshWatchedEpisodes()
            }
        }.disposed(by: disposeBag)

        onLastWatchedMovieActivitiesChangedReceiver.listen { lastActivities in
            if self.lastMoviesCheck < lastActivities.watchedAt {
                self.lastMoviesCheck = .now
                self.refreshWatchedMovies()
            }
        }.disposed(by: disposeBag)

        applicationLifecycleReceiver.listen { applicationLifecycle in
            switch applicationLifecycle {
            case .didFinishLaunching:
                break
            case .didBecomeActive(let time):
                if time > 3600 {
                    self.lastShowsAndEpisodesCheck = .now
                    self.lastMoviesCheck = .now
                    self.refreshWatchedShows()
                    self.refreshWatchedEpisodes()
                    self.refreshWatchedMovies()
                }
            case .didEnterBackground:
                break
            }
        }.disposed(by: disposeBag)

        onSettingsChangedReceiver.hotOnly().listen { settings in
            guard settings?.user != self.lastRefreshedUser else { return }
            self.lastRefreshedUser = settings?.user
            if settings != nil {
                self.lastShowsAndEpisodesCheck = .now
                self.lastMoviesCheck = .now
                self.refreshWatchedShows()
                self.refreshWatchedEpisodes()
                self.refreshWatchedMovies()
            } else {
                self.lastShowsAndEpisodesCheck = .now
                self.lastMoviesCheck = .now
                self.showsHistoryItems.removeAll()
                self.moviesHistoryItems.removeAll()
                self.episodeHistoryItems.removeAll()
                self.watchedEpisodes.removeAll()
                self.watchedShows.removeAll()
                self.watchedMovies.removeAll()
                TinyStorage.cache.remove(key: "WatchedManager.showsHistoryItems")
                TinyStorage.cache.remove(key: "WatchedManager.moviesHistoryItems")
                TinyStorage.cache.remove(key: "WatchedManager.episodeHistoryItems")
                onWatchedMoviesChangedTransmitter.broadcast([])
            }
        }.disposed(by: disposeBag)

        // refresh if checkin in in progress
        WatchingManager.shared.onWatchingItemChangedReceiver.hotOnly().listen { watchingItem, oldWatchingItem in
            if let watchingItem = watchingItem, watchingItem.episode != nil {
                self.lastShowsAndEpisodesCheck = .now
                self.refreshWatchedShows()
                self.refreshWatchedEpisodes()
            } else if let oldWatchingItem = oldWatchingItem, oldWatchingItem.episode != nil {
                self.lastShowsAndEpisodesCheck = .now
                self.refreshWatchedShows()
                self.refreshWatchedEpisodes()
            } else {
                self.refreshWatchedMovies()
            }
        }.disposed(by: disposeBag)

        onMarkWatchedReceiver.listen { media in
            switch media {
            case .episode, .show, .season:
                self.lastShowsAndEpisodesCheck = .now
                self.refreshWatchedShows()
                self.refreshWatchedEpisodes()
            default:
                self.refreshWatchedMovies()
            }
        }.disposed(by: disposeBag)

        onRemoveWatchMediaReceiver.listen { media in
            switch media {
            case .movie:
                self.refreshWatchedMovies()
            case .episode:
                self.lastShowsAndEpisodesCheck = .now
                self.refreshWatchedEpisodes()
                self.refreshWatchedShows()
            default:
                break
            }
        }.disposed(by: disposeBag)

        onLastHiddenShowActivitiesChangedReceiver.listen { _ in
            self.lastShowsAndEpisodesCheck = .now
            self.refreshWatchedShows()
        }.disposed(by: disposeBag)

        // The replay is the rewatching list restored at launch, which the saved history already reflects.
        onRewatchingShowsChangedReceiver.hotOnly().listen { _ in
            self.refreshWatchedShows()
        }.disposed(by: disposeBag)

        // A saved check date comes with the history it fetched: the first activity poll asks again if anything was watched since.
        // The poll's saved activity can already be newer, when a fetch it started failed or the app quit first.
        let lastActivities = TraktStatusCheckManager.shared.lastActivities
        if !showsHistoryItems.isEmpty || !episodeHistoryItems.isEmpty,
           let lastCheck = TinyStorage.cache.retrieve(type: Date.self, forKey: "WatchedManager.lastShowsAndEpisodesCheck"),
           lastCheck >= lastActivities?.episodes.watchedAt ?? .distantPast {
            lastShowsAndEpisodesCheck = lastCheck
        } else {
            lastShowsAndEpisodesCheck = .now
            refreshWatchedEpisodes()
            refreshWatchedShows()
        }
        if let lastCheck = TinyStorage.cache.retrieve(type: Date.self, forKey: "WatchedManager.lastMoviesCheck"),
           lastCheck >= lastActivities?.movies.watchedAt ?? .distantPast {
            lastMoviesCheck = lastCheck
        } else {
            lastMoviesCheck = .now
            refreshWatchedMovies()
        }
    }

    static let shared = WatchedManager()

    var watchedMoviesMediaModels: [MediaModel] {
        return moviesHistoryItems.sorted { $0.lastWatchedAt > $1.lastWatchedAt }.compactMap { $0.movie?.mediaModel }
    }

    var watchedShowsMediaModels: [MediaModel] {
        return showsHistoryItems.sorted { $0.lastWatchedAt > $1.lastWatchedAt }.compactMap { $0.show?.mediaModel }
    }

    var watchedMoviesItems: [WatchedItem] {
        return moviesHistoryItems.sorted { $0.lastWatchedAt > $1.lastWatchedAt }
    }

    var watchedShowsItems: [WatchedItem] {
        return showsHistoryItems.sorted { $0.lastWatchedAt > $1.lastWatchedAt }
    }

    private func transmitSearchableDataSource() {
        onWatchedSearchableDataSourceChangedTransmitter.broadcast(ToWatchSearchableDataSource(
            shows: watchedShowsMediaModels,
            movies: watchedMoviesMediaModels
        ))
    }

    private var showsHistoryItems = [WatchedItem]() {
        didSet {
            watchedShows = Set(showsHistoryItems.compactMap { $0.show?.identifiers.trakt })

            if oldValue.isEmpty == false {
                let oldShows = Set(oldValue)
                let newShows = Set(showsHistoryItems)
                let changedShows = oldShows.symmetricDifference(newShows).compactMap { $0.show }.removingDuplicates()
                for show in changedShows {
                    print("Refreshing progress for \(show.title) because history changed...")
                    ProgressManager.shared.refreshProgress(for: show)
                }
            }

            if !isRestoringFromCache {
                TinyStorage.cache.store(showsHistoryItems, forKey: "WatchedManager.showsHistoryItems")
            }
            onWatchedShowsChangedTransmitter.broadcast(watchedShows)
            transmitSearchableDataSource()
        }
    }

    private var moviesHistoryItems = [WatchedItem]() {
        didSet {
            watchedMovies = Set(moviesHistoryItems.compactMap { $0.movie?.identifiers.trakt })
            if !isRestoringFromCache {
                TinyStorage.cache.store(moviesHistoryItems, forKey: "WatchedManager.moviesHistoryItems")
                TinyStorage.cache.store(lastMoviesCheck, forKey: "WatchedManager.lastMoviesCheck")
            }
            onWatchedMoviesChangedTransmitter.broadcast(watchedMovies)
            transmitSearchableDataSource()
        }
    }

    fileprivate var episodeHistoryItems = [HistoryItem]() {
        didSet {
            guard !isRestoringFromCache else { return }
            TinyStorage.cache.store(episodeHistoryItems, forKey: "WatchedManager.episodeHistoryItems")
            TinyStorage.cache.store(lastShowsAndEpisodesCheck, forKey: "WatchedManager.lastShowsAndEpisodesCheck")
        }
    }

    fileprivate var watchedEpisodes = [Int64]()

    private var watchedShows = Set<Int64>()
    private var watchedMovies = Set<Int64>()
}

extension WatchedManager {
    private func refreshWatchedEpisodes() {
        debouncedRefreshWatchedEpisodes.call()
    }

    func refreshWatchedMovies() {
        debouncedRefreshWatchedMovies.call()
    }

    func refreshWatchedShows() {
        debouncedRefreshWatchedShows.call()
    }

    private func performRefreshWatchedEpisodes() {
        if SessionManager.shared.isLoggedOut {
            return
        }
        TraktAPIProvider.provider.request(.history(type: .episodes, id: nil, pageInfo: PageInfo.firstPage(with: 100), endDate: nil),
                                          callbackQueue: DispatchQueue.global(qos: .utility)) { result in
            switch result {
            case .success(let moyaResponse):
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()

                    let items = try response.map([HistoryItem].self, using: TraktAPIProvider.decoder)
                    let episodeIds = items.map { $0.episode!.identifiers.trakt! }

                    DispatchQueue.main.async {
                        self.watchedEpisodes = episodeIds
                        self.episodeHistoryItems = items
                    }
                } catch {
                    print("History request JSON mapping failed! \(error)")
                }
            case .failure(let error):
                print("History request failure \(error)")
            }
        }
    }

    private func performRefreshWatchedMovies() {
        if SessionManager.shared.isLoggedOut {
            return
        }
        TraktAPIProvider.fetchAllWatchedItems(type: .movies,
                                              extended: .full) { result in
            switch result {
            case .success(let items):
                DispatchQueue.main.async {
                    self.moviesHistoryItems = items
                }
            case .failure(let error):
                print("Watched Movies request failure \(error)")
                DispatchQueue.main.async {
                    onWatchedMoviesChangedTransmitter.broadcast(self.watchedMovies)
                }
            }
        }
    }

    private func performRefreshWatchedShows() {
        guard SessionManager.shared.isLoggedIn else { return }

        TraktAPIProvider.fetchAllWatchedItems(slug: "me",
                                              type: .shows,
                                              extended: .fullnoseasons) { [weak self] result in
            DispatchQueue.main.async { [weak self] in
                guard let self = self, SessionManager.shared.isLoggedIn else { return }

                switch result {
                case .success(let items):
                    self.showsHistoryItems = self.polyfilledWatchedShows(items)
                case .failure(let error):
                    // Keep the last complete snapshot; failure is not a watched-data update.
                    print("Watched Shows request failure \(error)")
                }
            }
        }
    }

    private func polyfilledWatchedShows(_ items: [WatchedItem]) -> [WatchedItem] {
        let watchedShowIds = Set(items.compactMap { $0.show?.identifiers.trakt })
        let missingRewatchingShows = HiddenMediaManager.shared.missingRewatchingShows(excluding: watchedShowIds)

        guard missingRewatchingShows.isEmpty == false else { return items }

        let polyfilledItems = missingRewatchingShows.map { show in
            WatchedItem(plays: 1,
                        lastWatchedAt: .now,
                        lastUpdatedAt: .now,
                        resetAt: nil,
                        movie: nil,
                        show: show,
                        episode: nil,
                        season: nil,
                        list: nil)
        }

        return items + polyfilledItems
    }
}

extension Movie {
    var isWatched: Bool {
        guard let traktId = identifiers.trakt else { return false }
        return SyncWatchedManager.shared.isWatched(type: .movies, traktId: traktId)
    }
}

extension Episode {
    var isRecentlyWatched: Bool {
        guard let traktId = identifiers.trakt else { return false }
        return WatchedManager.shared.watchedEpisodes.contains(traktId)
    }

    var isWatched: Bool {
        guard let traktId = identifiers.trakt else { return false }
        return SyncWatchedManager.shared.isWatched(type: .episodes, traktId: traktId)
    }
}

extension Season {
    var isWatchedAtLeastOnce: Bool {
        guard let traktId = identifiers.trakt else { return false }
        return SyncWatchedManager.shared.isSeasonWatchedAtLeastOnce(traktId: traktId)
    }
}

extension Show {
    var isWatchedAtLeastOnce: Bool {
        guard let traktId = identifiers.trakt else { return false }
        return SyncWatchedManager.shared.isWatched(type: .shows, traktId: traktId)
    }

    var isBingeWatched: Bool {
        var episodeCountSeenRecently = 0
        for episodeWatchedItem in WatchedManager.shared.episodeHistoryItems where episodeWatchedItem.show == self {
            episodeCountSeenRecently += 1
        }
        if episodeCountSeenRecently > 5 {
            return true
        } else {
            return false
        }
    }
}

extension Cast {
    var isRencentlyWatched: Bool {
        if let show = show { return show.isWatchedAtLeastOnce }
        if let movie = movie { return movie.isWatched }
        return false
    }

    var recentlyWatchedAt: Date? {
        if let show = show, let traktId = show.identifiers.trakt {
            return SyncWatchedManager.shared.lastWatchedAt(for: .shows, traktId: traktId)
        } else if let movie = movie, let traktId = movie.identifiers.trakt {
            return SyncWatchedManager.shared.lastWatchedAt(for: .movies, traktId: traktId)
        }
        return nil
    }
}
