//
//  ToWatchLink.swift
//  Rippple
//
//  Created by Kevin Cador on 02/12/2026.
//  Copyright © Trakt. All rights reserved.
//

import UIKit

/// A list To Watch reads from, as the stats card menu and the source headers open it.
enum ToWatchLink {
    /// The side of To Watch a link is opened from: its list opens showing only that media type.
    enum MediaType {
        case shows
        case movies
    }

    case pinnedShows
    case pinnedMovies
    case watchedShows
    case watchlist(MediaType)
    case favorites(MediaType)
    case library(MediaType)
    case list(List)
    case smartSearch(SmartSearch)

    init?(list: List?, smartSearch: SmartSearch?) {
        if let list = list {
            self = .list(list)
        } else if let smartSearch = smartSearch {
            self = .smartSearch(smartSearch)
        } else {
            return nil
        }
    }

    func action(from controller: UIViewController) -> UIAction {
        UIAction(title: title, image: UIImage(systemName: imageName)) { [weak controller] _ in
            guard let controller = controller else { return }
            self.open(from: controller)
        }
    }

    func open(from controller: UIViewController) {
        guard let destination = makeViewController() else { return }
        controller.show(destination, sender: controller)
    }

    private var title: String {
        switch self {
        case .pinnedShows:
            return String(localized: "Pinned Shows")
        case .pinnedMovies:
            return String(localized: "Pinned Movies")
        case .watchedShows:
            return String(localized: "toWatch.watched")
        case .watchlist:
            return String(localized: "Watchlist")
        case .favorites:
            return String(localized: "Favorites")
        case .library:
            return String(localized: "Library")
        case .list(let list):
            return list.name
        case .smartSearch(let smartSearch):
            return smartSearch.name?.capitalized ?? "Smart Search"
        }
    }

    private var imageName: String {
        switch self {
        case .pinnedShows, .pinnedMovies:
            return "pin"
        case .watchedShows:
            return "checkmark"
        case .watchlist:
            return "bookmark"
        case .favorites:
            return "star"
        case .library:
            return "book"
        case .list(let list):
            return list.isSmartList ? "sparkles" : "list.bullet"
        case .smartSearch:
            return "sparkles"
        }
    }

    private func makeViewController() -> UIViewController? {
        let storyboard = UIStoryboard(name: "Main", bundle: nil)
        switch self {
        case .pinnedShows:
            return storyboard.instantiateViewController(withIdentifier: "PinnedShowsViewController")
        case .pinnedMovies:
            return storyboard.instantiateViewController(withIdentifier: "PinnedMoviesViewController")
        case .watchedShows:
            let watchedViewController = storyboard.instantiateViewController(withIdentifier: "WatchedViewController") as? WatchedViewController
            watchedViewController?.openingFilter = .shows
            return watchedViewController
        case .watchlist(let mediaType):
            let watchlistViewController = storyboard.instantiateViewController(withIdentifier: "WatchlistViewController") as? WatchlistViewController
            watchlistViewController?.openingFilter = mediaType == .shows ? .shows : .movies
            return watchlistViewController
        case .favorites(let mediaType):
            let userFavoritesViewController = storyboard.instantiateViewController(withIdentifier: "UserFavoritesViewController") as? UserFavoritesViewController
            userFavoritesViewController?.openingFilter = mediaType == .shows ? .shows : .movies
            return userFavoritesViewController
        case .library(let mediaType):
            let collectionViewController = storyboard.instantiateViewController(withIdentifier: "CollectionViewController") as? CollectionViewController
            collectionViewController?.openingFilter = mediaType == .shows ? .shows : .movies
            return collectionViewController
        case .list(let list):
            return storyboard.instantiateViewController(identifier: "ListViewController") { coder in
                ListViewController(coder: coder, list: list, user: list.user)
            }
        case .smartSearch(let smartSearch):
            let searchResultsViewController = storyboard.instantiateViewController(withIdentifier: "SearchResultsViewController") as? SearchResultsViewController
            searchResultsViewController?.aSmartSearch = smartSearch
            return searchResultsViewController
        }
    }
}
