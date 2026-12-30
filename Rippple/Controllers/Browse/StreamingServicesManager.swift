//
//  StreamingServicesManager.swift
//  Rippple
//
//  Created by Kevin Cador on 19/11/2026.
//  Copyright © Trakt. All rights reserved.
//

import Foundation
import Receiver
import TinyStorage

struct StreamingService {
    let name: String
    let logoName: String
    let slugs: [String]

    var query: String {
        "watchnow=\(slugs.joined(separator: ","))"
    }
}

/// Broadcasts when the services available in the user's watch now country change.
let (onStreamingServicesChangedTransmitter, onStreamingServicesChangedReceiver) = Receiver<Void>.make(with: .hot)

/// Knows which streaming services Trakt has sources for in the user's watch now country. Trakt drops a `watchnow` filter
/// that matches no source there and returns unfiltered results. Signed out, Trakt filters in the US, so services missing
/// from the country are requested signed out and labelled as the US catalogue.
final class StreamingServicesManager {
    static let shared = StreamingServicesManager()

    static let services = [StreamingService(name: "Netflix", logoName: "Netflix", slugs: ["netflix"]),
                           StreamingService(name: "Disney+", logoName: "Disney+", slugs: ["disney_plus"]),
                           StreamingService(name: "Prime Video", logoName: "Prime Video", slugs: ["amazon_prime_video"]),
                           StreamingService(name: "Apple TV", logoName: "Apple TV+", slugs: ["apple_tv_plus"]),
                           StreamingService(name: "HBO Max", logoName: "Max", slugs: ["hbo_max"]),
                           StreamingService(name: "Paramount+", logoName: "Paramount+", slugs: ["paramountplusessential", "paramount_plus_premium"]),
                           StreamingService(name: "Hulu", logoName: "Hulu", slugs: ["hulu"]),
                           StreamingService(name: "Peacock", logoName: "Peacock", slugs: ["peacock", "peacock_premium_plus"]),
                           StreamingService(name: "Crunchyroll", logoName: "Crunchyroll", slugs: ["crunchyroll"])]

    private struct StoredSources: Codable {
        let slugs: Set<String>
        let date: Date
    }

    private static let refreshInterval: TimeInterval = 24 * 60 * 60
    private static let keywordSources: Set<String> = ["subscriptions", "free", "any", "favorites"]
    /// Slugs saved by older versions that Trakt no longer matches.
    private static let legacySlugs = ["us-hulu": "hulu"]

    private let disposeBag = DisposeBag()
    private let lock = NSLock()
    private var country: String?
    private var availableSlugs: Set<String>?
    private var lookupFailed = false
    private var requestedCountry: String?

    private init() {
        onSettingsChangedReceiver.listen { [weak self] _ in
            guard let self = self else { return }
            self.refresh()
        }.disposed(by: disposeBag)
    }

    /// Whether the Streaming On tiles can show: once the country's services are known, or once a lookup failed. After a
    /// failure availability stays unknown, so requests keep the token until a later lookup succeeds.
    var isLoaded: Bool {
        lock.lock()
        defer { lock.unlock() }
        return availableSlugs != nil || lookupFailed
    }

    /// Whether a catalogue request filters only on services missing from the user's country. Such requests are sent
    /// signed out so Trakt filters them in the US instead of ignoring the filter. Account requests keep the token.
    func usesUSCatalogue(path: String, query: String) -> Bool {
        guard ["/media/", "/all/", "/movies/", "/shows/"].contains(where: { path.hasPrefix($0) }),
              let value = query.components(separatedBy: "&").first(where: { $0.hasPrefix("watchnow=") })?.dropFirst("watchnow=".count) else {
            return false
        }
        let slugs = Set(value.lowercased().components(separatedBy: ",").map {
            let slug = $0.trimmingCharacters(in: .whitespaces)
            return StreamingServicesManager.legacySlugs[slug] ?? slug
        })
        guard slugs.isDisjoint(with: StreamingServicesManager.keywordSources) else { return false }

        lock.lock()
        let available = availableSlugs
        lock.unlock()
        return available.map { $0.isDisjoint(with: slugs) } ?? false
    }

    /// Shows the stored services for the user's country, then loads them when they are missing or a day old.
    func refresh() {
        let country = (UserManager.shared.currentUserWatchNowCountry ?? "us").lowercased()
        let storageKey = "StreamingServicesManager.sources.\(country)"
        let stored = TinyStorage.cache.retrieve(type: StoredSources.self, forKey: storageKey)

        lock.lock()
        let changed = self.country != country || (stored != nil && availableSlugs != stored?.slugs)
        if changed {
            self.country = country
            availableSlugs = stored?.slugs
            lookupFailed = false
        }
        let isRequesting = requestedCountry == country
        let isFresh = stored.map { Date().timeIntervalSince($0.date) < StreamingServicesManager.refreshInterval } ?? false
        if !isFresh, !isRequesting {
            requestedCountry = country
        }
        lock.unlock()

        if changed {
            StreamingServicesManager.broadcastChange()
        }

        guard !isFresh, !isRequesting else { return }

        TraktAPIProvider.provider.request(.watchNowSources(country: country), callbackQueue: .global(qos: .userInitiated)) { [weak self] result in
            guard let self = self else { return }

            var slugs: Set<String>?
            do {
                let sources = try result.get().filterSuccessfulStatusCodes()
                    .map([[String: [WatchNowSource]]].self, using: TraktAPIProvider.decoder)
                    .flatMap { $0[country] ?? [] }
                slugs = Set(sources.map(\.source))
            } catch {
                print("Error Fetching Watch Now Sources \(error)")
            }

            if let slugs = slugs {
                TinyStorage.cache.store(StoredSources(slugs: slugs, date: Date()), forKey: storageKey)
            }

            self.lock.lock()
            if self.requestedCountry == country {
                self.requestedCountry = nil
            }
            var applied = false
            if self.country == country {
                if let slugs = slugs, slugs != self.availableSlugs {
                    self.availableSlugs = slugs
                    self.lookupFailed = false
                    applied = true
                } else if slugs == nil, self.availableSlugs == nil, !self.lookupFailed {
                    self.lookupFailed = true
                    applied = true
                }
            }
            self.lock.unlock()

            if applied {
                StreamingServicesManager.broadcastChange()
            }
        }
    }

    /// Signed out, Trakt can't apply `ignore_watched`, so US catalogue results drop watched titles here instead.
    /// Call it on the main thread, where watched history is updated.
    func removingWatched(from items: [MediaItem], filter: SavedFilter) -> [MediaItem] {
        guard removesWatchedLocally(filter: filter) else { return items }
        return items.filter { item in
            if let movie = item.movie {
                return !movie.isWatched
            }
            if let traktId = item.show?.identifiers.trakt {
                return !SyncWatchedManager.shared.isWatched(type: .shows, traktId: traktId)
            }
            return true
        }
    }

    /// The same rule for a list that is already stored, when it is displayed again after a watch.
    func removingWatched(from medias: [MediaModel]) -> [MediaModel] {
        medias.filter { media in
            switch media {
            case .movie(let movie):
                return !movie.isWatched
            case .show(let show):
                guard let traktId = show.identifiers.trakt else { return true }
                return !SyncWatchedManager.shared.isWatched(type: .shows, traktId: traktId)
            default:
                return true
            }
        }
    }

    func removesWatchedLocally(filter: SavedFilter) -> Bool {
        filter.query.components(separatedBy: "&").contains("ignore_watched=true") && usesUSCatalogue(path: filter.path, query: filter.query)
    }

    /// Replaces legacy `watchnow` slugs saved in Shelf rows with the ones Trakt matches.
    static func normalizedQuery(_ query: String) -> String {
        query.components(separatedBy: "&").map { part in
            guard part.hasPrefix("watchnow=") else { return part }
            let slugs = part.dropFirst("watchnow=".count).components(separatedBy: ",").map { legacySlugs[$0.lowercased()] ?? $0 }
            return "watchnow=" + slugs.joined(separator: ",")
        }
        .joined(separator: "&")
    }

    /// The title to show for a filter, marking the US catalogue without renaming the stored filter.
    func displayName(of filter: SavedFilter, name: String) -> String {
        usesUSCatalogue(path: filter.path, query: filter.query) ? String(format: NSLocalizedString("%@ (US)", comment: ""), name) : name
    }

    /// Listeners update Browse UI and configurations, so changes are delivered on the main thread.
    private static func broadcastChange() {
        DispatchQueue.main.async {
            onStreamingServicesChangedTransmitter.broadcast(())
        }
    }
}

extension SavedFilter {
    var browseTitle: String {
        for service in StreamingServicesManager.services {
            switch name {
            case "On \(service.name)": return String(format: NSLocalizedString("On %@", comment: ""), service.name)
            case "Movies on \(service.name)": return String(format: NSLocalizedString("Movies on %@", comment: ""), service.name)
            case "Shows on \(service.name)": return String(format: NSLocalizedString("Shows on %@", comment: ""), service.name)
            default: continue
            }
        }
        return NSLocalizedString("browse." + name, value: name, comment: "")
    }

    var wallTitle: String {
        switch path {
        case "/sync/watchlist", "/sync/favorites", "/users/me/watched/movies", "/users/me/watched/shows",
             "/users/me/collection/movies", "/users/me/collection/shows":
            return NSLocalizedString(name, comment: "")
        default: return name
        }
    }
}
