//
//  TraktStatusCheckManager.swift
//  Rippple
//
//  Created by Kevin Cador on 26/02/2024.
//  Copyright © Trakt. All rights reserved.
//

import Foundation
import Receiver

let (onLastWatchedEpisodeActivitiesChangedTransmitter, onLastWatchedEpisodeActivitiesChangedReceiver) = Receiver<LastEpisodesActivities>.make(with: .hot)
let (onLastWatchedMovieActivitiesChangedTransmitter, onLastWatchedMovieActivitiesChangedReceiver) = Receiver<LastMoviesActivities>.make(with: .hot)
let (onLastCollectedEpisodeActivitiesChangedTransmitter, onLastCollectedEpisodeActivitiesChangedReceiver) = Receiver<LastEpisodesActivities>.make(with: .hot)
let (onLastCollectedMovieActivitiesChangedTransmitter, onLastCollectedMovieActivitiesChangedReceiver) = Receiver<LastMoviesActivities>.make(with: .hot)
let (onLastHiddenShowActivitiesChangedTransmitter, onLastHiddenShowActivitiesChangedReceiver) = Receiver<LastShowsActivities>.make(with: .hot)
let (onLastDroppedShowActivitiesChangedTransmitter, onLastDroppedShowActivitiesChangedReceiver) = Receiver<LastShowsActivities>.make(with: .hot)
let (onLastHiddenUsersFromCommentsActivitiesChangedTransmitter, onLastHiddenUsersFromCommentsActivitiesChangedReceiver) = Receiver<LastCommentsActivities>.make(with: .hot)
let (onLastWatchlistActivitiesChangedTransmitter, onLastWatchlistActivitiesChangedReceiver) = Receiver<LastWatchlistActivities>.make(with: .hot)
let (onLastListsActivitiesChangedTransmitter, onLastListsActivitiesChangedReceiver) = Receiver<LastListsActivities>.make(with: .hot)

final class TraktStatusCheckManager {
    private let disposeBag = DisposeBag()

    private init() {
        if let data = UserDefaults.standard.data(forKey: "TraktStatusCheckManager.lastActivities"), let lastActivities = try? PropertyListDecoder().decode(LastActivities.self, from: data) {
            self.lastActivities = lastActivities
        }
    }

    /// Changes made in the app ask for a poll right away, so this only paces changes made elsewhere.
    private static let pollInterval: TimeInterval = 60
    private static let outagePollInterval: TimeInterval = 120

    private(set) var refreshTimer: Timer?
    var lastSessionCheck: Date?

    func setup() {
        onUserLoggedOutReceiver.listen { [weak self] _ in
            guard let self = self else { return }
            SwiftMessages.hideOutage()
            self.lastActivities = nil
            UserDefaults.standard.removeObject(forKey: "TraktStatusCheckManager.lastActivities")
            UserDefaults.standard.synchronize()
        }.disposed(by: disposeBag)

        refreshTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: false) { _ in
            TraktStatusCheckManager.shared.refresh()
        }
    }

    static let shared = TraktStatusCheckManager()

    private(set) var lastActivities: LastActivities? {
        didSet {
            if let lastEpisodeActivities = lastActivities?.episodes, oldValue?.episodes.watchedAt != lastEpisodeActivities.watchedAt {
                onLastWatchedEpisodeActivitiesChangedTransmitter.broadcast(lastEpisodeActivities)
            }
            if let lastMoviesActivities = lastActivities?.movies, oldValue?.movies.watchedAt != lastMoviesActivities.watchedAt {
                onLastWatchedMovieActivitiesChangedTransmitter.broadcast(lastMoviesActivities)
            }
            if let lastEpisodeActivities = lastActivities?.episodes, oldValue?.episodes.collectedAt != lastEpisodeActivities.collectedAt {
                onLastCollectedEpisodeActivitiesChangedTransmitter.broadcast(lastEpisodeActivities)
            }
            if let lastMoviesActivities = lastActivities?.movies, oldValue?.movies.collectedAt != lastMoviesActivities.collectedAt {
                onLastCollectedMovieActivitiesChangedTransmitter.broadcast(lastMoviesActivities)
            }
            if let lastShowActivities = lastActivities?.shows, oldValue?.shows.hiddenAt != lastShowActivities.hiddenAt {
                onLastHiddenShowActivitiesChangedTransmitter.broadcast(lastShowActivities)
            }
            if let lastShowActivities = lastActivities?.shows, oldValue?.shows.droppedAt != lastShowActivities.droppedAt {
                onLastDroppedShowActivitiesChangedTransmitter.broadcast(lastShowActivities)
            }
            if let lastCommentsActivities = lastActivities?.comments, oldValue?.comments != lastCommentsActivities {
                onLastHiddenUsersFromCommentsActivitiesChangedTransmitter.broadcast(lastCommentsActivities)
            }
            if let lastWatchlistActivities = lastActivities?.watchlist, oldValue?.watchlist != lastWatchlistActivities {
                onLastWatchlistActivitiesChangedTransmitter.broadcast(lastWatchlistActivities)
            }
            if let lastListsActivities = lastActivities?.lists, oldValue?.lists != lastListsActivities {
                onLastListsActivitiesChangedTransmitter.broadcast(lastListsActivities)
            }
            UserDefaults.standard.set(try? PropertyListEncoder().encode(lastActivities), forKey: "TraktStatusCheckManager.lastActivities")
            UserDefaults.standard.synchronize()
        }
    }

    /// This poll is always about the signed-in user, so a 401 means Trakt refuses the token while the app is in
    /// use. The settings refresh decides what to do about it. Once a minute is enough while it can't.
    private func checkSessionAfterUnauthorized() {
        guard SessionManager.shared.isLoggedIn else { return }
        if let lastSessionCheck = lastSessionCheck, Date().timeIntervalSince(lastSessionCheck) < 60 { return }
        lastSessionCheck = Date()
        UserManager.shared.refreshSettings()
    }

    func refresh() {
        refreshTimer?.invalidate()
        if SessionManager.shared.isLoggedOut {
            refreshTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: false) { _ in
                TraktStatusCheckManager.shared.refresh()
            }
            return
        }
        TraktAPIProvider.provider.request(.lastActivities,
                                          callbackQueue: DispatchQueue.global(qos: .utility)) { result in
            switch result {
            case .success(let moyaResponse):
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()

                    let lastActivities = try response.map(LastActivities.self, using: TraktAPIProvider.decoder)

                    DispatchQueue.main.async {
                        SwiftMessages.hideOutage()
                        self.lastActivities = lastActivities
                        self.refreshTimer = Timer.scheduledTimer(withTimeInterval: TraktStatusCheckManager.pollInterval, repeats: false) { _ in
                            TraktStatusCheckManager.shared.refresh()
                        }
                    }
                } catch {
                    print("LastActivities request JSON mapping failed! \(error)")
                    DispatchQueue.main.async {
                        SwiftMessages.hideOutage()
                        if moyaResponse.statusCode == 401 {
                            self.checkSessionAfterUnauthorized()
                        }
                        self.refreshTimer = Timer.scheduledTimer(withTimeInterval: TraktStatusCheckManager.pollInterval, repeats: false) { _ in
                            TraktStatusCheckManager.shared.refresh()
                        }
                    }
                }
            case .failure(let error):
                print("LastActivities request failure \(error)")
                // A 50x that outlasted the automatic retries. The poll slows down so it doesn't add to the load.
                let isTraktDown = (500..<600).contains(error.response?.statusCode ?? 0)
                DispatchQueue.main.async {
                    if isTraktDown {
                        SwiftMessages.show(message: "Trakt may be down", style: .outage)
                    } else {
                        SwiftMessages.hideOutage()
                    }
                    self.refreshTimer = Timer.scheduledTimer(withTimeInterval: isTraktDown ? TraktStatusCheckManager.outagePollInterval : TraktStatusCheckManager.pollInterval, repeats: false) { _ in
                        TraktStatusCheckManager.shared.refresh()
                    }
                }
            }
        }
    }
}
