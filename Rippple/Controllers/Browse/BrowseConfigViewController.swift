//
//  BrowseConfigViewController.swift
//  Rippple
//
//  Created by Kevin Cador on 16/07/2023.
//  Copyright © Trakt. All rights reserved.
//

import Receiver
import UIKit

let (onBrowseConfigChangedTransmitter, onBrowseConfigChangedReceiver) = Receiver<String>.make(with: .warm(upTo: 1))

let (onShelfConfigChangedTransmitter, onShelfConfigChangedReceiver) = Receiver<String>.make(with: .warm(upTo: 1))

final class BrowseConfigManager {
    private let disposeBag = DisposeBag()
    private var lastTransmittedConfig: String?
    private var lastTransmittedShelfConfig: String?

    private init() {
        PurchaseManager.shared.onPurchasedChangedReceiver.hotOnly().listen { [weak self] _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.loadCurrent()
            }
        }.disposed(by: disposeBag)

        onSettingsChangedReceiver.listen { [weak self] _ in
            guard let self = self else { return }
            self.loadCurrent()
        }.disposed(by: disposeBag)

        onShelfChangedReceiver.listen { [weak self] shelf in
            guard let self = self else { return }
            shelfProxy = shelf
            self.loadCurrent()
        }.disposed(by: disposeBag)

        loadCurrent()

        onEpisodeToWatchChangedReceiver.listen { [weak self] _ in
            guard let self = self else { return }
            self.transmitConfigurations()
        }.disposed(by: disposeBag)

        onWatchlistSearchableDataSourceChangedReceiver.listen { [weak self] _ in
            guard let self = self else { return }
            self.transmitConfigurations()
        }.disposed(by: disposeBag)

        onSyncWatchedMoviesChangedReceiver.listen { [weak self] _ in
            guard let self = self else { return }
            self.transmitConfigurations()
        }.disposed(by: disposeBag)

        onSyncWatchedEpisodesChangedReceiver.listen { [weak self] _ in
            guard let self = self else { return }
            self.transmitConfigurations()
        }.disposed(by: disposeBag)

        onFollowingActivityChangedReceiver.listen { [weak self] in
            guard let self = self else { return }
            self.transmitConfigurations()
        }.disposed(by: disposeBag)
    }

    /// A trending rail for each streaming service, in the order of the Streaming On rail.
    private static func serviceRails(section: String, title: String) -> String {
        StreamingServicesManager.services.map { service in
            #"{ "module": "L1", "filter": { "section": "\#(section)", "name": "\#(title) on \#(service.name)", "path": "/\#(section)/trending", "query": "\#(service.query)" } }"#
        }
        .joined(separator: "\n")
    }

    private func loadCurrent() {
        if let model = UserDefaults.standard.string(forKey: "BrowseConfigManager.currentConfig") {
            do {
                let jsonString = "[\(model.components(separatedBy: .newlines).joined(separator: ","))]"
                let jsonData = jsonString.data(using: .utf8)!
                var moduleTypes = try JSONDecoder().decode([BrowseViewController.ModuleType].self, from: jsonData)
                let first = moduleTypes.remove(at: 0)
                switch first.module {
                case "Browse":
                    currentConfig = defaultConfig
                    return
                case "Movies":
                    currentConfig = moviesConfig
                    return
                case "TV Shows":
                    currentConfig = showsConfig
                    return
                case "This Week":
                    currentConfig = newAndHot
                    return
                case "Shelf":
                    currentConfig = shelfConfig
                    return
                default:
                    currentConfig = showsConfig
                    return
                }
            } catch {
                print("\(error)")
                currentConfig = defaultConfig
                return
            }
        }
        // fallback on default anyway
        currentConfig = defaultConfig
    }

    static let shared = BrowseConfigManager()

    var currentConfig: String! {
        didSet {
            UserDefaults.standard.set(currentConfig, forKey: "BrowseConfigManager.currentConfig")
            UserDefaults.standard.synchronize()
            transmitConfigurations()
        }
    }

    private func transmitConfigurations() {
        guard currentConfig != nil else { return }
        let config = configurationHidingEmptySections(startingConfig)
        if config != lastTransmittedConfig {
            lastTransmittedConfig = config
            onBrowseConfigChangedTransmitter.broadcast(config)
        }

        let shelfConfig = filteredShelfConfig
        if shelfConfig != lastTransmittedShelfConfig {
            lastTransmittedShelfConfig = shelfConfig
            onShelfConfigChangedTransmitter.broadcast(shelfConfig)
        }
    }

    /// The configuration Browse shows, before the sections with nothing to show are taken out of it. Signed out, it is
    /// the free one whatever was picked before.
    var startingConfig: String {
        UserManager.shared.currentUser == nil ? freeConfig : currentConfig
    }

    var filteredShelfConfig: String {
        configurationHidingEmptySections(shelfConfig)
    }

    private func configurationHidingEmptySections(_ config: String) -> String {
        let decoder = JSONDecoder()
        let episodesToWatchIsEmpty = EpisodeToWatchManager.shared.filteredMediaModels.isEmpty
        let watchlistIsEmpty = WatchlistManager.shared.isEmpty
        let watchedMoviesIsEmpty = SyncWatchedManager.shared.watchedMovies.isEmpty
        let watchedEpisodesIsEmpty = SyncWatchedManager.shared.watchedEpisodes.isEmpty
        let historyIsEmpty = watchedMoviesIsEmpty && watchedEpisodesIsEmpty
        let followingActivityIsEmpty = FollowingActivityManager.shared.activeFollowing.isEmpty
        return config
            .components(separatedBy: .newlines).filter { line in
                guard let data = line.data(using: .utf8),
                      let module = try? decoder.decode(BrowseViewController.ModuleType.self, from: data) else {
                    return true
                }
                return (episodesToWatchIsEmpty == false || module.filter.section != "episodes_to_watch") &&
                    (watchlistIsEmpty == false || module.filter.path != "/sync/watchlist") &&
                    (historyIsEmpty == false || module.filter.section != "History") &&
                    (watchedEpisodesIsEmpty == false || module.filter.path != "/recommendations/shows") &&
                    (watchedMoviesIsEmpty == false || module.filter.path != "/recommendations/movies") &&
                    (followingActivityIsEmpty == false || module.module != "Following")
            }
            .joined(separator: "\n")
    }

    private var shelfProxy = ""
    var shelfConfig: String {
        shelfConfiguration(for: shelfProxy)
    }

    func shelfConfiguration(for shelf: String) -> String {
        return """
        { "module": "Shelf", "filter": { "section": "", "name": "", "path": "", "query": "" } }
        \(shelf)
        """
    }

    let freeConfig = """
    { "module": "Browse", "filter": { "section": "", "name": "", "path": "", "query": "" } }
    { "module": "C1", "showsTitle": false, "filter": { "section": "movies,shows", "name": "", "path": "/media/trending", "query": "" } }
    { "module": "Comments", "filter": { "section": "comments", "name": "Comments", "path": "", "query": "" } }
    { "module": "Services", "filter": { "section": "services", "name": "Streaming On", "path": "", "query": "" } }
    { "module": "L1", "filter": { "section": "shows", "name": "Trending TV Shows", "path": "/shows/trending", "query": "" } }
    { "module": "L1", "filter": { "section": "movies", "name": "Trending Movies", "path": "/movies/trending", "query": "" } }
    { "module": "L2", "filter": { "section": "lists", "name": "Animated Posters", "path": "/users/kcador/lists/animated-posters/items", "query": "sort_by=random", "limit": 100 } }
    { "module": "T1", "filter": { "section": "shows", "name": "Most Watched TV Shows this month", "path": "/shows/watched/monthly", "query": "" } }
    { "module": "T1", "filter": { "section": "movies", "name": "Most Watched Movies this month", "path": "/movies/watched/monthly", "query": "" } }
    { "module": "L3", "filter": { "section": "lists", "name": "Rotten Tomatoes Best Movies of 2026", "path": "/lists/33527137/items", "query": "" } }
    { "module": "L3", "filter": { "section": "lists", "name": "Rotten Tomatoes Best TV of 2026", "path": "/lists/33527307/items", "query": "" } }
    { "module": "L1", "filter": { "section": "shows", "name": "Anticipated TV Shows", "path": "/shows/anticipated", "query": "" } }
    { "module": "L1", "filter": { "section": "movies", "name": "Anticipated Movies", "path": "/movies/anticipated", "query": "" } }
    { "module": "L2", "filter": { "section": "lists", "name": "IMDb Top 250 Movies", "path": "/lists/2142753/items", "query": "" } }
    { "module": "L2", "filter": { "section": "lists", "name": "IMDb Top 250 TV Shows", "path": "/lists/2143363/items", "query": "" } }
    """

    let defaultConfig = """
    { "module": "Browse", "filter": { "section": "", "name": "", "path": "", "query": "" } }
    { "module": "Following", "filter": { "section": "following", "name": "Social Activity", "path": "", "query": "" } }
    { "module": "XL1", "showsTitle": false, "filter": { "section": "trending_and_recommended", "name": "", "path": "", "query": "" } }
    { "module": "ToWatch", "filter": { "section": "episodes_to_watch", "name": "Up Next", "path": "", "query": "" } }
    { "module": "Comments", "filter": { "section": "comments", "name": "Comments", "path": "", "query": "" } }
    { "module": "L3", "filter": { "section": "watchlist", "name": "Your Watchlist", "path": "/sync/watchlist", "query": "", "limit": 50 } }
    { "module": "Services", "filter": { "section": "services", "name": "Streaming On", "path": "", "query": "" } }
    { "module": "L1", "filter": { "section": "shows", "name": "Trending TV Shows", "path": "/shows/trending", "query": "" } }
    { "module": "L1", "filter": { "section": "movies", "name": "Trending Movies", "path": "/movies/trending", "query": "" } }
    { "module": "L2", "filter": { "section": "lists", "name": "Animated Posters", "path": "/users/kcador/lists/animated-posters/items", "query": "sort_by=random", "limit": 100 } }
    { "module": "T1", "filter": { "section": "shows", "name": "Most Watched TV Shows", "path": "/shows/watched/monthly", "query": "" } }
    { "module": "T1", "filter": { "section": "movies", "name": "Most Watched Movies", "path": "/movies/watched/monthly", "query": "" } }
    { "module": "L3", "filter": { "section": "lists", "name": "Rotten Tomatoes Best Movies of 2026", "path": "/lists/33527137/items", "query": "" } }
    { "module": "L3", "filter": { "section": "lists", "name": "Rotten Tomatoes Best TV of 2026", "path": "/lists/33527307/items", "query": "" } }
    { "module": "L1", "filter": { "section": "shows", "name": "Anticipated TV Shows", "path": "/shows/anticipated", "query": "" } }
    { "module": "L1", "filter": { "section": "movies", "name": "Anticipated Movies", "path": "/movies/anticipated", "query": "" } }
    { "module": "L2", "filter": { "section": "shows", "name": "TV Shows Recommendations", "path": "/recommendations/shows", "query": "" } }
    { "module": "L2", "filter": { "section": "movies", "name": "Movies Recommendations", "path": "/recommendations/movies", "query": "" } }
    { "module": "History", "filter": { "section": "History", "name": "History", "path": "", "query": "" } }
    { "module": "In Review", "filter": { "section": "in_review", "name": "", "path": "", "query": "" } }
    """

    let moviesConfig = """
    { "module": "Movies", "filter": { "section": "", "name": "", "path": "", "query": "" } }
    { "module": "C1", "showsTitle": false, "filter": { "section": "movies", "name": "", "path": "/movies/trending", "query": "", "limit": 10 } }
    { "module": "Genres", "filter": { "section": "genres-movies", "name": "By Genres", "path": "", "query": "" } }
    { "module": "L2", "filter": { "section": "movies", "name": "Box Office", "path": "/movies/boxoffice", "query": "" } }
    { "module": "L1", "filter": { "section": "movies", "name": "Anticipated Movies", "path": "/movies/anticipated", "query": "" } }
    { "module": "L3", "filter": { "section": "lists", "name": "Rotten Tomatoes Best Movies of 2026", "path": "/lists/33527137/items", "query": "" } }
    { "module": "L1", "filter": { "section": "lists", "name": "2026 Academy Awards Nominees and Winners", "path": "/lists/33802052/items", "query": "" } }
    { "module": "L1", "filter": { "section": "lists", "name": "2026 Golden Globes Nominees and Winners", "path": "/lists/33516535/items", "query": "" } }
    { "module": "L1", "filter": { "section": "lists", "name": "Rotten Tomatoes Best Horror Movies of 2026", "path": "/lists/33560795/items", "query": "" } }
    { "module": "L1", "filter": { "section": "lists", "name": "A24", "path": "/lists/33148307/items/movie", "query": "" } }
    { "module": "T1", "filter": { "section": "movies", "name": "Most Favorited Movies", "path": "/movies/favorited/monthly", "query": "" } }
    { "module": "L3", "filter": { "section": "lists", "name": "IMDb Top 250 Movies", "path": "/lists/2142753/items", "query": "" } }
    { "module": "L2", "filter": { "section": "movies", "name": "Academy Awards Best Picture Winners", "path": "/lists/832943/items", "query": "" } }
    { "module": "L1", "filter": { "section": "lists", "name": "1001 Movies You Must See Before You Die", "path": "/lists/37675689/items", "query": "sort_by=percentage&sort_how=desc" } }
    { "module": "L1", "filter": { "section": "lists", "name": "Letterboxd Top 250", "path": "/lists/22962533/items", "query": "" } }
    { "module": "L1", "filter": { "section": "lists", "name": "Marvel Cinematic Universe", "path": "/lists/1248149/items/shows,movies", "query": "" } }
    { "module": "L1", "filter": { "section": "lists", "name": "DC Universe", "path": "/lists/1257909/items", "query": "" } }
    { "module": "L1", "filter": { "section": "lists", "name": "Walt Disney Animation Studios", "path": "/lists/1406012/items", "query": "" } }
    { "module": "L1", "filter": { "section": "lists", "name": "Pixar", "path": "/lists/801240/items", "query": "" } }
    { "module": "L1", "filter": { "section": "lists", "name": "Studio Ghibli", "path": "/lists/36748244/items", "query": "" } }
    \(BrowseConfigManager.serviceRails(section: "movies", title: "Movies"))
    { "module": "L2", "filter": { "section": "movies", "name": "Movies Recommendations", "path": "/recommendations/movies", "query": "" } }
    """

    let showsConfig = """
    { "module": "TV Shows", "filter": { "section": "", "name": "", "path": "", "query": "" } }
    { "module": "C1", "showsTitle": false, "filter": { "section": "shows", "name": "", "path": "/shows/trending", "query": "", "limit": 10 } }
    { "module": "Genres", "filter": { "section": "genres-shows", "name": "By Genres", "path": "", "query": "" } }
    { "module": "ToWatch", "filter": { "section": "episodes_to_watch", "name": "Up Next", "path": "", "query": "" } }
    { "module": "L1", "filter": { "section": "shows", "name": "Anticipated TV Shows", "path": "/shows/anticipated", "query": "" } }
    { "module": "L3", "filter": { "section": "lists", "name": "Rotten Tomatoes Best TV of 2026", "path": "/lists/33527307/items", "query": "" } }
    { "module": "L1", "filter": { "section": "lists", "name": "IMDb Popular TV Shows", "path": "/lists/2143362/items", "query": "" } }
    { "module": "L1", "filter": { "section": "lists", "name": "2026 Emmy Nominees", "path": "/lists/35933016/items", "query": "" } }
    { "module": "L1", "filter": { "section": "lists", "name": "Miniseries & Limited Series", "path": "/lists/21001063/items", "query": "" } }
    { "module": "T1", "filter": { "section": "shows", "name": "Most Favorited TV Shows", "path": "/shows/favorited/monthly", "query": "" } }
    { "module": "L2", "filter": { "section": "lists", "name": "IMDb Top 250 TV Shows", "path": "/lists/2143363/items", "query": "" } }
    { "module": "L1", "filter": { "section": "lists", "name": "Rolling Stone's 100 Greatest TV Shows", "path": "/lists/2748259/items", "query": "" } }
    { "module": "L1", "filter": { "section": "lists", "name": "IGN Top 100 Animated Series", "path": "/lists/37675685/items", "query": "" } }
    { "module": "L1", "filter": { "section": "lists", "name": "100 Anime to Watch Before You Die", "path": "/lists/5707382/items", "query": "" } }
    \(BrowseConfigManager.serviceRails(section: "shows", title: "Shows"))
    { "module": "L2", "filter": { "section": "shows", "name": "TV Shows Recommendations", "path": "/recommendations/shows", "query": "" } }
    """

    func serviceConfiguration(for filter: SavedFilter) -> String {
        return """
        { "module": \"\(filter.name)\", "filter": { "section": "", "name": "", "path": "", "query": "" } }
        { "module": "C1", "showsTitle": false, "filter": { "section": "shows", "name": "", "path": "/shows/trending", "query": \"\(filter.query)\", "limit": 10 } }
        { "module": "L1", "filter": { "section": "shows", "name": "Most Watched Shows", "path": "/shows/watched/monthly", "query": \"\(filter.query)\" } }
        { "module": "L2", "filter": { "section": "movies", "name": "Most Watched Movies", "path": "/movies/watched/monthly", "query": \"\(filter.query)\" } }
        { "module": "L1", "filter": { "section": "shows", "name": "Popular Shows", "path": "/shows/popular", "query": \"\(filter.query)\" } }
        { "module": "L2", "filter": { "section": "movies", "name": "Popular Movies", "path": "/movies/popular", "query": \"\(filter.query)\" } }
        { "module": "L3", "filter": { "section": "movies,shows", "name": "Action & Adventure", "path": "/media/trending", "query": "genres=action,adventure&\(filter.query)" } }
        { "module": "L3", "filter": { "section": "movies,shows", "name": "Drama & Romance", "path": "/media/trending", "query": "genres=drama,romance&\(filter.query)" } }
        { "module": "L3", "filter": { "section": "movies,shows", "name": "Science Fiction & Fantasy", "path": "/media/trending", "query": "genres=science-fiction,fantasy&\(filter.query)" } }
        { "module": "L3", "filter": { "section": "movies,shows", "name": "Comedy & Family", "path": "/media/trending", "query": "genres=comedy,family&\(filter.query)" } }
        { "module": "L3", "filter": { "section": "movies,shows", "name": "Crime & Mystery", "path": "/media/trending", "query": "genres=crime,mystery&\(filter.query)" } }
        { "module": "L3", "filter": { "section": "movies,shows", "name": "Animation & Children", "path": "/media/trending", "query": "genres=animation,children&\(filter.query)" } }
        { "module": "L3", "filter": { "section": "movies,shows", "name": "And More", "path": "/media/trending", "query": "genres=-action,-adventure,-animation,-children,-comedy,-family,-science-fiction,-fantasy,-drama,-romance&\(filter.query)" } }
        """
    }

    let newAndHot = """
    { "module": "This Week", "filter": { "section": "", "name": "", "path": "", "query": "" } }
    { "module": "C1", "showsTitle": false, "filter": { "section": "movies,shows", "name": "Popular Trailers", "path": "/users/kcador/lists/27798292/items", "query": "" } }
    { "module": "L2", "filter": { "section": "movies", "name": "Anticipated Movies", "path": "/users/kcador/lists/27798170/items", "query": "" } }
    { "module": "L1", "filter": { "section": "shows", "name": "Anticipated Shows", "path": "/users/kcador/lists/27798248/items", "query": "" } }
    { "module": "L1", "filter": { "section": "shows", "name": "Returning Favorites", "path": "/users/kcador/lists/27798281/items", "query": "" } }
    { "module": "L1", "filter": { "section": "shows", "name": "Shows Status Changes", "path": "/users/kcador/lists/27798283/items", "query": "" } }
    { "module": "T1", "filter": { "section": "shows", "name": "Most Watched Movies", "path": "/users/kcador/lists/27798291/items", "query": "" } }
    { "module": "T1", "filter": { "section": "movies", "name": "Most Watched Shows", "path": "/users/kcador/lists/27798288/items", "query": "" } }
    """

    func genreConfiguration(for filter: SavedFilter) -> String {
        if filter.path.localizedCaseInsensitiveContains("show") {
            return """
            { "module": \"\(filter.name)\", "filter": { "section": "", "name": "", "path": "", "query": "" } }
            { "module": "C1", "showsTitle": false, "filter": { "section": "shows", "name": "", "path": "/shows/trending", "query": \"\(filter.query)\" }, "limit": 10 }
            { "module": "L1", "filter": { "section": "shows", "name": "\(String(format: NSLocalizedString("Most Watched %@ TV Shows", comment: ""), filter.name.localizedMediaMetadata))", "path": "/shows/watched/monthly", "query": \"\(filter.query)\" } }
            { "module": "L1", "filter": { "section": "shows", "name": "\(String(format: NSLocalizedString("Most Popular %@ TV Shows", comment: ""), filter.name.localizedMediaMetadata))", "path": "/shows/popular", "query": \"\(filter.query)\" } }
            { "module": "L2", "filter": { "section": "shows", "name": "\(String(format: NSLocalizedString("Most Anticipated %@ TV Shows", comment: ""), filter.name.localizedMediaMetadata))", "path": "/shows/anticipated", "query": \"\(filter.query)\" } }
            """
        } else {
            return """
            { "module": \"\(filter.name)\", "filter": { "section": "", "name": "", "path": "", "query": "" } }
            { "module": "C1", "showsTitle": false, "filter": { "section": "movies", "name": "", "path": "/movies/trending", "query": \"\(filter.query)\", "limit": 10 } }
            { "module": "L1", "filter": { "section": "movies", "name": "\(String(format: NSLocalizedString("Most Watched %@ Movies", comment: ""), filter.name.localizedMediaMetadata))", "path": "/movies/watched/monthly", "query": \"\(filter.query)\" } }
            { "module": "L1", "filter": { "section": "movies", "name": "\(String(format: NSLocalizedString("Most Popular %@ Movies", comment: ""), filter.name.localizedMediaMetadata))", "path": "/movies/popular", "query": \"\(filter.query)\" } }
            { "module": "L2", "filter": { "section": "movies", "name": "\(String(format: NSLocalizedString("Most Anticipated %@ Movies", comment: ""), filter.name.localizedMediaMetadata))", "path": "/movies/anticipated", "query": \"\(filter.query)\" } }
            """
        }
    }
}
