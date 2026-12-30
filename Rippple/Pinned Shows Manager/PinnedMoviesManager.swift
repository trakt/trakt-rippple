//
//  PinnedMoviesManager.swift
//  Rippple
//
//  Created by Kevin Cador on 18/11/2025.
//  Copyright © Trakt. All rights reserved.
//

import Foundation
import Moya
import Receiver
import UIKit

// MARK: - Pinned Movies Signals

let (onPinnedMoviesToWatchChangedTransmitter, onPinnedMoviesToWatchChangedReceiver) = Receiver<[Movie]>.make(with: .warm(upTo: 1))
let (onPinnedMovieToWatchAddedTransmitter, onPinnedMovieToWatchAddedReceiver) = Receiver<Movie>.make(with: .hot)
let (onPinnedMovieToWatchRemovedTransmitter, onPinnedMovieToWatchRemovedReceiver) = Receiver<Movie>.make(with: .hot)

final class PinnedMoviesManager {
    static let shared = PinnedMoviesManager()

    private let disposeBag = DisposeBag()

    private var debouncedCleanup: Debouncer!

    private init() {
        debouncedCleanup = Debouncer(delay: 5.0) {
            var fullPinnedMovies = Set<Movie>()
            for movie in self.pinnedMovies where movie.isWatched == false {
                fullPinnedMovies.insert(movie)
            }
            self.pinnedMovies = fullPinnedMovies
        }

        if let encodedMovies = NSUbiquitousKeyValueStore.default.object(forKey: "MovieToWatchManager.pinnedMovies") as? Data {
            if let pinnedMovies = try? JSONDecoder().decode(Set<Movie>.self, from: encodedMovies) {
                self.pinnedMovies = Set<Movie>(pinnedMovies)
            } else {
                pinnedMovies = Set<Movie>()
            }
        } else {
            pinnedMovies = Set<Movie>()
        }

        onPinnedMoviesToWatchChangedTransmitter.broadcast([Movie](pinnedMovies.filter { !$0.isHiddenFromCalendar }))

        onSyncWatchedMoviesChangedReceiver.listen { [weak self] _ in
            guard let self = self else { return }
            self.debouncedCleanup.call()
        }.disposed(by: disposeBag)
    }

    var pinnedMovies = Set<Movie>() {
        didSet {
            if pinnedMovies != oldValue {
                let moviesToFetch = pinnedMovies.filter { $0.rating == nil }
                _Concurrency.Task { @MainActor in
                    var fullMovies = [Movie]()
                    for movie in moviesToFetch {
                        if let fullMovie = await fetchMovie(movie: movie) {
                            fullMovies.append(fullMovie)
                        }
                    }
                    // Merge into the current pins so a pin or unpin made while movies were loading is kept.
                    var updatedMovies = pinnedMovies
                    for movie in fullMovies where updatedMovies.contains(movie) {
                        updatedMovies.update(with: movie)
                    }
                    pinnedMovies = updatedMovies
                    storeAndTransmit(pinnedMovies: updatedMovies)
                }
            }
        }
    }

    private func storeAndTransmit(pinnedMovies: Set<Movie>) {
        DispatchQueue.main.async {
            onPinnedMoviesToWatchChangedTransmitter.broadcast([Movie](pinnedMovies.filter { !$0.isHiddenFromCalendar }))
        }
        if let encoded = try? JSONEncoder().encode(pinnedMovies) {
            NSUbiquitousKeyValueStore.default.set(encoded, forKey: "MovieToWatchManager.pinnedMovies")
        }
    }

    func setup() {
        onSettingsChangedReceiver.listen { [weak self] _ in
            guard let self = self else { return }
            if UserManager.shared.currentUser != nil {
                self.loadPinnedMovies()

                NotificationCenter.default.addObserver(self,
                                                       selector: #selector(self.loadPinnedMovies),
                                                       name: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                                                       object: nil)
            }
        }.disposed(by: disposeBag)
    }

    @objc private func loadPinnedMovies() {
        // iCloud posts key-value store changes on a background queue, and To Watch reads the pins on the main thread.
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.loadPinnedMovies()
            }
            return
        }
        if let encodedMovies = NSUbiquitousKeyValueStore.default.object(forKey: "MovieToWatchManager.pinnedMovies") as? Data {
            if let pinnedMovies = try? JSONDecoder().decode(Set<Movie>.self, from: encodedMovies) {
                self.pinnedMovies = Set<Movie>(pinnedMovies)
                return
            }
        }
        pinnedMovies = Set<Movie>()
    }

    /// Returns nil on failure so a partial copy never replaces details another refresh already fetched.
    private func fetchMovie(movie: Movie) async -> Movie? {
        return await withCheckedContinuation { continuation in
            TraktAPIProvider.provider.request(.movie(id: movie.identifiers.traktIdOrSlug, extended: .full), callbackQueue: DispatchQueue.global(qos: .utility)) { result in
                switch result {
                case .success(let moyaResponse):
                    do {
                        let response = try moyaResponse.filterSuccessfulStatusCodes()
                        let fullMovie = try response.map(Movie.self, using: TraktAPIProvider.decoder)
                        continuation.resume(returning: fullMovie)
                    } catch {
                        continuation.resume(returning: nil)
                    }
                case .failure:
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}

extension Movie {
    func pin() {
        if !PurchaseManager.shared.purchased {
            UIApplication.shared.switchToPurchase(for: .toWatch)
            return
        }
        PinnedMoviesManager.shared.pinnedMovies.insert(self)
        onPinnedMovieToWatchAddedTransmitter.broadcast(self)
        SwiftMessages.show(message: String(localized: "📌 Pinned"))
    }

    func unpin() {
        PinnedMoviesManager.shared.pinnedMovies.remove(self)
        onPinnedMovieToWatchRemovedTransmitter.broadcast(self)
        SwiftMessages.show(message: String(localized: "📌 Unpinned"))
    }

    var isPinned: Bool {
        return PinnedMoviesManager.shared.pinnedMovies.contains(self)
    }
}
