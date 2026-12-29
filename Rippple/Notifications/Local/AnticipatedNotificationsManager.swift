//
//  AnticipatedNotificationsManager.swift
//  Rippple
//
//  Created by Kevin Cador on 17/04/2023.
//  Copyright © Trakt. All rights reserved.
//

import Foundation
import Receiver
import UserNotifications

final class AnticipatedNotificationsManager {
    static let shared = AnticipatedNotificationsManager()

    // Settings

    var anticipatedShows: Bool {
        didSet {
            UserDefaults.standard.set(anticipatedShows, forKey: "AnticipatedNotificationsManager.anticipatedShows")
            UserDefaults.standard.synchronize()
        }
    }

    var anticipatedMovies: Bool {
        didSet {
            UserDefaults.standard.set(anticipatedMovies, forKey: "AnticipatedNotificationsManager.anticipatedMovies")
            UserDefaults.standard.synchronize()
        }
    }

    // ----

    private let disposeBag = DisposeBag()

    private init() {
        anticipatedShows = UserDefaults.standard.bool(forKey: "AnticipatedNotificationsManager.anticipatedShows")
        anticipatedMovies = UserDefaults.standard.bool(forKey: "AnticipatedNotificationsManager.anticipatedMovies")
    }

    fileprivate let uuidPrefixForShows = "anticipatedShow"
    fileprivate let uuidPrefixForMovies = "anticipatedMovie"
    private let logNameForShows = "Anticipated Shows"
    private let logNameForMovies = "Anticipated Movies"

    func setup() {
        fetchAndBuildAnticipated()

        NotificationCenter.default.addObserver(self,
                                               selector: #selector(dayChanged),
                                               name: .NSCalendarDayChanged,
                                               object: nil)

        onNotificationsSettingsChangedReceiver.listen { [weak self] _ in
            guard let self = self else { return }
            self.fetchAndBuildAnticipated()
        }.disposed(by: disposeBag)
    }

    @objc func dayChanged(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.fetchAndBuildAnticipated()
        }
    }

    @MainActor
    func rebuildForBackgroundRefresh() async {
        await fetchAndBuildAnticipated().value
    }

    private var rebuildNotificationsTask: Task<Void, Never>?

    @discardableResult
    private func fetchAndBuildAnticipated() -> Task<Void, Never> {
        // One rebuild at a time: an older one finishing last would remove what a newer one added.
        let previousTask = rebuildNotificationsTask
        let task = Task { [weak self] in
            await previousTask?.value
            guard let self = self else { return }
            await self.rebuildNotifications()
        }
        rebuildNotificationsTask = task
        return task
    }

    private func rebuildNotifications() async {
        do {
            let anticipatedMovies = anticipatedMovies ? try await fetchAnticipatedMovies() : [MediaItem]()
            await rebuildMovieNotifications(with: anticipatedMovies)
        } catch {
            print("\(error)")
            NotificationRebuildLog.shared.record(NotificationRebuildRun(scheduler: logNameForMovies, note: "The anticipated movies could not be loaded"))
        }
        do {
            let anticipatedShows = anticipatedShows ? try await fetchAnticipatedShows() : [MediaItem]()
            let premiere = try await fetchPremiereCalendar(date: .now, days: LocalNotificationSchedule.lookaheadDays + 1)

            var anticipatedShowsWithPremiereDate = [MediaItem]()
            for p in premiere {
                guard let anticipated = anticipatedShows.first(where: { $0.show == p.show })?.show else { continue }
                let anticipatedShowWithPremiereDate = MediaItem(movie: nil,
                                                                show: Show(officialTitle: anticipated.officialTitle,
                                                                           originalTitle: anticipated.originalTitle,
                                                                           releaseYear: anticipated.releaseYear,
                                                                           identifiers: anticipated.identifiers,
                                                                           commentCount: anticipated.commentCount,
                                                                           airedEpisodes: anticipated.airedEpisodes,
                                                                           tagline: anticipated.tagline,
                                                                           overview: anticipated.overview,
                                                                           runtime: anticipated.runtime,
                                                                           certification: anticipated.certification,
                                                                           genres: anticipated.genres,
                                                                           firstAired: p.firstAired,
                                                                           country: anticipated.country,
                                                                           network: anticipated.network,
                                                                           status: anticipated.status,
                                                                           airs: anticipated.airs,
                                                                           rating: anticipated.rating,
                                                                           votes: anticipated.votes,
                                                                           homepage: anticipated.homepage,
                                                                           trailer: anticipated.trailer,
                                                                           language: anticipated.language),
                                                                episode: nil,
                                                                season: nil,
                                                                list: nil,
                                                                watchers: nil,
                                                                listedAt: nil,
                                                                collectedAt: nil,
                                                                lastCollectedAt: nil,
                                                                hiddenAt: nil,
                                                                notes: nil)
                anticipatedShowsWithPremiereDate.append(anticipatedShowWithPremiereDate)
            }

            await rebuildShowNotifications(with: anticipatedShowsWithPremiereDate)
        } catch {
            print("\(error)")
            NotificationRebuildLog.shared.record(NotificationRebuildRun(scheduler: logNameForShows, note: "The anticipated shows could not be loaded"))
        }
    }

    private func fetchAnticipatedMovies() async throws -> [MediaItem] {
        return try await withCheckedThrowingContinuation { continuation in
            TraktAPIProvider.provider.request(.anticipatedMovies(filters: [String: String](), extended: .full, pageInfo: PageInfo.firstPage(with: 20)), callbackQueue: DispatchQueue.global(qos: .utility)) { result in
                switch result {
                case .success(let moyaResponse):
                    do {
                        let response = try moyaResponse.filterSuccessfulStatusCodes()

                        let movies = try response.map([MediaItem].self, using: TraktAPIProvider.decoder)
                        continuation.resume(returning: movies)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                case .failure(let error):
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func fetchAnticipatedShows() async throws -> [MediaItem] {
        return try await withCheckedThrowingContinuation { continuation in
            TraktAPIProvider.provider.request(.anticipatedShows(filters: [String: String](), extended: .full, pageInfo: PageInfo.firstPage(with: 20)), callbackQueue: DispatchQueue.global(qos: .utility)) { result in
                switch result {
                case .success(let moyaResponse):
                    do {
                        let response = try moyaResponse.filterSuccessfulStatusCodes()

                        let movies = try response.map([MediaItem].self, using: TraktAPIProvider.decoder)
                        continuation.resume(returning: movies)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                case .failure(let error):
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func fetchPremiereCalendar(date: Date, days: Int) async throws -> [ShowEpisodeCalendarItem] {
        return try await withCheckedThrowingContinuation { continuation in
            TraktAPIProvider.provider.request(.premiereCalendar(startDate: date, days: days), callbackQueue: DispatchQueue.global(qos: .utility)) { result in
                switch result {
                case .success(let moyaResponse):
                    do {
                        let response = try moyaResponse.filterSuccessfulStatusCodes()
                        let showEpisodeCalendarItems = try response.map([ShowEpisodeCalendarItem].self, using: TraktAPIProvider.decoder)
                        continuation.resume(returning: showEpisodeCalendarItems)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                case .failure(let error):
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func rebuildMovieNotifications(with mediaItems: [MediaItem]) async {
        var run = NotificationRebuildRun(scheduler: logNameForMovies)
        var requests = [UNNotificationRequest]()

        for mediaItem in mediaItems {
            guard let movie = mediaItem.movie else { continue }
            if let request = scheduleNotification(for: mediaItem,
                                                  with: "",
                                                  subtitle: "") {
                requests.append(request)
            } else {
                run.log(.skipped, movie.title, "No release date, or already released")
            }
        }

        guard await UNUserNotificationCenter.current().replacePendingNotifications(withIdentifierPrefix: uuidPrefixForMovies,
                                                                                   with: requests,
                                                                                   incompleteInputsReason: nil,
                                                                                   run: &run) != nil else { return }
        NotificationRebuildLog.shared.record(run)
    }

    private func rebuildShowNotifications(with mediaItems: [MediaItem]) async {
        var run = NotificationRebuildRun(scheduler: logNameForShows)
        var requests = [UNNotificationRequest]()

        for mediaItem in mediaItems {
            guard let show = mediaItem.show else { continue }
            if let request = scheduleNotification(for: mediaItem,
                                                  with: "",
                                                  subtitle: "") {
                requests.append(request)
            } else {
                run.log(.skipped, show.title, "Already premiered")
            }
        }

        guard await UNUserNotificationCenter.current().replacePendingNotifications(withIdentifierPrefix: uuidPrefixForShows,
                                                                                   with: requests,
                                                                                   incompleteInputsReason: nil,
                                                                                   run: &run) != nil else { return }
        NotificationRebuildLog.shared.record(run)
    }

    private func scheduleNotification(for mediaItem: MediaItem, with title: String, subtitle: String) -> UNNotificationRequest? {
        let content = UNMutableNotificationContent()
        content.title = title
        content.subtitle = subtitle

        if let movie = mediaItem.movie {
            content.title = String(localized: "👀 Anticipated Movie")
            if let country = movie.country {
                let localizedCountry = Locale(identifier: "en_US").localizedCountry(for: country)
                content.body = String(format: NSLocalizedString("%@ is released today in %@.", comment: ""), "\(movie.title)", "\(localizedCountry)")
            } else {
                content.body = String(format: NSLocalizedString("%@ is released today.", comment: ""), "\(movie.title)")
            }
            content.threadIdentifier = "\(movie.identifiers.trakt!)"
            content.userInfo = ["link": "ripl://movies/\(movie.identifiers.trakt!)"]

            guard let date = releaseDate(for: movie) else { return nil }

            let triggerDate = Calendar.current.date(bySettingHour: 9,
                                                    minute: 0,
                                                    second: 0,
                                                    of: date)!
            if triggerDate <= .now { return nil }

            let components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second],
                                                             from: triggerDate)

            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            let uuidString = identifier(for: mediaItem)
            return UNNotificationRequest(identifier: uuidString,
                                         content: content,
                                         trigger: trigger)
        } else if let show = mediaItem.show {
            guard let triggerDate = show.firstAired else { return nil }
            if triggerDate <= .now { return nil }

            content.title = String(localized: "👀 Anticipated Show")
            if let network = show.network {
                content.body = String(format: NSLocalizedString("%@ is released on %@", comment: ""), "\(show.title)", "\(network)")
            } else {
                content.body = String(format: NSLocalizedString("%@ is released", comment: ""), "\(show.title)")
            }
            content.threadIdentifier = "\(show.identifiers.trakt!)"
            content.userInfo = ["link": "ripl://shows/\(show.identifiers.trakt!)"]

            let components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second],
                                                             from: triggerDate)

            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)

            let uuidString = identifier(for: mediaItem)
            return UNNotificationRequest(identifier: uuidString,
                                         content: content,
                                         trigger: trigger)
        } else {
            return nil
        }
    }

    private func identifier(for mediaItem: MediaItem) -> String {
        if mediaItem.movie != nil {
            return uuidPrefixForMovies + "\(mediaItem.movie!.identifiers.trakt!)"
        } else {
            return uuidPrefixForShows + "\(mediaItem.show!.identifiers.trakt!)"
        }
    }

    private func releaseDate(for movie: Movie) -> Date? {
        guard let released = movie.released else { return nil }

        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US")
        dateFormatter.dateFormat = "yyyy-MM-dd"
        return dateFormatter.date(from: released)
    }
}

extension UNNotificationRequest {
    var isAnticipatedMovie: Bool {
        return identifier.hasPrefix(AnticipatedNotificationsManager.shared.uuidPrefixForMovies)
    }

    var isAnticipatedShow: Bool {
        return identifier.hasPrefix(AnticipatedNotificationsManager.shared.uuidPrefixForShows)
    }
}
