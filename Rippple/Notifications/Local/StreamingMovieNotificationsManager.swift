//
//  StreamingMovieNotificationsManager.swift
//  Rippple
//
//  Created by Kevin Cador on 21/06/2026.
//  Copyright © Trakt. All rights reserved.
//

import Foundation
import Receiver
import UserNotifications

let (onStreamingMoviesNotificationsChangedTransmitter, onStreamingMoviesNotificationsChangedReceiver) = Receiver<[UNNotificationRequest]>.make(with: .warm(upTo: 1))

final class StreamingMovieNotificationsManager {
    static let shared = StreamingMovieNotificationsManager()

    private let disposeBag = DisposeBag()

    // Settings

    var watchlistMovieRelease: Bool {
        didSet {
            UserDefaults.standard.set(watchlistMovieRelease, forKey: "StreamingMovieNotificationsManager.watchlistMovieRelease")
            UserDefaults.standard.synchronize()
        }
    }

    var toWatchMovieRelease: Bool {
        didSet {
            UserDefaults.standard.set(toWatchMovieRelease, forKey: "StreamingMovieNotificationsManager.toWatchMovieRelease")
            UserDefaults.standard.synchronize()
        }
    }

    // ----

    private init() {
        watchlistMovieRelease = UserDefaults.standard.bool(forKey: "StreamingMovieNotificationsManager.watchlistMovieRelease")
        toWatchMovieRelease = UserDefaults.standard.bool(forKey: "StreamingMovieNotificationsManager.toWatchMovieRelease")
        debouncedRebuildNotifications = Debouncer(delay: 2.0) { [weak self] in
            guard let self = self else { return }
            self.enqueueRebuildNotifications()
        }
    }

    fileprivate let uuidPrefix = "streamingMovieRelease"
    private let logName = "Streaming"

    private var debouncedRebuildNotifications: Debouncer!

    private var movieCalendarItems: [MovieCalendarItem]?
    private var rebuildNotificationsTask: Task<Void, Never>?

    @discardableResult
    private func enqueueRebuildNotifications() -> Task<Void, Never> {
        // One rebuild at a time: an older one finishing last would remove what a newer one added.
        let previousTask = rebuildNotificationsTask
        let task = Task { @MainActor [weak self] in
            await previousTask?.value
            guard let self = self else { return }
            await self.rebuildNotifications()
        }
        rebuildNotificationsTask = task
        return task
    }

    @MainActor
    private func rebuildNotifications() async {
        guard let movieCalendarItems = movieCalendarItems else { return }

        var run = NotificationRebuildRun(scheduler: logName)
        var requests = [UNNotificationRequest]()
        var otherMovieCount = 0
        for movieCalendarItem in movieCalendarItems {
            let isTurnedOn: Bool
            if movieCalendarItem.movie.isInToWatch {
                isTurnedOn = toWatchMovieRelease
            } else if movieCalendarItem.movie.isWatchlisted {
                isTurnedOn = watchlistMovieRelease
            } else {
                otherMovieCount += 1
                continue
            }
            guard isTurnedOn else {
                run.log(.skipped, movieCalendarItem.movie.title, String(localized: "Turned off in the notification settings"))
                continue
            }

            if let request = scheduleNotification(for: movieCalendarItem, with: String(localized: "Streaming Release"), subtitle: "") {
                requests.append(request)
            } else {
                run.log(.skipped, movieCalendarItem.movie.title, String(localized: "Already released"))
            }
        }
        if otherMovieCount > 0 {
            run.log(.skipped, "\(otherMovieCount) other movies", "Not in To Watch or the watchlist")
        }

        guard let scheduledRequests = await UNUserNotificationCenter.current().replacePendingNotifications(withIdentifierPrefix: uuidPrefix,
                                                                                                           with: requests,
                                                                                                           incompleteInputsReason: LocalNotificationSchedule.incompleteMovieInputsReason,
                                                                                                           run: &run) else { return }
        NotificationRebuildLog.shared.record(run)
        onStreamingMoviesNotificationsChangedTransmitter.broadcast(scheduledRequests)
    }

    func setup() {
        onNotificationsSettingsChangedReceiver.listen { [weak self] _ in
            guard let self = self else { return }
            self.debouncedRebuildNotifications.fireNow()
        }.disposed(by: disposeBag)

        onAllMoviesToWatchChangedReceiver.listen { [weak self] _ in
            guard let self = self else { return }
            self.debouncedRebuildNotifications.call()
        }.disposed(by: disposeBag)

        onMoviesWatchlistedChangedReceiver.listen { [weak self] _ in
            guard let self = self else { return }
            self.debouncedRebuildNotifications.call()
        }

        onUserLoggedOutReceiver.listen { [weak self] _ in
            guard let self = self else { return }
            self.movieCalendarItems = nil
            onStreamingMoviesNotificationsChangedTransmitter.broadcast([])
        }.disposed(by: disposeBag)

        NotificationCenter.default.addObserver(self,
                                               selector: #selector(dayChanged),
                                               name: .NSCalendarDayChanged,
                                               object: nil)

        fetchCalendar()
    }

    @objc func dayChanged(_ notification: Notification) {
        fetchCalendar()
    }

    @MainActor
    func rebuildForBackgroundRefresh() async {
        await loadCalendar()
        await enqueueRebuildNotifications().value
    }

    private func fetchCalendar() {
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            if await self.loadCalendar() {
                self.debouncedRebuildNotifications.call()
            }
        }
    }

    @MainActor
    @discardableResult
    private func loadCalendar() async -> Bool {
        guard let movieCalendarItems = await fetchCalendarItems() else {
            NotificationRebuildLog.shared.record(NotificationRebuildRun(scheduler: logName, note: "The calendar could not be loaded"))
            return false
        }
        self.movieCalendarItems = movieCalendarItems
        return true
    }

    private func fetchCalendarItems() async -> [MovieCalendarItem]? {
        return await withCheckedContinuation { continuation in
            TraktAPIProvider.provider.request(.streamingMoviesCalendar(startDate: Calendar.current.date(byAdding: .day, value: -2, to: Date())!, days: LocalNotificationSchedule.lookaheadDays + 3), callbackQueue: DispatchQueue.global(qos: .utility)) { result in
                switch result {
                case .success(let moyaResponse):
                    do {
                        let response = try moyaResponse.filterSuccessfulStatusCodes()
                        let movieCalendarItems = try response.map([MovieCalendarItem].self, using: TraktAPIProvider.decoder)
                        continuation.resume(returning: movieCalendarItems)
                    } catch {
                        print("streamingMoviesCalendar request JSON mapping failed! \(error)")
                        continuation.resume(returning: nil)
                    }
                case .failure(let error):
                    print("streamingMoviesCalendar request failure \(error)")
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func scheduleNotification(for movieCalendarItem: MovieCalendarItem, with title: String, subtitle: String) -> UNNotificationRequest? {
        let content = UNMutableNotificationContent()
        content.title = title
        content.subtitle = subtitle
        if let country = movieCalendarItem.movie.country {
            let localizedCountry = Locale(identifier: "en_US").localizedCountry(for: country)
            content.body = String(format: String(localized: "%@ is available to stream today in %@"), "\(movieCalendarItem.movie.title)", "\(localizedCountry)")
        } else {
            content.body = String(format: String(localized: "%@ is available to stream today."), "\(movieCalendarItem.movie.title)")
        }
        content.threadIdentifier = "\(movieCalendarItem.movie.identifiers.trakt!)"

//        let triggerDate = Date().advanced(by: 10)
        let triggerDate = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: movieCalendarItem.released)!
        if triggerDate <= .now { return nil }

        content.userInfo = ["link": "ripl://movies/\(movieCalendarItem.movie.identifiers.trakt!)"]

        let components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second],
                                                         from: triggerDate)

        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        let uuidString = uuidPrefix + "\(movieCalendarItem.movie.identifiers.trakt!)"
        return UNNotificationRequest(identifier: uuidString,
                                     content: content,
                                     trigger: trigger)
    }
}

extension UNNotificationRequest {
    var isStreamingMovieNotification: Bool {
        return identifier.hasPrefix(StreamingMovieNotificationsManager.shared.uuidPrefix)
    }
}
