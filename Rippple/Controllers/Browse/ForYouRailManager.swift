//
//  ForYouRailManager.swift
//  Rippple
//
//  Created by Kevin Cador on 03/12/2026.
//  Copyright © Trakt. All rights reserved.
//

import Foundation
import Receiver
import TinyStorage

let (onForYouRailChangedTransmitter, onForYouRailChangedReceiver) = Receiver<Void>.make(with: .hot)

/// Home's For You rail: what's trending mixed with what Trakt recommends, the best placed in both lists first.
///
/// The rail must not change under the reader's eyes. A list loaded while the app is in use is saved for the next
/// launch, and only replaces the one on screen when the rail is empty or after a pull to refresh.
final class ForYouRailManager {
    static let shared = ForYouRailManager()

    private static let storageKey = "ForYouRailManager.savedList"
    private static let refreshInterval: TimeInterval = 30 * 60
    /// A saved list older than this is too far from what's trending to open on: the rail waits for a new one.
    private static let maximumSavedAge: TimeInterval = 24 * 60 * 60
    private static let listCount = 40
    private static let displayedCount = 30

    private struct SavedList: Codable {
        let medias: [MediaModel]
        let date: Date
    }

    private let disposeBag = DisposeBag()
    /// A save writes the whole cache again, so saves and removals run here, in the order they were asked for.
    private let storageQueue = DispatchQueue(label: "tv.trakt.rippple.for-you-rail-storage", qos: .utility)

    /// Every title the list on screen ranked, best first. The watched ones are left out when it is displayed.
    private var medias = [MediaModel]()
    private var lastRefreshDate: Date?
    /// Counts the sign-outs, so a list is only kept for the session that asked for it.
    private var sessionCount = 0

    private init() {}

    func setup() {
        if let savedList = TinyStorage.cache.retrieve(type: SavedList.self, forKey: ForYouRailManager.storageKey),
           Date().timeIntervalSince(savedList.date) < ForYouRailManager.maximumSavedAge {
            medias = savedList.medias
        }

        applicationLifecycleReceiver.listen { [weak self] applicationLifecycle in
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                switch applicationLifecycle {
                case .didFinishLaunching, .didBecomeActive:
                    self.loadNextListIfNeeded()
                case .didEnterBackground:
                    break
                }
            }
        }.disposed(by: disposeBag)

        onSettingsChangedReceiver.listen { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.loadNextListIfNeeded()
            }
        }.disposed(by: disposeBag)

        // A watch only takes titles out of the list, which is displayed again without loading a new one.
        onSyncWatchedMoviesChangedReceiver.hotOnly().listen { _ in
            DispatchQueue.main.async {
                onForYouRailChangedTransmitter.broadcast(())
            }
        }.disposed(by: disposeBag)

        onCompletedShowsChangedReceiver.hotOnly().listen { _ in
            DispatchQueue.main.async {
                onForYouRailChangedTransmitter.broadcast(())
            }
        }.disposed(by: disposeBag)

        onUserLoggedOutReceiver.listen { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.sessionCount += 1
                self.medias.removeAll()
                self.lastRefreshDate = nil
                self.storageQueue.async {
                    TinyStorage.cache.remove(key: ForYouRailManager.storageKey)
                }
                onForYouRailChangedTransmitter.broadcast(())
            }
        }.disposed(by: disposeBag)

        loadNextListIfNeeded()
    }

    /// The titles to show: the best placed that aren't fully watched.
    var items: [MediaModel] {
        let unwatched = medias.filter { media in
            switch media {
            case .movie(let movie):
                return movie.isWatched == false
            case .show(let show):
                return show.isCompleted == false
            default:
                return true
            }
        }
        return Array(unwatched.prefix(ForYouRailManager.displayedCount))
    }

    /// A pull to refresh asks for a new list and expects to see it.
    func reload() {
        loadList { [weak self] medias in
            guard let self = self else { return }
            self.save(medias)
            self.show(medias)
        }
    }
}

private extension ForYouRailManager {
    func loadNextListIfNeeded() {
        if let lastRefreshDate, Date().timeIntervalSince(lastRefreshDate) < ForYouRailManager.refreshInterval {
            return
        }
        loadNextList()
    }

    /// Loads the list the next launch opens on. It only shows now when the rail has nothing to show.
    func loadNextList() {
        loadList { [weak self] medias in
            guard let self = self else { return }
            self.save(medias)
            if self.medias.isEmpty {
                self.show(medias)
            }
        }
    }

    func show(_ medias: [MediaModel]) {
        self.medias = medias
        onForYouRailChangedTransmitter.broadcast(())
    }

    func save(_ medias: [MediaModel]) {
        let savedList = SavedList(medias: medias, date: Date())
        storageQueue.async {
            TinyStorage.cache.store(savedList, forKey: ForYouRailManager.storageKey)
        }
    }

    /// Calls `completion` on the main thread with the ranked list, unless trending failed or the session ended.
    func loadList(completion: @escaping ([MediaModel]) -> Void) {
        guard SessionManager.shared.isLoggedOut == false else { return }
        lastRefreshDate = Date()
        let sessionCount = sessionCount

        Task {
            async let trendingMedias = ForYouRailManager.fetch(path: "/media/trending")
            async let recommendedMedias = ForYouRailManager.fetch(path: "/media/recommendations")
            let (trending, recommended) = await(trendingMedias, recommendedMedias)
            guard let trending else { return }
            let medias = ForYouRailManager.ranked(trending: trending, recommended: recommended ?? [])

            await MainActor.run {
                guard sessionCount == self.sessionCount else { return }
                completion(medias)
            }
        }
    }

    static func ranked(trending: [MediaModel], recommended: [MediaModel]) -> [MediaModel] {
        // A title scores for its place in each list, so one in both lists passes the ones around it that are in a single list.
        var scores = [MediaModel: Double]()
        for (place, media) in recommended.enumerated() {
            scores[media, default: 0] += 1 / (Double(place) + 10)
        }
        // Half a place behind, so at the same place the recommended title comes first.
        for (place, media) in trending.enumerated() {
            scores[media, default: 0] += 1 / (Double(place) + 10.5)
        }
        return scores.keys.sorted { scores[$0, default: 0] > scores[$1, default: 0] }
    }

    static func fetch(path: String) async -> [MediaModel]? {
        await withCheckedContinuation { continuation in
            TraktAPIProvider.provider.request(.savedFilter(section: "movies,shows",
                                                           path: path,
                                                           query: "",
                                                           pageInfo: PageInfo.firstPage(with: ForYouRailManager.listCount)),
                                              callbackQueue: DispatchQueue.global(qos: .utility)) { result in
                do {
                    let response = try result.get().filterSuccessfulStatusCodes()
                    let items = try response.map([MediaItem].self, using: TraktAPIProvider.decoder)
                    continuation.resume(returning: items.compactMap { MediaModel(item: $0) })
                } catch {
                    print("For You request failed! \(error)")
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}
