//
//  Media.swift
//  Rippple
//
//  Created by Kevin Cador on 23/11/2017.
//  Copyright © Trakt. All rights reserved.
//

import Foundation
import SafariServices
import UIKit
import UserNotifications

enum MediaModel: Equatable, Hashable, Codable {
    enum CodingKeys: Int, CodingKey {
        case type
        case movie
        case show
        case episode
        case season
        case list
        case showProgress
    }

    enum MediaModelError: Error {
        case decodingError
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard let type = try CodingKeys(intValue: container.decode(Int.self, forKey: .type)) else {
            throw MediaModelError.decodingError
        }
        switch type {
        case .type:
            throw MediaModelError.decodingError
        case .movie:
            let movie = try container.decode(Movie.self, forKey: .movie)
            self = .movie(movie)
        case .show:
            let show = try container.decode(Show.self, forKey: .show)
            self = .show(show)
        case .episode:
            let show = try container.decode(Show.self, forKey: .show)
            let episode = try container.decode(Episode.self, forKey: .episode)
            self = .episode(episode, show)
        case .season:
            let show = try container.decode(Show.self, forKey: .show)
            let season = try container.decode(Season.self, forKey: .season)
            self = .season(season, show)
        case .list:
            let list = try container.decode(List.self, forKey: .list)
            self = .list(list)
        case .showProgress:
            let show = try container.decode(Show.self, forKey: .show)
            let progress = try container.decode(ShowProgress.self, forKey: .showProgress)
            self = .showProgress(show, progress)
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .movie(let movie):
            try container.encode(CodingKeys.movie.intValue!, forKey: .type)
            try container.encode(movie, forKey: .movie)
        case .show(let show):
            try container.encode(CodingKeys.show.intValue!, forKey: .type)
            try container.encode(show, forKey: .show)
        case .episode(let episode, let show):
            try container.encode(CodingKeys.episode.intValue!, forKey: .type)
            try container.encode(show, forKey: .show)
            try container.encode(episode, forKey: .episode)
        case .season(let season, let show):
            try container.encode(CodingKeys.season.intValue!, forKey: .type)
            try container.encode(show, forKey: .show)
            try container.encode(season, forKey: .season)
        case .list(let list):
            try container.encode(CodingKeys.list.intValue!, forKey: .type)
            try container.encode(list, forKey: .list)
        case .showProgress(let show, let progress):
            try container.encode(CodingKeys.showProgress.intValue!, forKey: .type)
            try container.encode(show, forKey: .show)
            try container.encode(progress, forKey: .showProgress)
        }
    }

    static func == (lhs: MediaModel, rhs: MediaModel) -> Bool {
        switch (lhs, rhs) {
        case (.movie(let left), .movie(let right)): return left == right
        case (.show(let left), .show(let right)): return left == right
        case (.episode(let left, _), .episode(let right, _)): return left == right
        case (.season(let left, _), .season(let right, _)): return left == right
        case (.list(let left), .list(let right)): return left == right
        case (.showProgress(let left, let left2), .showProgress(let right, let right2)): return left == right && left2.nextEpisodeToWatch == right2.nextEpisodeToWatch && left2.toRewatchCount == right2.toRewatchCount
        default: return false
        }
    }

    func hash(into hasher: inout Hasher) {
        switch self {
        case .movie(let movie):
            hasher.combine(movie)
        case .show(let show):
            hasher.combine(show)
        case .episode(let episode, _):
            hasher.combine(episode)
        case .season(let season, _):
            hasher.combine(season)
        case .list(let list):
            hasher.combine(list)
        case .showProgress(let show, let progress):
            hasher.combine(show)
            hasher.combine(progress.nextEpisodeToWatch)
            hasher.combine(progress.toRewatchCount)
        }
    }

    var mediaTitle: String {
        displayTitle(using: nil)
    }

    func displayTitle(using translations: MediaTranslations?) -> String {
        switch self {
        case .movie(let movie):
            return "\(translations?.title ?? movie.title)\((movie.releaseYear != nil) ? " · \(movie.releaseYear!)" : "")"
        case .show(let show):
            return "\(translations?.title ?? show.title)\((show.releaseYear != nil) ? " · \(show.releaseYear!)" : "")"
        case .episode(let episode, let show):
            return "\(translations?.title ?? show.title) · \(episode.localizedEpisodeNumber)"
        case .season(let season, let show):
            return "\(translations?.title ?? show.title) · \(translations?.seasonTitle ?? season.title ?? season.localizedSeasonNumber)"
        case .list(let list):
            return "\(list.name.emojiUnescapedString)"
        case .showProgress(let show, _):
            return "\(translations?.title ?? show.title)"
        }
    }

    var traktId: Int64 {
        switch self {
        case .movie(let movie):
            return movie.identifiers.trakt!
        case .show(let show):
            return show.identifiers.trakt!
        case .episode(let episode, _):
            return episode.identifiers.trakt!
        case .season(let season, _):
            return season.identifiers.trakt!
        case .list(let list):
            return list.identifiers.trakt!
        case .showProgress(let show, _):
            return show.identifiers.trakt!
        }
    }

    var tmdbId: Int64? {
        switch self {
        case .movie(let movie):
            return movie.identifiers.tmdb
        case .show(let show):
            return show.identifiers.tmdb
        case .episode(let episode, _):
            return episode.identifiers.tmdb
        case .season(let season, _):
            return season.identifiers.tmdb
        case .list:
            fatalError("Impossible to get a tmdb id for a trakt list, always")
        case .showProgress:
            fatalError("Impossible to get a tmdb id for a trakt show progress, doesn't make sense")
        }
    }

    case movie(Movie)
    case show(Show)
    case episode(Episode, Show)
    case season(Season, Show)
    case list(List)

    case showProgress(Show, ShowProgress)

    init(item: MediaItem) {
        switch item.type {
        case .movie:
            self = .movie(item.movie!)
        case .show:
            self = .show(item.show!)
        case .season:
            self = .season(item.season!, item.show!)
        case .episode:
            self = .episode(item.episode!, item.show!)
        case .list, .officiallist:
            self = .list(item.list!)
        case .unknown:
            fatalError("Unknonw media type")
        }
    }

    init?(item: HistoryItem) {
        if let movie = item.movie {
            self = .movie(movie)
        } else if let show = item.show, let episode = item.episode {
            self = .episode(episode, show)
        } else {
            return nil
        }
    }

    init?(item: NoteItem) {
        switch item.type {
        case .movie:
            self = .movie(item.movie!)
        case .show:
            self = .show(item.show!)
        case .episode:
            self = .episode(item.episode!, item.show!)
        case .season:
            self = .season(item.season!, item.show!)
        case .unknown:
            return nil
        }
    }

    init(item: WatchlistItem) {
        switch item.type {
        case .movie:
            self = .movie(item.movie!)
        case .show:
            self = .show(item.show!)
        case .season:
            self = .season(item.season!, item.show!)
        case .episode:
            self = .episode(item.episode!, item.show!)
        case .list, .officiallist:
            self = .list(item.list!)
        case .unknown:
            fatalError("Unknonw media type")
        }
    }

    init(item: CollectionItem) {
        switch item.type {
        case .movie:
            self = .movie(item.movie!)
        case .show:
            self = .show(item.show!)
        case .season:
            self = .season(item.season!, item.show!)
        case .episode:
            self = .episode(item.episode!, item.show!)
        case .list, .officiallist:
            self = .list(item.list!)
        case .unknown:
            fatalError("Unknonw media type")
        }
    }

    init(item: RatedItem) {
        switch item.type {
        case .movie:
            self = .movie(item.movie!)
        case .show:
            self = .show(item.show!)
        case .season:
            self = .season(item.season!, item.show!)
        case .episode:
            self = .episode(item.episode!, item.show!)
        case .unknown:
            fatalError("Unknonw media type")
        }
    }

    init(item: WatchedItem) {
        switch item.type {
        case .movie:
            self = .movie(item.movie!)
        case .show:
            self = .show(item.show!)
        case .season:
            self = .season(item.season!, item.show!)
        case .episode:
            self = .episode(item.episode!, item.show!)
        case .list, .officiallist:
            self = .list(item.list!)
        case .unknown:
            fatalError("Unknonw media type")
        }
    }

    init?(item: WatchingItem) {
        if item.movie != nil {
            self = .movie(item.movie!)
        } else if item.episode != nil {
            self = .episode(item.episode!, item.show!)
        } else {
            return nil
        }
    }

    var movie: Movie? {
        if case .movie(let movie) = self {
            return movie
        } else {
            return nil
        }
    }

    ///    @available(*, deprecated, message: "Use other accessor instead")
    var show: Show? {
        if case .show(let show) = self {
            return show
        } else if case .showProgress(let show, _) = self {
            return show
        } else if case .season(_, let show) = self {
            return show
        } else if case .episode(_, let show) = self {
            return show
        } else {
            return nil
        }
    }

    var showShow: Show? {
        if case .show(let show) = self {
            return show
        } else {
            return nil
        }
    }

    var showProgressShow: Show? {
        if case .showProgress(let show, _) = self {
            return show
        } else {
            return nil
        }
    }

    var toRewatchCount: Int {
        if case .showProgress(_, let progress) = self {
            return progress.toRewatchCount
        } else {
            return 0
        }
    }

    var seasonShow: Show? {
        if case .season(_, let show) = self {
            return show
        } else {
            return nil
        }
    }

    var episodeShow: Show? {
        if case .episode(_, let show) = self {
            return show
        } else {
            return nil
        }
    }

    var season: Season? {
        if case .season(let season, _) = self {
            return season
        } else {
            return nil
        }
    }

    ///    @available(*, deprecated, message: "Use other accessor instead")
    var episode: Episode? {
        if case .episode(let episode, _) = self {
            return episode
        } else if case .showProgress(_, let progress) = self {
            return progress.nextEpisodeToWatch
        } else {
            return nil
        }
    }

    var episodeEpisode: Episode? {
        if case .episode(let episode, _) = self {
            return episode
        } else {
            return nil
        }
    }

    var showProgressEpisode: Episode? {
        if case .showProgress(_, let progress) = self {
            return progress.nextEpisodeToWatch
        } else {
            return nil
        }
    }

    var traktWebsiteMediaLink: URL? {
        switch self {
        case .movie(let movie):
            return URL(string: "https://app.trakt.tv/movies/\(movie.identifiers.slugOrTraktId)")
        case .show(let show):
            return URL(string: "https://app.trakt.tv/shows/\(show.identifiers.slugOrTraktId)")
        case .episode(let episode, let show):
            return URL(string: "https://app.trakt.tv/shows/\(show.identifiers.slugOrTraktId)/seasons/\(episode.season)/episodes/\(episode.number)")
        case .season(let season, let show):
            return URL(string: "https://app.trakt.tv/shows/\(show.identifiers.slugOrTraktId)/seasons/\(season.number)")
        case .list:
            fatalError()
        case .showProgress(let show, let progress):
            if let episode = progress.nextEpisodeToWatch {
                return URL(string: "https://app.trakt.tv/shows/\(show.identifiers.slugOrTraktId)/seasons/\(episode.season)/episodes/\(episode.number)")
            } else {
                return URL(string: "https://app.trakt.tv/shows/\(show.identifiers.slugOrTraktId)")
            }
        }
    }

    var ripppleappLink: URL? {
        switch self {
        case .movie(let movie):
            return URL(string: "https://rippple.app/movies/\(movie.identifiers.slugOrTraktId)")
        case .show(let show):
            return URL(string: "https://rippple.app/shows/\(show.identifiers.slugOrTraktId)")
        case .episode:
            fatalError()
        case .season:
            fatalError()
        case .list:
            fatalError()
        case .showProgress:
            fatalError()
        }
    }

    var deeplink: URL? {
        switch self {
        case .movie(let movie):
            return URL(string: "ripl://movies/\(movie.identifiers.trakt!)")
        case .show(let show):
            return URL(string: "ripl://shows/\(show.identifiers.trakt!)")
        case .episode(let episode, let show):
            return URL(string: "ripl://shows/\(show.identifiers.trakt!)/seasons/\(episode.season)/episodes/\(episode.number)")
        case .season(let season, let show):
            return URL(string: "ripl://shows/\(show.identifiers.trakt!)/seasons/\(season.number)")
        case .list:
            fatalError()
        case .showProgress(let show, let progress):
            if let episode = progress.nextEpisodeToWatch {
                return URL(string: "ripl://shows/\(show.identifiers.trakt!)/seasons/\(episode.season)/episodes/\(episode.number)")
            } else {
                return URL(string: "ripl://shows/\(show.identifiers.trakt!)")
            }
        }
    }

    var tmdbURL: URL? {
        switch self {
        case .movie(let movie):
            if let tmdbID = movie.identifiers.tmdb {
                return URL(string: "https://www.themoviedb.org/movie/\(tmdbID)")
            } else {
                return nil
            }
        case .show(let show):
            if let tmdbID = show.identifiers.tmdb {
                return URL(string: "https://www.themoviedb.org/tv/\(tmdbID)")
            } else {
                return nil
            }
        case .episode(let episode, let show):
            if let tmdbID = show.identifiers.tmdb {
                return URL(string: "https://www.themoviedb.org/tv/\(tmdbID)/season/\(episode.season)/episode/\(episode.number)")
            } else {
                return nil
            }
        case .season(let season, let show):
            if let tmdbID = show.identifiers.tmdb {
                return URL(string: "https://www.themoviedb.org/tv/\(tmdbID)/season/\(season.number)")
            } else {
                return nil
            }
        case .list:
            fatalError()
        case .showProgress:
            return nil
        }
    }

    var imdbURL: URL? {
        switch self {
        case .movie(let movie):
            if let imdbID = movie.identifiers.imdb {
                return URL(string: "https://www.imdb.com/title/\(imdbID)")
            } else {
                return nil
            }
        case .show(let show):
            if let imdbID = show.identifiers.imdb {
                return URL(string: "https://www.imdb.com/title/\(imdbID)")
            } else {
                return nil
            }
        case .episode(let episode, _):
            if let imdbID = episode.identifiers.imdb {
                return URL(string: "https://www.imdb.com/title/\(imdbID)")
            } else {
                return nil
            }
        case .season(let season, _):
            if let imdbID = season.identifiers.imdb {
                return URL(string: "https://www.imdb.com/title/\(imdbID)")
            } else {
                return nil
            }
        case .list:
            fatalError()
        case .showProgress:
            return nil
        }
    }

    var homepageURL: URL? {
        switch self {
        case .movie(let movie):
            if let homepage = movie.homepage {
                return URL(string: homepage)
            } else {
                return nil
            }
        case .show(let show):
            if let homepage = show.homepage {
                return URL(string: homepage)
            } else {
                return nil
            }
        case .episode:
            return nil
        case .season:
            return nil
        case .list:
            fatalError()
        case .showProgress:
            return nil
        }
    }

    var trailerURL: URL? {
        switch self {
        case .movie(let movie):
            if let trailer = movie.trailer {
                return URL(string: trailer)
            } else {
                return nil
            }
        case .show(let show):
            if let trailer = show.trailer {
                return URL(string: trailer)
            } else {
                return nil
            }
        case .episode:
            return nil
        case .season:
            return nil
        case .list:
            fatalError()
        case .showProgress:
            return nil
        }
    }
}

extension Movie {
    var mediaModel: MediaModel {
        return MediaModel(item: MediaItem(movie: self, show: nil, episode: nil, season: nil, list: nil, watchers: nil, listedAt: nil, collectedAt: nil, lastCollectedAt: nil, hiddenAt: nil, notes: nil))
    }

    private static let releaseSortDateFormatter: DateFormatter = {
        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.dateFormat = "yyyy-MM-dd"
        return dateFormatter
    }()

    /// Release date for sorting; a movie without one sorts as released on 1900-01-01.
    var releaseSortDate: Date {
        return Movie.releaseSortDateFormatter.date(from: released ?? "1900-01-01") ?? Date.distantPast
    }
}

extension Show {
    var mediaModel: MediaModel {
        return MediaModel(item: MediaItem(movie: nil, show: self, episode: nil, season: nil, list: nil, watchers: nil, listedAt: nil, collectedAt: nil, lastCollectedAt: nil, hiddenAt: nil, notes: nil))
    }
}

extension Episode {
    func mediaModel(given show: Show) -> MediaModel {
        return MediaModel(item: MediaItem(movie: nil, show: show, episode: self, season: nil, list: nil, watchers: nil, listedAt: nil, collectedAt: nil, lastCollectedAt: nil, hiddenAt: nil, notes: nil))
    }
}

extension Season {
    func mediaModel(given show: Show) -> MediaModel {
        return MediaModel(item: MediaItem(movie: nil, show: show, episode: nil, season: self, list: nil, watchers: nil, listedAt: nil, collectedAt: nil, lastCollectedAt: nil, hiddenAt: nil, notes: nil))
    }
}

extension MediaModel {
    private var checkinItem: CheckinItem? {
        if case .movie(let movie) = self {
            return CheckinItem(movie: movie)
        }
        if case .episode(let episode, _) = self {
            return CheckinItem(episode: episode)
        }
        return nil
    }

    func checkin() {
        guard let checkinItem = checkinItem else {
            return
        }

        SwiftMessages.show(message: String(localized: "Checking In..."), style: .loading)

        TraktAPIProvider.provider.request(TraktAPIService.checkin(item: checkinItem),
                                          callbackQueue: DispatchQueue.global(qos: .utility)) { result in
            switch result {
            case .success(let moyaResponse):
                do {
                    // check-in already in progress
                    if moyaResponse.statusCode == 409 {
                        DispatchQueue.main.async {
                            AppManager.shared.isUserInteractionEnabled = true
                            SwiftMessages.show(message: String(localized: "✌️ Check-in already in progress"), style: .standout)
                        }
                    } else {
                        let response = try moyaResponse.filterSuccessfulStatusCodes()

                        print("Check-in successful \(response)")

                        self.checkForStinger()

                        DispatchQueue.main.async {
                            WatchingManager.shared.refreshWatching()
                            AppManager.shared.isUserInteractionEnabled = true
                            SwiftMessages.show(message: String(localized: "▶️ Checked in"))
                            self.donate(.checkIn)
                        }
                    }
                } catch {
                    DispatchQueue.main.async {
                        AppManager.shared.isUserInteractionEnabled = true
                        SwiftMessages.show(message: String(localized: "😓 An error occurred"), style: .error(error))
                    }
                }
            case .failure(let error):
                DispatchQueue.main.async {
                    AppManager.shared.isUserInteractionEnabled = true
                    SwiftMessages.show(message: String(localized: "😓 An error occurred"), style: .error(error))
                }
            }
        }
    }

    private func checkForStinger() {
        guard case .movie(let movie) = self else { return } // not a movie

        if let tmdbId = movie.identifiers.tmdb {
            TmdbAPIProvider.provider.request(TmdbAPIService.movieKeywords(tmdbId), callbackQueue: DispatchQueue.global(qos: .utility)) { result in
                switch result {
                case .success(let moyaResponse):
                    do {
                        let response = try moyaResponse.filterSuccessfulStatusCodes()

                        let keywords = try response.map(Keywords.self, using: TraktAPIProvider.decoder).keywords.map { $0.name }

                        buildCheckinStingerNotification(for: keywords)
                    } catch {
                        print("Keywords (tmdb) request JSON mapping failed! \(error)")
                    }
                case .failure(let error):
                    print("Keywords (tmdb) request failure \(error)")
                }
            }
        }
    }

    private func buildCheckinStingerNotification(for keywords: [String]) {
        guard case .movie(let movie) = self else { return } // not a movie
        if UserDefaults.standard.bool(forKey: "Stinger.alert.type") == false { return } // user dosn't want it

        let identifier = "CheckinStingerNotification-\(movie.title)"

        let content = UNMutableNotificationContent()

        let stingerMap: [(String, String)] = [
            ("beforecreditsstinger", String(localized: "credits.before")),
            ("duringcreditsstinger", String(localized: "credits.during")),
            ("aftercreditsstinger", String(localized: "credits.after"))
        ]

        let found = stingerMap
            .filter { keywords.contains($0.0) }
            .map { $0.1 }

        guard !found.isEmpty else { return }

        let joined = found.formatted(.list(type: .and).locale(.ripppleDisplay))

        content.title = String(localized: "Watch out 👀")
        content.subtitle = found.count == 1 ? String(format: NSLocalizedString("%@-credits stinger", comment: ""), "\(found.first!.capitalized)") : String(format: NSLocalizedString("%@-credits stingers", comment: ""), "\(joined.capitalized)")
        content.body = String(format: NSLocalizedString("%@ includes %@-credits stinger%@.", comment: ""), "\(movie.title)", "\(joined)", "\(found.count > 1 ? "s" : "")")

        content.threadIdentifier = identifier
        content.userInfo = ["link": "ripl://movies/\(movie.identifiers.trakt!)"]
        content.interruptionLevel = .timeSensitive
        content.sound = nil

        let uuidString = identifier
        let request = UNNotificationRequest(identifier: uuidString,
                                            content: content,
                                            trigger: nil)

        let notificationCenter = UNUserNotificationCenter.current()
        notificationCenter.add(request) { error in
            if error != nil {
                print("notificationCenter.add error: \(error!)")
            } else {
                print("Added :\(request.content.title)\n\(request.content.body)")
            }
        }
    }

    func cancelCheckin() {
        SwiftMessages.show(message: String(localized: "Canceling Check-in..."), style: .loading)

        let identifier = "CheckinStingerNotification"
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [identifier])

        TraktAPIProvider.provider.request(TraktAPIService.cancelCheckin,
                                          callbackQueue: DispatchQueue.global(qos: .utility)) { /* [weak self] */ result in
//                                                    guard let self = self else { return }
            switch result {
            case .success(let moyaResponse):
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()

                    print("Cancel Check-in successful \(response)")

                    DispatchQueue.main.async {
                        WatchingManager.shared.refreshWatching(with: nil)
                        AppManager.shared.isUserInteractionEnabled = true
                        SwiftMessages.show(message: String(localized: "▶️ Check-in canceled"))
                        self.donate(.cancelCheckIn)
                    }
                } catch {
                    DispatchQueue.main.async {
                        AppManager.shared.isUserInteractionEnabled = true
                        SwiftMessages.show(message: String(localized: "😓 An error occurred"), style: .error(error))
                    }
                }
            case .failure(let error):
                DispatchQueue.main.async {
                    AppManager.shared.isUserInteractionEnabled = true
                    SwiftMessages.show(message: String(localized: "😓 An error occurred"), style: .error(error))
                }
            }
        }
    }

    func markWatchedWhenReleased() {
        if let movie = movie {
            if let released = movie.released {
                let dateFormatter = DateFormatter()
                dateFormatter.dateFormat = "yyyy-MM-dd"
                guard let date = dateFormatter.date(from: released) else {
                    markMovieWatched(at: Date()) // does nothing if not a movie
                    return
                }
                markMovieWatched(at: date) // does nothing if not a movie
            } else {
                markMovieWatched(at: Date()) // does nothing if not a movie
            }
        }
        if let episode = episode {
            markEpisodeWatched(at: episode.firstAired ?? Date()) // does nothing if not an episode
        }
    }

    func markWatched() {
        markMovieWatched(at: Date()) // does nothing if not a movie
        markEpisodeWatched(at: Date()) // does nothing if not an episode
    }

    private func markEpisodeWatched(at date: Date?) {
        guard let episode = episode else {
            return
        }

        SwiftMessages.show(message: String(localized: "Adding to History..."), style: .loading)

        TraktAPIProvider.provider.request(TraktAPIService.addEpisodeToHistory(id: episode.identifiers.trakt!, watchedAt: date),
                                          callbackQueue: DispatchQueue.global(qos: .utility)) { result in
            switch result {
            case .success(let moyaResponse):
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()

                    print("Mark episode watched successful \(response)")

                    DispatchQueue.main.async {
                        onMarkWatchedTransmitter.broadcast(self)
                        SwiftMessages.show(message: String(localized: "✅ Added to watched history"))
                        self.donate(.markWatched)
                    }
                } catch {
                    DispatchQueue.main.async {
                        SwiftMessages.show(message: String(localized: "😓 An error occurred"), style: .error(error))
                    }
                }
            case .failure(let error):
                DispatchQueue.main.async {
                    SwiftMessages.show(message: String(localized: "😓 An error occurred"), style: .error(error))
                }
            }
        }
    }

    private func markMovieWatched(at date: Date?) {
        guard let movie = movie else {
            return
        }

        SwiftMessages.show(message: String(localized: "Adding to History..."), style: .loading)

        TraktAPIProvider.provider.request(TraktAPIService.addMovieToHistory(id: movie.identifiers.trakt!, watchedAt: date),
                                          callbackQueue: DispatchQueue.global(qos: .utility)) { result in
            switch result {
            case .success(let moyaResponse):
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()

                    print("Mark movie watched successful \(response)")

                    DispatchQueue.main.async {
                        onMarkWatchedTransmitter.broadcast(self)
                        SwiftMessages.show(message: String(localized: "✅ Added to watched history"))
                        self.donate(.markWatched)
                    }
                } catch {
                    DispatchQueue.main.async {
                        SwiftMessages.show(message: String(localized: "😓 An error occurred"), style: .error(error))
                    }
                }
            case .failure(let error):
                DispatchQueue.main.async {
                    SwiftMessages.show(message: String(localized: "😓 An error occurred"), style: .error(error))
                }
            }
        }
    }
}

extension MediaModel {
    private var watchlistItem: WatchlistedItem {
        if let movie = movie {
            return WatchlistedItem(movie: movie)
        }
        if let episode = episode {
            return WatchlistedItem(episode: episode)
        }
        if let season = season {
            return WatchlistedItem(season: season)
        }
        if let show = show {
            return WatchlistedItem(show: show)
        }

        fatalError()
    }

    func addToWatchlist() {
        SwiftMessages.show(message: String(localized: "Adding to Watchlist..."), style: .loading)

        TraktAPIProvider.provider.request(TraktAPIService.addToWatchlist(item: watchlistItem),
                                          callbackQueue: DispatchQueue.global(qos: .utility)) { /* [weak self] */ result in
//                                                    guard let self = self else { return }
            switch result {
            case .success(let moyaResponse):
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()

                    print("Add to watchlist successful \(response)")

                    DispatchQueue.main.async {
                        WatchlistManager.shared.refresh()
                        AppManager.shared.isUserInteractionEnabled = true
                        SwiftMessages.show(message: String(localized: "🕒 Added to Watchlist"))
                        self.donate(.addToWatchlist)
                    }

                } catch {
                    DispatchQueue.main.async {
                        AppManager.shared.isUserInteractionEnabled = true
                        SwiftMessages.show(message: String(localized: "😓 An error occurred"), style: .error(error))
                    }
                }
            case .failure(let error):
                DispatchQueue.main.async {
                    AppManager.shared.isUserInteractionEnabled = true
                    SwiftMessages.show(message: String(localized: "😓 An error occurred"), style: .error(error))
                }
            }
        }
    }

    func addToCollection() {
        guard !LibrarySyncLock.shared.refusesManualChange() else { return }
        if show?.airedEpisodes == 0 {
            SwiftMessages.show(message: String(localized: "🤨 No aired episode found"))
            return
        }

        SwiftMessages.show(message: String(localized: "Adding to Library..."), style: .loading)

        TraktAPIProvider.provider.request(TraktAPIService.addToCollection(item: watchlistItem),
                                          callbackQueue: DispatchQueue.global(qos: .utility)) { /* [weak self] */ result in
//                                                    guard let self = self else { return }
            switch result {
            case .success(let moyaResponse):
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()

                    print("Library successful \(response)")

                    DispatchQueue.main.async {
                        CollectionManager.shared.refresh()
                        AppManager.shared.isUserInteractionEnabled = true
                        SwiftMessages.show(message: String(localized: "📚 Added to Library"))
                    }

                } catch {
                    DispatchQueue.main.async {
                        AppManager.shared.isUserInteractionEnabled = true
                        SwiftMessages.show(message: String(localized: "😓 An error occurred"), style: .error(error))
                    }
                }
            case .failure(let error):
                DispatchQueue.main.async {
                    AppManager.shared.isUserInteractionEnabled = true
                    SwiftMessages.show(message: String(localized: "😓 An error occurred"), style: .error(error))
                }
            }
        }
    }

    func removeFromWatchlist() {
        SwiftMessages.show(message: String(localized: "Removing from Watchlist..."), style: .loading)

        TraktAPIProvider.provider.request(TraktAPIService.removeFromWatchlist(item: watchlistItem),
                                          callbackQueue: DispatchQueue.global(qos: .utility)) { /* [weak self] */ result in
            //                                                        guard let self = self else { return }
            switch result {
            case .success(let moyaResponse):
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()

                    print("Add to watchlist successful \(response)")

                    DispatchQueue.main.async {
                        WatchlistManager.shared.refresh()
                        AppManager.shared.isUserInteractionEnabled = true
                        SwiftMessages.show(message: String(localized: "🕒 Removed from Watchlist"))
                    }

                } catch {
                    DispatchQueue.main.async {
                        AppManager.shared.isUserInteractionEnabled = true
                        SwiftMessages.show(message: String(localized: " 😓 An error occurred"), style: .error(error))
                    }
                }
            case .failure(let error):
                DispatchQueue.main.async {
                    AppManager.shared.isUserInteractionEnabled = true
                    SwiftMessages.show(message: String(localized: " 😓 An error occurred"), style: .error(error))
                }
            }
        }
    }

    func addToRecommendations() {
        var item = watchlistItem

        if let show = show {
            item = show.mediaModel.watchlistItem
        }

        SwiftMessages.show(message: String(localized: "Adding to Favorites..."), style: .loading)

        TraktAPIProvider.provider.request(TraktAPIService.addToRecommendations(item: item),
                                          callbackQueue: DispatchQueue.global(qos: .utility)) { /* [weak self] */ result in
//                                                    guard let self = self else { return }
            switch result {
            case .success(let moyaResponse):
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()

                    print("Recommendation successful \(response)")

                    DispatchQueue.main.async {
                        UserFavoritesManager.shared.refresh()
                        AppManager.shared.isUserInteractionEnabled = true
                        SwiftMessages.show(message: String(localized: "⭐️ Added to Favorites"))
                    }

                } catch {
                    DispatchQueue.main.async {
                        AppManager.shared.isUserInteractionEnabled = true
                        SwiftMessages.show(message: String(localized: " 😓 An error occurred"), style: .error(error))
                    }
                }
            case .failure(let error):
                DispatchQueue.main.async {
                    AppManager.shared.isUserInteractionEnabled = true
                    SwiftMessages.show(message: String(localized: " 😓 An error occurred"), style: .error(error))
                }
            }
        }
    }

    func removeFromRecommendations() {
        SwiftMessages.show(message: String(localized: "Removing from Favorites..."), style: .loading)

        TraktAPIProvider.provider.request(TraktAPIService.removeFromRecommendations(item: watchlistItem),
                                          callbackQueue: DispatchQueue.global(qos: .utility)) { /* [weak self] */ result in
//                                                        guard let self = self else { return }
            switch result {
            case .success(let moyaResponse):
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()

                    print("Removed from recommendations successful \(response)")

                    DispatchQueue.main.async {
                        UserFavoritesManager.shared.refresh()
                        AppManager.shared.isUserInteractionEnabled = true
                        SwiftMessages.show(message: String(localized: "⭐️ Removed from Favorites"))
                    }

                } catch {
                    DispatchQueue.main.async {
                        AppManager.shared.isUserInteractionEnabled = true
                        SwiftMessages.show(message: String(localized: " 😓 An error occurred"), style: .error(error))
                    }
                }
            case .failure(let error):
                DispatchQueue.main.async {
                    AppManager.shared.isUserInteractionEnabled = true
                    SwiftMessages.show(message: String(localized: " 😓 An error occurred"), style: .error(error))
                }
            }
        }
    }

    func removeFromCollection() {
        guard !LibrarySyncLock.shared.refusesManualChange() else { return }
        SwiftMessages.show(message: String(localized: "Removing from Library..."), style: .loading)

        TraktAPIProvider.provider.request(TraktAPIService.removeFromCollection(item: watchlistItem),
                                          callbackQueue: DispatchQueue.global(qos: .utility)) { /* [weak self] */ result in
//                                                        guard let self = self else { return }
            switch result {
            case .success(let moyaResponse):
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()

                    print("Removed from Library successful \(response)")

                    DispatchQueue.main.async {
                        CollectionManager.shared.refresh()
                        AppManager.shared.isUserInteractionEnabled = true
                        SwiftMessages.show(message: String(localized: "📚 Removed from Library"))
                    }

                } catch {
                    DispatchQueue.main.async {
                        AppManager.shared.isUserInteractionEnabled = true
                        SwiftMessages.show(message: String(localized: " 😓 An error occurred"), style: .error(error))
                    }
                }
            case .failure(let error):
                DispatchQueue.main.async {
                    AppManager.shared.isUserInteractionEnabled = true
                    SwiftMessages.show(message: String(localized: " 😓 An error occurred"), style: .error(error))
                }
            }
        }
    }

    func add(to list: List) {
        if SessionManager.shared.isLoggedOut { return }

        if UserDefaults.standard.bool(forKey: "GeneralSettings.addtowatchlistautolistsync") {
            MediaModel.addShowsToWatchlistUndercover(medias: [self])
        }

        TraktAPIProvider.provider.request(.addToList(id: list.identifiers.trakt!,
                                                     item: watchlistItem), callbackQueue: DispatchQueue.global(qos: .utility)) { result in
            switch result {
            case .success(let moyaResponse):
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()

                    print("Add to list successful \(response)")

                    if response.statusCode == 201 {
                        DispatchQueue.main.async {
                            onListChangedTransmitter.broadcast([list])
                            AppManager.shared.isUserInteractionEnabled = true
                            SwiftMessages.show(message: String(localized: "✅ Added to list"))
                        }
                    }

                } catch {
                    DispatchQueue.main.async {
                        AppManager.shared.isUserInteractionEnabled = true
                        SwiftMessages.show(message: String(localized: "😓 Adding failed"), style: .error(error))
                    }
                }
            case .failure(let error):
                DispatchQueue.main.async {
                    AppManager.shared.isUserInteractionEnabled = true
                    SwiftMessages.show(message: String(localized: "😓 Adding failed"), style: .error(error))
                }
            }
        }
    }

    static func addShowsToWatchlistUndercover(medias: [MediaModel]) {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
            let dispatchGroup = DispatchGroup()
            for media in medias where media.showShow != nil {
                dispatchGroup.enter()
                TraktAPIProvider.noRatingProvider.request(.addToWatchlist(item: WatchlistedItem(show: media.showShow!)),
                                                          callbackQueue: DispatchQueue.global(qos: .utility)) { _ in
                    dispatchGroup.leave()
                }
            }
            dispatchGroup.wait()
            WatchlistManager.shared.refresh()
        }
    }

    static func removeShowFromToWatchListUndercover(media: MediaModel) {
        Task(priority: .utility) {
            try? await Task.sleep(nanoseconds: 2000000000) // 2 seconds

            if SessionManager.shared.isLoggedOut { return }

            var updatedLists = [List]()
            guard let listed = await media.fetchListed() else { return }
            await withDiscardingTaskGroup { group in
                for list in listed where list.user.isCurrentUser && EpisodeToWatchSettings.shared.lists.contains(list) {
                    group.addTask {
                        if let item = await media.removeFromListUndercover(list: list) {
                            updatedLists.append(item)
                        }
                    }
                }
            }
            if updatedLists.count > 0 {
                onListChangedTransmitter.broadcast(updatedLists)
            }
        }
    }

    static func removeMovieFromToWatchListUndercover(media: MediaModel) {
        Task(priority: .utility) {
            try? await Task.sleep(nanoseconds: 2000000000) // 2 seconds

            if SessionManager.shared.isLoggedOut { return }

            var updatedLists = [List]()
            guard let listed = await media.fetchListed() else { return }
            await withDiscardingTaskGroup { group in
                for list in listed where list.user.isCurrentUser && MovieToWatchSettings.shared.lists.contains(list) {
                    group.addTask {
                        if let item = await media.removeFromListUndercover(list: list) {
                            updatedLists.append(item)
                        }
                    }
                }
            }
            if updatedLists.count > 0 {
                onListChangedTransmitter.broadcast(updatedLists)
            }
        }
    }

    static func removeEpisodeFromAnyListUndercover(media: MediaModel) {
        Task(priority: .utility) {
            try? await Task.sleep(nanoseconds: 2000000000) // 2 seconds

            if SessionManager.shared.isLoggedOut { return }

            var updatedLists = [List]()
            guard let listed = await media.fetchListed() else { return }
            await withDiscardingTaskGroup { group in
                for list in listed {
                    group.addTask {
                        if let item = await media.removeFromListUndercover(list: list) {
                            updatedLists.append(item)
                        }
                    }
                }
            }
            if updatedLists.count > 0 {
                onListChangedTransmitter.broadcast(updatedLists)
            }
        }
    }

    private func removeFromListUndercover(list: List) async -> List? {
        return await withCheckedContinuation { continuation in
            var watchlistedItem: WatchlistedItem
            switch self {
            case .movie(let movie):
                watchlistedItem = WatchlistedItem(movie: movie)
            case .show(let show):
                watchlistedItem = WatchlistedItem(show: show)
            case .episode(let episode, _):
                watchlistedItem = WatchlistedItem(episode: episode)
            default:
                fatalError("Trying to remove something not supported.")
            }

            TraktAPIProvider.noRatingProvider.request(.removeFromList(slug: list.user.slug,
                                                                      id: list.identifiers.trakt!,
                                                                      item: watchlistedItem), callbackQueue: DispatchQueue.global(qos: .utility)) { result in
                switch result {
                case .success(let moyaResponse):
                    do {
                        let response = try moyaResponse.filterSuccessfulStatusCodes()

                        _ = try response.map(RemoveListItemsResponse.self,
                                             using: TraktAPIProvider.decoder)

                        if response.statusCode == 200 {
                            print("Removed \(watchlistedItem) from \(list)")
                            continuation.resume(returning: list)
                        } else {
                            print("Didn't remove \(watchlistedItem) from \(list)")
                            continuation.resume(returning: nil)
                        }
                    } catch {
                        print("List remove request JSON mapping failed! \(error)")
                        continuation.resume(returning: nil)
                    }
                case .failure(let error):
                    print("List remove request failure \(error)")
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    func fetchListed() async -> [List]? {
        let service: TraktAPIService = {
            switch self {
            case .movie(let movie):
                return .movieListed(id: movie.identifiers.trakt!)
            case .show(let show):
                return .showListed(id: show.identifiers.trakt!)
            case .episode(let episode, let show):
                return .episodeListed(id: show.identifiers.trakt!,
                                      season: episode.season,
                                      episode: episode.number)
            case .season(let season, let show):
                return .seasonListed(id: show.identifiers.trakt!,
                                     season: season.number)
            case .list:
                fatalError("List not handled for fetching listed")
            case .showProgress:
                fatalError("showProgress not handled for fetching listed")
            }
        }()

        return await withCheckedContinuation { continuation in
            TraktAPIProvider.noChacheProvider.request(service,
                                                      callbackQueue: DispatchQueue.global(qos: .utility)) { result in
                switch result {
                case .success(let moyaResponse):
                    do {
                        let response = try moyaResponse.filterSuccessfulStatusCodes()
                        let lists = try response.map([List].self, using: TraktAPIProvider.decoder)
                        continuation.resume(returning: lists)
                    } catch {
                        print("Listed request JSON mapping failed! \(error)")
                        continuation.resume(returning: nil)
                    }
                case .failure(let error):
                    print("Listed request failure \(error)")
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}

extension MediaModel {
    private func writeComment(media: MediaModel) {
        guard let composer = CommentComposerSession.makeViewController(media: media) else { return }
        UIApplication.shared.present(composer)
    }

    private func listManagement(media: MediaModel) {
        let listViewController = UIStoryboard(name: "Actions", bundle: nil).instantiateViewController(identifier: "Lists Action") as! ListActionViewController

        listViewController.media = media

        UIApplication.shared.present(listViewController)
    }

    func hide(from section: HiddenSection) {
        switch self {
        case .movie:
            hideMovie(from: section)
        case .show:
            hideShow(from: section)
        case .episode:
            hideShow(from: section)
        case .season:
            hideSeason(from: section)
        case .list:
            fatalError()
        case .showProgress:
            hideShow(from: section)
        }
    }

    func hideShow(from section: HiddenSection) {
        let traktId = show!.identifiers.trakt!
        let type = "Show"

        SwiftMessages.show(message: String(format: NSLocalizedString("Hiding %@...", comment: ""), "\(type)"), style: .loading)

        TraktAPIProvider.provider.request(TraktAPIService.hideShow(section: section,
                                                                   id: traktId),
                                          callbackQueue: DispatchQueue.global(qos: .utility)) { result in
            switch result {
            case .success(let moyaResponse):
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()

                    print("Hide \(type) successful \(response)")

                    DispatchQueue.main.async {
                        HiddenMediaManager.shared.refresh()
                        SwiftMessages.show(message: String(format: NSLocalizedString("🙈 %@ hidden", comment: ""), "\(type)"))
                    }

                } catch {
                    DispatchQueue.main.async {
                        SwiftMessages.show(message: String(localized: " 😓 An error occurred"), style: .error(error))
                    }
                }
            case .failure(let error):
                DispatchQueue.main.async {
                    SwiftMessages.show(message: String(localized: " 😓 An error occurred"), style: .error(error))
                }
            }
        }
    }

    func hideSeason(from section: HiddenSection) {
        let traktId = season!.identifiers.trakt!
        let type = "Season"

        SwiftMessages.show(message: String(format: NSLocalizedString("Hiding %@...", comment: ""), "\(type)"), style: .loading)

        TraktAPIProvider.provider.request(TraktAPIService.hideSeason(section: section,
                                                                     id: traktId),
                                          callbackQueue: DispatchQueue.global(qos: .utility)) { result in
            switch result {
            case .success(let moyaResponse):
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()

                    print("Hide \(type) successful \(response)")

                    DispatchQueue.main.async {
                        HiddenMediaManager.shared.refresh()
                        SwiftMessages.show(message: String(format: NSLocalizedString("🙈 %@ hidden", comment: ""), "\(type)"))
                    }

                } catch {
                    DispatchQueue.main.async {
                        SwiftMessages.show(message: String(localized: " 😓 An error occurred"), style: .error(error))
                    }
                }
            case .failure(let error):
                DispatchQueue.main.async {
                    SwiftMessages.show(message: String(localized: " 😓 An error occurred"), style: .error(error))
                }
            }
        }
    }

    func hideMovie(from section: HiddenSection) {
        let traktId = movie!.identifiers.trakt!
        let type = "Movie"

        SwiftMessages.show(message: String(format: NSLocalizedString("Hiding %@...", comment: ""), "\(type)"), style: .loading)

        TraktAPIProvider.provider.request(TraktAPIService.hideMovie(section: section,
                                                                    id: traktId),
                                          callbackQueue: DispatchQueue.global(qos: .utility)) { result in
            switch result {
            case .success(let moyaResponse):
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()

                    print("Hide \(type) successful \(response)")

                    DispatchQueue.main.async {
                        HiddenMediaManager.shared.refresh()
                        SwiftMessages.show(message: String(format: NSLocalizedString("🙈 %@ hidden", comment: ""), "\(type)"))
                    }

                } catch {
                    DispatchQueue.main.async {
                        SwiftMessages.show(message: String(localized: " 😓 An error occurred"), style: .error(error))
                    }
                }
            case .failure(let error):
                DispatchQueue.main.async {
                    SwiftMessages.show(message: String(localized: " 😓 An error occurred"), style: .error(error))
                }
            }
        }
    }

    func unhideShow() {
        SwiftMessages.show(message: String(localized: "Unhiding Show..."), style: .loading)

        TraktAPIProvider.provider.request(TraktAPIService.unhideShow(section: .progressWatched, id: show!.identifiers.trakt!),
                                          callbackQueue: DispatchQueue.global(qos: .utility)) { result in
            switch result {
            case .success(let moyaResponse):
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()

                    print("Unhide Show successful \(response)")

                    DispatchQueue.main.async {
                        HiddenMediaManager.shared.refresh()
                        SwiftMessages.show(message: String(localized: "🐵 Show unhidden"))
                    }

                } catch {
                    DispatchQueue.main.async {
                        SwiftMessages.show(message: String(localized: " 😓 An error occurred"), style: .error(error))
                    }
                }
            case .failure(let error):
                DispatchQueue.main.async {
                    SwiftMessages.show(message: String(localized: " 😓 An error occurred"), style: .error(error))
                }
            }
        }
    }

    func unhideSeason() {
        SwiftMessages.show(message: String(localized: "Unhiding Season..."), style: .loading)

        TraktAPIProvider.provider.request(TraktAPIService.unhideSeason(section: .progressWatched, id: season!.identifiers.trakt!),
                                          callbackQueue: DispatchQueue.global(qos: .utility)) { result in
            switch result {
            case .success(let moyaResponse):
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()

                    print("Unhide Season successful \(response)")

                    DispatchQueue.main.async {
                        HiddenMediaManager.shared.refresh()
                        AppManager.shared.isUserInteractionEnabled = true
                        SwiftMessages.show(message: String(localized: "🐵 Season unhidden"))
                    }

                } catch {
                    DispatchQueue.main.async {
                        AppManager.shared.isUserInteractionEnabled = true
                        SwiftMessages.show(message: String(localized: " 😓 An error occurred"), style: .error(error))
                    }
                }
            case .failure(let error):
                DispatchQueue.main.async {
                    AppManager.shared.isUserInteractionEnabled = true
                    SwiftMessages.show(message: String(localized: " 😓 An error occurred"), style: .error(error))
                }
            }
        }
    }

    private func presentNextEpisode(media: MediaModel) {
        let nextEpisodeToWatchNavigationController = UIStoryboard(name: "Actions", bundle: nil).instantiateViewController(identifier: "next episode") as! UINavigationController

        if let nextEpisodeViewController = nextEpisodeToWatchNavigationController.topViewController as? MediaShowNextLoadingViewController {
            nextEpisodeViewController.media = media
        }

        UIApplication.shared.present(nextEpisodeToWatchNavigationController)
    }

    var rateMenu: UIMenu {
        let ratings = [
            "❌ " + String(localized: "0 - Remove Rating"),
            "😴 " + String(localized: "1 - I fell asleep"),
            "😩 " + String(localized: "2 - Terrible"),
            "👎 " + String(localized: "3 - Bad"),
            "🙁 " + String(localized: "4 - Poor"),
            "😐 " + String(localized: "5 - Meh"),
            "😌 " + String(localized: "6 - Fair"),
            "👍 " + String(localized: "7 - Good"),
            "👏 " + String(localized: "8 - Great"),
            "👌 " + String(localized: "9 - Superb"),
            "💯 " + String(localized: "10 - Masterpiece")
        ]
        var rateActions = [UIAction]()
        if userRating == nil {
            for index in 1...10 {
                let rateAction = UIAction(title: ratings[index]) { _ in
                    rate(rating: index) { error in
                        if error == nil {
                            SwiftMessages.show(message: String(localized: "🌟 Rating sent"))
                            switch index {
                            case 1:
                                AppManager.shared.emitEmoji(emoji: "😴")
                            case 2:
                                AppManager.shared.emitEmoji(emoji: "😩")
                            case 3:
                                AppManager.shared.emitEmoji(emoji: "👎")
                            case 4:
                                AppManager.shared.emitEmoji(emoji: "🙁")
                            case 5:
                                AppManager.shared.emitEmoji(emoji: "😐")
                            case 6:
                                AppManager.shared.emitEmoji(emoji: "😌")
                            case 7:
                                AppManager.shared.emitEmoji(emoji: "👍")
                            case 8:
                                AppManager.shared.emitEmoji(emoji: "👏")
                            case 9:
                                AppManager.shared.emitEmoji(emoji: "👌")
                            case 10:
                                AppManager.shared.emitEmoji(emoji: "💯")
                            default:
                                fatalError()
                            }
                            AppManager.shared.isUserInteractionEnabled = true
                        } else {
                            SwiftMessages.show(message: String(localized: "😓 Rating failed"), style: .error(error!))
                            AppManager.shared.isUserInteractionEnabled = true
                        }
                    }
                }
                rateActions.append(rateAction)
            }
        } else {
            for index in 0...10 {
                let rateAction = UIAction(title: ratings[index], state: userRating == index ? .on : .off) { _ in
                    rate(rating: index) { error in
                        if index == 0 {
                            if error == nil {
                                SwiftMessages.show(message: String(localized: "🌟 Rating removed"))
                                AppManager.shared.isUserInteractionEnabled = true
                            } else {
                                SwiftMessages.show(message: String(localized: "😓 Rating removal failed"), style: .error(error!))
                                AppManager.shared.isUserInteractionEnabled = true
                            }
                        } else {
                            if error == nil {
                                SwiftMessages.show(message: String(localized: "🌟 Rating sent"))
                                switch index {
                                case 1:
                                    AppManager.shared.emitEmoji(emoji: "😴")
                                case 2:
                                    AppManager.shared.emitEmoji(emoji: "😩")
                                case 3:
                                    AppManager.shared.emitEmoji(emoji: "👎")
                                case 4:
                                    AppManager.shared.emitEmoji(emoji: "🙁")
                                case 5:
                                    AppManager.shared.emitEmoji(emoji: "😐")
                                case 6:
                                    AppManager.shared.emitEmoji(emoji: "😌")
                                case 7:
                                    AppManager.shared.emitEmoji(emoji: "👍")
                                case 8:
                                    AppManager.shared.emitEmoji(emoji: "👏")
                                case 9:
                                    AppManager.shared.emitEmoji(emoji: "👌")
                                case 10:
                                    AppManager.shared.emitEmoji(emoji: "💯")
                                default:
                                    fatalError()
                                }
                                AppManager.shared.isUserInteractionEnabled = true
                            } else {
                                SwiftMessages.show(message: String(localized: "😓 Rating failed"), style: .error(error!))
                                AppManager.shared.isUserInteractionEnabled = true
                            }
                        }
                    }
                }
                rateActions.append(rateAction)
            }
        }
        switch self {
        case .movie:
            return UIMenu(title: userRating != nil ? String(localized: "Edit Rating") : String(localized: "Rate"),
                          image: UIImage(systemName: "heart"),
                          children: rateActions)
        case .show:
            return UIMenu(title: userRating != nil ? String(localized: "Edit Show Rating") : String(localized: "Rate Show"),
                          image: UIImage(systemName: "heart"),
                          children: rateActions)
        case .episode:
            return UIMenu(title: userRating != nil ? String(localized: "Edit Episode Rating") : String(localized: "Rate Episode"),
                          image: UIImage(systemName: "heart"),
                          children: rateActions)
        case .season:
            return UIMenu(title: userRating != nil ? String(localized: "Edit Season Rating") : String(localized: "Rate Season"),
                          image: UIImage(systemName: "heart"),
                          children: rateActions)
        case .list:
            fatalError()
        case .showProgress:
            fatalError()
        }
    }

    func stopRewatchingShow() {
        if !PurchaseManager.shared.purchased {
            UIApplication.shared.switchToPurchase(for: .rewatching)
            return
        }

        guard let show = show else { return }

        SwiftMessages.show(message: String(localized: "Stopping Rewatch..."), style: .loading)

        TraktAPIProvider.provider.request(TraktAPIService.undoResetProgress(id: show.identifiers.trakt!),
                                          callbackQueue: DispatchQueue.global(qos: .utility)) { result in
            switch result {
            case .success(let moyaResponse):
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()

                    print("Undo Reset show successful \(response)")

                    DispatchQueue.main.async {
                        SwiftMessages.show(message: String(localized: "⏪ Rewatching stopped"), style: .content)
                        onRewatchingChangedTransmitter.broadcast(show)
                    }

                } catch {
                    DispatchQueue.main.async {
                        SwiftMessages.show(message: String(localized: "😓 An error occurred"), style: .error(error))
                    }
                }
            case .failure(let error):
                DispatchQueue.main.async {
                    SwiftMessages.show(message: String(localized: "😓 An error occurred"), style: .error(error))
                }
            }
        }
    }

    func startRewatchingShow() {
        if !PurchaseManager.shared.purchased {
            UIApplication.shared.switchToPurchase(for: .rewatching)
            return
        }

        guard let show = show else { return }

        SwiftMessages.show(message: String(localized: "Starting Rewatch..."), style: .loading)

        TraktAPIProvider.provider.request(TraktAPIService.resetProgress(id: show.identifiers.trakt!),
                                          callbackQueue: DispatchQueue.global(qos: .utility)) { result in
            switch result {
            case .success(let moyaResponse):
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()

                    print("Reset show successful \(response)")

                    DispatchQueue.main.async {
                        SwiftMessages.show(message: String(localized: "⏪ Rewatching started"))
                        onRewatchingChangedTransmitter.broadcast(show)
                    }

                } catch {
                    DispatchQueue.main.async {
                        SwiftMessages.show(message: String(localized: "😓 An error occurred"), style: .error(error))
                    }
                }
            case .failure(let error):
                DispatchQueue.main.async {
                    SwiftMessages.show(message: String(localized: "😓 An error occurred"), style: .error(error))
                }
            }
        }
    }
}

extension MediaModel {
    /// Fetch and return Sentiments analysis
    func fetchSentiments() async -> CommentsSentiments? {
        var service: TraktAPIService?
        switch self {
        case .movie(let movie):
            service = .movieSentiments(id: movie.identifiers.traktIdOrSlug)
        case .show(let show):
            service = .showSentiments(id: show.identifiers.traktIdOrSlug)
        case .episode(let episode, _):
            service = .episodeSentiments(id: episode.identifiers.trakt!)
        case .season:
            return nil
        // service = .seasonSentiments(id: show.identifiers.traktIdOrSlug,
        //                            season: season.number)
        case .list:
            fatalError("Case not handled, provide a plain movie, episode, season or show")
        case .showProgress:
            fatalError("Case not handled, provide a plain movie, episode, season or show")
        }
        guard let service = service else { return nil }

        return await withCheckedContinuation { continuation in
            TraktAPIProvider.provider.request(service, callbackQueue: .global(qos: .utility)) { result in
                switch result {
                case .success(let moyaResponse):
                    do {
                        let response = try moyaResponse.filterSuccessfulStatusCodes()

                        let sentiments = try response.map(CommentsSentiments.self, using: TraktAPIProvider.decoder)
                        DispatchQueue.main.async {
                            continuation.resume(returning: sentiments)
                        }
                    } catch {
                        print("😓 Error Sentiment \(error)")
                        DispatchQueue.main.async {
                            continuation.resume(returning: nil)
                        }
                    }
                case .failure(let error):
                    print("😓 Error Sentiment \(error)")
                    DispatchQueue.main.async {
                        continuation.resume(returning: nil)
                    }
                }
            }
        }
    }
}

// MARK: - Drag and drop

protocol MediaDragSource: AnyObject {
    var dragMedia: MediaModel? { get }
    var dragPreviewView: UIView? { get }
}

extension UIDragItem {
    private static let mediaTypeIdentifier = "tv.trakt.rippple.dragged-media"
    private static let dragPreviewMaximumDimension: CGFloat = 150
    private static let dragPreviewCornerRadius = ViewRadius.large.rawValue

    static func mediaItems(from source: MediaDragSource?) -> [UIDragItem] {
        guard let source = source, let media = source.dragMedia else { return [] }
        if case .list = media { return [] }
        guard let url = media.traktWebsiteMediaLink else { return [] }

        let item = UIDragItem(itemProvider: NSItemProvider(object: url as NSURL))
        item.registerMedia(media, previewView: source.dragPreviewView)
        return [item]
    }

    private func registerMedia(_ media: MediaModel, previewView: UIView?) {
        let transferableMedia: MediaModel
        switch media {
        case .showProgress(let show, _): transferableMedia = .show(show)
        case .list: return
        default: transferableMedia = media
        }
        localObject = media
        setDragPreview(from: previewView)
        itemProvider.registerDataRepresentation(forTypeIdentifier: UIDragItem.mediaTypeIdentifier, visibility: .all) { completion in
            do {
                try completion(JSONEncoder().encode(transferableMedia), nil)
            } catch {
                completion(nil, error)
            }
            return nil
        }
    }

    static func dragPreviewParameters(from view: UIView?, in container: UIView) -> UIDragPreviewParameters? {
        guard let view = view, !view.bounds.isEmpty else { return nil }
        let scale = max(view.bounds.width, view.bounds.height) / UIDragItem.dragPreviewMaximumDimension
        let parameters = UIDragPreviewParameters()
        parameters.backgroundColor = .clear
        parameters.visiblePath = UIBezierPath(roundedRect: view.convert(view.bounds, to: container),
                                              cornerRadius: UIDragItem.dragPreviewCornerRadius * scale)
        return parameters
    }

    func setDragPreview(from view: UIView?) {
        guard let view = view as? UIImageView else { return }
        // A living poster shows over an image view that has no image, or over the button whose image view this is:
        // the preview is what it shows.
        let hostedViews = view.subviews + (view.superview?.subviews ?? [])
        let livingPosterView = view.image == nil ? hostedViews.first { $0 is LivingPosterPreviewView && $0.isHidden == false } : nil
        guard let sourceSize = view.image?.size ?? livingPosterView?.bounds.size, sourceSize.width > 0, sourceSize.height > 0 else { return }
        let scale = UIDragItem.dragPreviewMaximumDimension / max(sourceSize.width, sourceSize.height)
        let size = CGSize(width: sourceSize.width * scale, height: sourceSize.height * scale)
        let bounds = CGRect(origin: .zero, size: size)
        let path = UIBezierPath(roundedRect: bounds, cornerRadius: UIDragItem.dragPreviewCornerRadius)
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        format.scale = view.traitCollection.displayScale
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            path.addClip()
            view.image?.draw(in: bounds)
            livingPosterView?.drawHierarchy(in: bounds, afterScreenUpdates: false)
        }
        let parameters = UIDragPreviewParameters()
        parameters.backgroundColor = .clear
        parameters.visiblePath = path
        previewProvider = {
            UIDragPreview(view: UIImageView(image: image), parameters: parameters)
        }
        #if targetEnvironment(macCatalyst)
        if let data = image.pngData() {
            itemProvider.previewImageHandler = { completion, _, _ in
                completion?(data as NSData, nil)
            }
        }
        #endif
    }

    var hasMedia: Bool {
        return localObject is MediaModel || itemProvider.hasItemConformingToTypeIdentifier(UIDragItem.mediaTypeIdentifier)
    }

    @MainActor
    static func loadMedia(from items: [UIDragItem], completion: @escaping (Result<[MediaModel], Error>) -> Void) {
        let group = DispatchGroup()
        var results = [Result<MediaModel, Error>?](repeating: nil, count: items.count)

        // Start every provider request before the drop delegate callback returns.
        for (index, item) in items.enumerated() {
            if let media = item.localObject as? MediaModel {
                results[index] = .success(media)
                continue
            }
            group.enter()
            item.itemProvider.loadDataRepresentation(forTypeIdentifier: UIDragItem.mediaTypeIdentifier) { data, error in
                let result = Result<MediaModel, Error> {
                    guard let data = data else {
                        throw error ?? MediaModel.MediaModelError.decodingError
                    }
                    return try JSONDecoder().decode(MediaModel.self, from: data)
                }
                DispatchQueue.main.async {
                    results[index] = result
                    group.leave()
                }
            }
        }
        group.notify(queue: .main) {
            completion(Result {
                var models = [MediaModel]()
                for result in results {
                    guard let result = result else { throw MediaModel.MediaModelError.decodingError }
                    let media = try result.get()
                    if case .list = media { throw MediaModel.MediaModelError.decodingError }
                    if !models.contains(media) {
                        models.append(media)
                    }
                }
                return models
            })
        }
    }
}

// MARK: - Finale flag

extension NSAttributedString {
    static func finaleFlag(font: UIFont, color: UIColor) -> NSAttributedString? {
        let configuration = UIImage.SymbolConfiguration(font: font.withSize(font.pointSize * 0.8))
        guard let symbol = UIImage(systemName: "flag.fill", withConfiguration: configuration) else { return nil }

        let image = symbol.withTintColor(color, renderingMode: .alwaysOriginal)
        image.accessibilityLabel = String(localized: "Finale")
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = CGRect(x: 0,
                                   y: (font.capHeight - symbol.size.height) / 2,
                                   width: symbol.size.width,
                                   height: symbol.size.height)
        return NSAttributedString(attachment: attachment)
    }
}

extension Episode {
    /// `text` with a flag before this episode's number when it is a finale, or nil otherwise.
    func finaleFlagged(_ text: String, font: UIFont, color: UIColor) -> (text: NSAttributedString, flagLength: Int, location: Int)? {
        guard isBingeableFinale, let flag = NSAttributedString.finaleFlag(font: font, color: color) else { return nil }

        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let numberRange = (text as NSString).range(of: localizedEpisodeNumber)
        let location = numberRange.location == NSNotFound ? 0 : numberRange.location

        let prefix = NSMutableAttributedString(attributedString: flag)
        prefix.append(NSAttributedString(string: " ", attributes: attributes))

        let value = NSMutableAttributedString(string: text, attributes: attributes)
        value.insert(prefix, at: location)
        return (value, prefix.length, location)
    }

    /// `attributedText` with a flag before this episode's number when it is a finale, styled like that number.
    func finaleFlagged(_ attributedText: NSAttributedString, fallbackColor: UIColor) -> NSAttributedString {
        guard isBingeableFinale else { return attributedText }
        let location = (attributedText.string as NSString).range(of: localizedEpisodeNumber).location
        guard location != NSNotFound,
              let font = attributedText.attribute(.font, at: location, effectiveRange: nil) as? UIFont else { return attributedText }

        let color = attributedText.attribute(.foregroundColor, at: location, effectiveRange: nil) as? UIColor ?? fallbackColor
        guard let flag = NSAttributedString.finaleFlag(font: font, color: color) else { return attributedText }

        let prefix = NSMutableAttributedString(attributedString: flag)
        prefix.append(NSAttributedString(string: " ", attributes: attributedText.attributes(at: location, effectiveRange: nil)))
        let value = NSMutableAttributedString(attributedString: attributedText)
        value.insert(prefix, at: location)
        return value
    }
}

extension UILabel {
    func setText(_ text: String, flaggingFinaleOf episode: Episode) {
        if let label = self as? RedactableLabel {
            label.setText(text, flaggingFinaleOf: episode, redacting: nil)
            return
        }
        guard let flagged = episode.finaleFlagged(text, font: font, color: textColor) else {
            self.text = text
            return
        }
        attributedText = flagged.text
    }
}

extension RedactableLabel {
    func setText(_ text: String, flaggingFinaleOf episode: Episode, redacting range: NSRange?) {
        guard let flagged = episode.finaleFlagged(text, font: font, color: textColor) else {
            setText(text, redacting: range)
            return
        }
        let shiftedRange = range.map { range in
            guard range.location != NSNotFound, range.length > 0 else {
                return NSRange(location: 0, length: 0)
            }
            return range.location >= flagged.location
                ? NSRange(location: range.location + flagged.flagLength, length: range.length)
                : range
        }
        setAttributedText(flagged.text, redacting: shiftedRange)
    }
}
