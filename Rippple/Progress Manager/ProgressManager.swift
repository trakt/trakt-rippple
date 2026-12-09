//
//  ProgressManager.swift
//  Rippple
//
//  Created by Kevin Cador on 01/08/2022.
//  Copyright © Trakt. All rights reserved.
//

import Foundation
import LRUCache
import Moya
import Receiver
import TinyStorage

struct ShowShowProgress: Codable {
    let show: Show
    let showProgress: ShowProgress
}

let (onProgressCacheChangedTransmitter, onProgressCacheChangedReceiver) = Receiver<ShowShowProgress>.make(with: .hot)
let (onProgressCacheHitTransmitter, onProgressCacheHitReceiver) = Receiver<ShowShowProgress>.make(with: .hot)

final class ProgressManager {
    private let disposeBag = DisposeBag()

    private init() {}

    fileprivate var cache = LRUCache<Int64, ShowShowProgress>()

    static let shared = ProgressManager()

    /// To Watch asks for every in-progress show at once on a cold launch, which trips Cloudflare's per-IP rate limit.
    private static let maxProgressRequests = 4
    private let progressRequestLock = NSLock()
    private var runningProgressRequests = 0
    private var waitingProgressRequests = [() -> Void]()

    private static let savedProgressKey = "ProgressManager.savedProgress"
    /// How long a progress request waits for up_next before going to /progress anyway.
    private static let upNextWaitTimeout: TimeInterval = 10
    private static let upNextLifetime: TimeInterval = 30 * 60
    private static let upNextRetryDelay: TimeInterval = 5 * 60

    private enum UpNextState {
        case idle
        case syncing(startedAt: Date)
        case ready(syncedAt: Date)
        case failed(failedAt: Date)
    }

    /// Guards the up_next state, the saved entries and the progress requests in flight: To Watch reads them from many tasks at once.
    private let stateLock = NSLock()
    private var upNextState = UpNextState.idle
    private var upNextGeneration = 0
    private var upNextSummaries = [Int64: UpNextProgress]()
    private var upNextWaiters = [() -> Void]()
    /// Full /progress results kept across launches, reused while up_next still reports the same counts and dates.
    private var savedProgress = [Int64: ShowShowProgress]()
    private var progressFetchesInFlight = [Int64: [(ShowProgress?) -> Void]]()
    /// Serial: loads the saved entries before up_next can release anyone, then writes them back.
    private let savedProgressQueue = DispatchQueue(label: "ProgressManager.savedProgress", qos: .utility)
    private var savedProgressWriteWorkItem: DispatchWorkItem?

    func setup() {
        loadSavedProgress()

        onUserLoggedOutReceiver.listen { [weak self] _ in
            guard let self = self else { return }
            self.cache.removeAll()
            self.clearAccountProgress()
        }.disposed(by: disposeBag)

        onSettingsChangedReceiver.listen { [weak self] settings in
            guard let self = self else { return }
            if settings == nil {
                self.cache.removeAll()
                self.clearAccountProgress()
            }
        }.disposed(by: disposeBag)

        WatchingManager.shared.onWatchingItemChangedReceiver.hotOnly().listen { [weak self] watchingItem, oldWatchingItem in
            guard let self = self else { return }
            if let watchingItem = watchingItem, let show = watchingItem.show { // checkin
                self.refreshProgress(for: show)
            }
            if let oldWatchingItem = oldWatchingItem, let show = oldWatchingItem.show { // cancel checkin or end of checkin
                self.refreshProgress(for: show)
            }
        }.disposed(by: disposeBag)

        onMarkWatchedReceiver.listen { [weak self] media in
            guard let self = self else { return }
            switch media {
            case .episode(_, let show), .show(let show), .season(_, let show):
                self.refreshProgress(for: show)
            default:
                break
            }
        }.disposed(by: disposeBag)

        onRemoveWatchMediaReceiver.listen { [weak self] media in
            guard let self = self else { return }
            switch media {
            case .episode(_, let show), .show(let show), .season(_, let show):
                self.refreshProgress(for: show)
            default:
                break
            }
        }.disposed(by: disposeBag)
    }

    func refreshProgress(for show: Show) {
        print("ProgressCache - FORCE REFRESHING progress for \(show.title)")
        guard let key = show.identifiers.trakt else { return }
        cache.removeValue(forKey: key)
        forgetSavedProgress(showId: key)
        show.mediaModel.progress { _ in }
    }

    func resetCache(for show: Show) {
        print("ProgressCache - RESET progress for \(show.title)")
        guard let key = show.identifiers.trakt else { return }
        cache.removeValue(forKey: key)
        forgetSavedProgress(showId: key)
    }

    func cachedProgress(for show: Show) -> ShowProgress? {
        guard let showId = show.identifiers.trakt,
              let cachedProgress = cache.value(forKey: showId) else { return nil }
        print("ProgressCache - Using cached progress for \(show.title)")
        onProgressCacheHitTransmitter.broadcast(cachedProgress)
        return cachedProgress.showProgress
    }

    func processAndCacheProgress(for show: Show,
                                 showId: Int64,
                                 progress: ShowProgress,
                                 completion: @escaping (ShowProgress) -> Void) {
        let progressDispatchGroup = DispatchGroup()
        let progressLock = NSLock()
        var updatedProgress = progress

        let cacheAndComplete: (ShowProgress) -> Void = { [weak self] finalProgress in
            guard let self = self else { return }
            let showShowProgress = ShowShowProgress(show: show,
                                                    showProgress: finalProgress)
            self.cache.setValue(showShowProgress, forKey: showId)
            self.save(showShowProgress, showId: showId)
            onProgressCacheChangedTransmitter.broadcast(showShowProgress)
            completion(finalProgress)
        }

        progressDispatchGroup.enter()
        TraktAPIProvider.provider.request(.lastEpisode(id: showId),
                                          callbackQueue: .global(qos: .utility)) { result in
            defer { progressDispatchGroup.leave() }
            switch result {
            case .success(let moyaResponse):
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()
                    let episode = try response.map(Episode.self, using: TraktAPIProvider.decoder)
                    progressLock.lock()
                    updatedProgress = updatedProgress.with(lastAiredEpisode: episode)
                    progressLock.unlock()
                } catch {
                    print("Error fetching last aired episode for progress \(error)")
                }
            case .failure(let error):
                print("Failed fetching last aired episode for progress \(error)")
            }
        }

        if let nextToRewatch = progress.nextToRewatch {
            progressDispatchGroup.enter()
            TraktAPIProvider.provider.request(.episode(id: String(showId),
                                                       season: nextToRewatch.0.number,
                                                       episode: nextToRewatch.1.number),
                                              callbackQueue: .global(qos: .utility)) { result in
                defer { progressDispatchGroup.leave() }
                switch result {
                case .success(let moyaResponse):
                    do {
                        let response = try moyaResponse.filterSuccessfulStatusCodes()
                        let episode = try response.map(Episode.self, using: TraktAPIProvider.decoder)
                        progressLock.lock()
                        updatedProgress = updatedProgress.with(nextEpisode: episode)
                        progressLock.unlock()
                    } catch {
                        print("Error fetching episode for next to rewatch \(error)")
                    }
                case .failure(let error):
                    print("Failed fetching episode for next to rewatch \(error)")
                }
            }
        }

        progressDispatchGroup.notify(queue: .global(qos: .utility)) {
            progressLock.lock()
            let finalProgress = updatedProgress
            progressLock.unlock()
            cacheAndComplete(finalProgress)
        }
    }
}

extension SeasonProgress {
    var isWatched: Bool {
        return aired > 0 && completed >= aired
    }
}

extension ShowProgress {
    /// Built from up_next for a show never started: no seasons yet, everything aired is still to watch.
    var isNeverStartedSummary: Bool {
        seasons.isEmpty && completed == 0 && aired > 0
    }

    func matches(_ summary: UpNextProgress) -> Bool {
        aired == summary.aired &&
            completed == summary.completed &&
            isSameSecond(lastWatchedAt, summary.lastWatchedAt) &&
            isSameSecond(resetAt, summary.resetAt)
    }

    private func isSameSecond(_ lhs: Date?, _ rhs: Date?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            return true
        case (let lhs?, let rhs?):
            return abs(lhs.timeIntervalSince(rhs)) < 1
        default:
            return false
        }
    }

    func progress(for season: Season) -> SeasonProgress? {
        return seasons.first { $0.number == season.number }
    }

    func isWatched(season: Season) -> Bool {
        return progress(for: season)?.isWatched == true
    }
}

// MARK: - up_next

extension ProgressManager {
    /// Calls back once up_next has been read, failed, or taken longer than `upNextWaitTimeout`. A stale or missing summary starts a new read.
    fileprivate func waitForUpNext(_ completion: @escaping () -> Void) {
        guard SessionManager.shared.isLoggedIn else {
            completion()
            return
        }

        let now = Date()
        stateLock.lock()
        switch upNextState {
        case .syncing(let startedAt):
            guard now.timeIntervalSince(startedAt) < ProgressManager.upNextWaitTimeout else {
                stateLock.unlock()
                completion()
                return
            }
            upNextWaiters.append(completion)
            stateLock.unlock()
            return
        case .ready(let syncedAt) where now.timeIntervalSince(syncedAt) < ProgressManager.upNextLifetime:
            stateLock.unlock()
            completion()
            return
        case .failed(let failedAt) where now.timeIntervalSince(failedAt) < ProgressManager.upNextRetryDelay:
            stateLock.unlock()
            completion()
            return
        default:
            break
        }
        upNextState = .syncing(startedAt: now)
        upNextGeneration += 1
        let generation = upNextGeneration
        upNextWaiters.append(completion)
        stateLock.unlock()

        syncUpNext(generation: generation)
    }

    fileprivate func waitForUpNext() async {
        await withCheckedContinuation { continuation in
            waitForUpNext {
                continuation.resume()
            }
        }
    }

    private func syncUpNext(generation: Int) {
        savedProgressQueue.asyncAfter(deadline: .now() + ProgressManager.upNextWaitTimeout) { [weak self] in
            guard let self = self else { return }
            self.releaseUpNextWaiters(generation: generation)
        }

        TraktAPIProvider.fetchUpNextProgress { [weak self] result in
            guard let self = self else { return }
            let summaries = try? result.get()
            // On the saved entries' queue, so they are loaded before anyone compares them with up_next.
            self.savedProgressQueue.async { [weak self] in
                guard let self = self else { return }
                self.stateLock.lock()
                guard generation == self.upNextGeneration else {
                    self.stateLock.unlock()
                    return
                }
                if let summaries = summaries {
                    print("ProgressCache - up_next read for \(summaries.count) shows")
                    self.upNextSummaries = summaries
                    self.upNextState = .ready(syncedAt: Date())
                } else {
                    print("ProgressCache - up_next failed, using /progress")
                    self.upNextState = .failed(failedAt: Date())
                }
                self.stateLock.unlock()
                self.releaseUpNextWaiters(generation: generation)
            }
        }
    }

    private func releaseUpNextWaiters(generation: Int) {
        stateLock.lock()
        guard generation == upNextGeneration else {
            stateLock.unlock()
            return
        }
        let waiters = upNextWaiters
        upNextWaiters.removeAll()
        stateLock.unlock()
        for waiter in waiters {
            DispatchQueue.global(qos: .utility).async(execute: waiter)
        }
    }

    private func clearAccountProgress() {
        stateLock.lock()
        upNextGeneration += 1
        upNextState = .idle
        upNextSummaries.removeAll()
        savedProgress.removeAll()
        let waiters = upNextWaiters
        upNextWaiters.removeAll()
        stateLock.unlock()

        savedProgressQueue.async { [weak self] in
            guard let self = self else { return }
            self.savedProgressWriteWorkItem?.cancel()
            self.savedProgressWriteWorkItem = nil
            TinyStorage.cache.remove(key: ProgressManager.savedProgressKey)
        }
        for waiter in waiters {
            DispatchQueue.global(qos: .utility).async(execute: waiter)
        }
    }
}

// MARK: - Saved progress

private extension ProgressManager {
    private func loadSavedProgress() {
        savedProgressQueue.async { [weak self] in
            guard let self = self else { return }
            guard let entries = TinyStorage.cache.retrieve(type: [ShowShowProgress].self, forKey: ProgressManager.savedProgressKey) else { return }
            var loaded = [Int64: ShowShowProgress]()
            for entry in entries {
                if let showId = entry.show.identifiers.trakt {
                    loaded[showId] = entry
                }
            }
            self.stateLock.lock()
            // Anything fetched while loading is newer than the disk copy.
            self.savedProgress.merge(loaded) { current, _ in current }
            self.stateLock.unlock()
        }
    }

    func save(_ showShowProgress: ShowShowProgress, showId: Int64) {
        stateLock.lock()
        savedProgress[showId] = showShowProgress
        stateLock.unlock()
        scheduleSavedProgressWrite()
    }

    private func forgetSavedProgress(showId: Int64) {
        stateLock.lock()
        savedProgress.removeValue(forKey: showId)
        upNextSummaries.removeValue(forKey: showId)
        stateLock.unlock()
        scheduleSavedProgressWrite()
    }

    private func scheduleSavedProgressWrite() {
        savedProgressQueue.async { [weak self] in
            guard let self = self else { return }
            self.savedProgressWriteWorkItem?.cancel()
            let workItem = DispatchWorkItem { [weak self] in
                guard let self = self else { return }
                self.stateLock.lock()
                let entries = Array(self.savedProgress.values)
                self.stateLock.unlock()
                TinyStorage.cache.store(entries, forKey: ProgressManager.savedProgressKey)
            }
            self.savedProgressWriteWorkItem = workItem
            self.savedProgressQueue.asyncAfter(deadline: .now() + 2, execute: workItem)
        }
    }

    /// A saved full entry that up_next still agrees with, also put back in the memory cache.
    func currentSavedProgress(showId: Int64) -> ShowProgress? {
        stateLock.lock()
        let saved = savedProgress[showId]
        let summary = upNextSummaries[showId]
        stateLock.unlock()
        guard let saved = saved,
              let summary = summary,
              !saved.showProgress.isNeverStartedSummary,
              saved.showProgress.matches(summary) else { return nil }
        cache.setValue(saved, forKey: showId)
        onProgressCacheHitTransmitter.broadcast(saved)
        return saved.showProgress
    }

    /// Same as `currentSavedProgress`, but a never-started entry built from up_next also counts.
    func currentSavedToWatchProgress(showId: Int64) -> ShowProgress? {
        if let savedProgress = currentSavedProgress(showId: showId) {
            return savedProgress
        }
        stateLock.lock()
        let saved = savedProgress[showId]
        let summary = upNextSummaries[showId]
        stateLock.unlock()
        guard let saved = saved,
              let summary = summary,
              saved.showProgress.isNeverStartedSummary,
              saved.showProgress.matches(summary) else { return nil }
        return saved.showProgress
    }

    /// A show up_next lists as never started gets its entry from up_next, plus the last aired episode that "bingeable only" needs.
    func neverStartedProgress(for show: Show, showId: Int64) async -> ShowProgress? {
        stateLock.lock()
        let summary = upNextSummaries[showId]
        stateLock.unlock()
        guard let summary = summary,
              summary.completed == 0,
              summary.aired > 0,
              summary.resetAt == nil,
              let nextEpisode = summary.nextEpisode else { return nil }

        let progress = ShowProgress(aired: summary.aired,
                                    completed: 0,
                                    lastWatchedAt: nil,
                                    nextEpisodeToWatch: nextEpisode,
                                    resetAt: nil,
                                    seasons: [],
                                    lastWatchedEpisode: nil,
                                    lastAiredEpisode: nil)
        let lastAiredEpisode: Episode? = await withCheckedContinuation { continuation in
            TraktAPIProvider.provider.request(.lastEpisode(id: showId),
                                              callbackQueue: .global(qos: .utility)) { result in
                let episode = try? result.get().filterSuccessfulStatusCodes().map(Episode.self, using: TraktAPIProvider.decoder)
                continuation.resume(returning: episode)
            }
        }
        let finalProgress = progress.with(lastAiredEpisode: lastAiredEpisode)
        // Without the last aired episode "bingeable only" would hide the show until up_next changes, so only keep a complete entry.
        if lastAiredEpisode != nil {
            save(ShowShowProgress(show: show, showProgress: finalProgress), showId: showId)
        }
        return finalProgress
    }
}

// MARK: - Progress requests

private extension ProgressManager {
    /// One /progress request per show at a time: every caller asking meanwhile gets the same answer.
    func fetchProgress(for show: Show, showId: Int64, completion: @escaping (ShowProgress?) -> Void) {
        stateLock.lock()
        if progressFetchesInFlight[showId] != nil {
            progressFetchesInFlight[showId]?.append(completion)
            stateLock.unlock()
            return
        }
        progressFetchesInFlight[showId] = [completion]
        stateLock.unlock()

        requestProgress(showId: showId) { [weak self] result in
            guard let self = self else { return }
            self.processProgressResponse(result, for: show, showId: showId) { [weak self] progress in
                guard let self = self else { return }
                self.stateLock.lock()
                let completions = self.progressFetchesInFlight.removeValue(forKey: showId) ?? []
                self.stateLock.unlock()
                for completion in completions {
                    completion(progress)
                }
            }
        }
    }

    func processProgressResponse(_ result: Result<Moya.Response, MoyaError>,
                                 for show: Show,
                                 showId: Int64,
                                 completion: @escaping (ShowProgress?) -> Void) {
        switch result {
        case .success(let moyaResponse):
            do {
                let response = try moyaResponse.filterSuccessfulStatusCodes()
                let showProgress = try response.map(ShowProgress.self, using: TraktAPIProvider.decoder)
                processAndCacheProgress(for: show,
                                        showId: showId,
                                        progress: showProgress,
                                        completion: completion)
            } catch {
                print("Error Fetching Show progress \(error)")
                completion(nil)
            }
        case .failure(let error):
            print("Error Fetching Show progress \(error)")
            completion(nil)
        }
    }

    func requestProgress(showId: Int64, completion: @escaping (Result<Moya.Response, MoyaError>) -> Void) {
        let start: () -> Void = { [weak self] in
            TraktAPIProvider.noChacheProvider.request(.showProgress(id: showId, includesSpecials: false), callbackQueue: .global(qos: .utility)) { [weak self] result in
                completion(result)
                guard let self = self else { return }
                self.finishProgressRequest()
            }
        }

        progressRequestLock.lock()
        guard runningProgressRequests < ProgressManager.maxProgressRequests else {
            waitingProgressRequests.append(start)
            progressRequestLock.unlock()
            return
        }
        runningProgressRequests += 1
        progressRequestLock.unlock()
        start()
    }

    private func finishProgressRequest() {
        progressRequestLock.lock()
        guard !waitingProgressRequests.isEmpty else {
            runningProgressRequests -= 1
            progressRequestLock.unlock()
            return
        }
        let next = waitingProgressRequests.removeFirst()
        progressRequestLock.unlock()
        next()
    }
}

extension MediaModel {
    func forceProgress(with completion: @escaping (_ progress: ShowProgress?) -> Void) {
        guard UserManager.shared.currentUser != nil else {
            completion(nil)
            return
        }

        guard let show = show else {
            completion(nil)
            return
        }
        guard let showId = show.identifiers.trakt else {
            completion(nil)
            return
        }

        print("ProgressCache - FORCED Fecthing progress on Trakt for \(show.title)")
        ProgressManager.shared.requestProgress(showId: showId) { result in
            ProgressManager.shared.processProgressResponse(result, for: show, showId: showId, completion: completion)
        }
    }

    func progress(with completion: @escaping (_ progress: ShowProgress?) -> Void) {
        guard UserManager.shared.currentUser != nil else {
            completion(nil)
            return
        }

        guard let show = show else {
            completion(nil)
            return
        }
        guard let showId = show.identifiers.trakt else {
            completion(nil)
            return
        }

        if let cachedProgress = ProgressManager.shared.cache.value(forKey: showId) {
            print("ProgressCache - Using cached progress for \(show.title)")
            onProgressCacheHitTransmitter.broadcast(ShowShowProgress(show: cachedProgress.show,
                                                                     showProgress: cachedProgress.showProgress))
            completion(cachedProgress.showProgress)
            return
        }

        ProgressManager.shared.waitForUpNext {
            if let savedProgress = ProgressManager.shared.currentSavedProgress(showId: showId) {
                print("ProgressCache - Using saved progress for \(show.title)")
                completion(savedProgress)
                return
            }
            print("ProgressCache - Fecthing progress on Trakt for \(show.title)")
            ProgressManager.shared.fetchProgress(for: show, showId: showId, completion: completion)
        }
    }

    func progress() async -> ShowProgress? {
        await withCheckedContinuation { continuation in
            progress { progress in
                continuation.resume(returning: progress)
            }
        }
    }

    /// Like `progress()`, but a never-started show may get an entry built from up_next alone: no seasons, with `behind` and `leftToWatch` equal to its aired count.
    func toWatchProgress() async -> ShowProgress? {
        guard UserManager.shared.currentUser != nil,
              let show = show,
              let showId = show.identifiers.trakt else {
            return nil
        }

        if let cachedProgress = ProgressManager.shared.cache.value(forKey: showId) {
            onProgressCacheHitTransmitter.broadcast(cachedProgress)
            return cachedProgress.showProgress
        }

        await ProgressManager.shared.waitForUpNext()
        if let savedProgress = ProgressManager.shared.currentSavedToWatchProgress(showId: showId) {
            print("ProgressCache - Using saved To Watch progress for \(show.title)")
            return savedProgress
        }
        if let neverStartedProgress = await ProgressManager.shared.neverStartedProgress(for: show, showId: showId) {
            print("ProgressCache - Built never-started progress from up_next for \(show.title)")
            return neverStartedProgress
        }
        return await progress()
    }
}

extension ShowProgress {
    func with(nextEpisode: Episode?) -> ShowProgress {
        ShowProgress(aired: aired,
                     completed: completed,
                     lastWatchedAt: lastWatchedAt,
                     nextEpisodeToWatch: nextEpisode,
                     resetAt: resetAt,
                     seasons: seasons,
                     lastWatchedEpisode: lastWatchedEpisode,
                     lastAiredEpisode: lastAiredEpisode)
    }

    func with(lastAiredEpisode: Episode?) -> ShowProgress {
        ShowProgress(aired: aired,
                     completed: completed,
                     lastWatchedAt: lastWatchedAt,
                     nextEpisodeToWatch: nextEpisodeToWatch,
                     resetAt: resetAt,
                     seasons: seasons,
                     lastWatchedEpisode: lastWatchedEpisode,
                     lastAiredEpisode: lastAiredEpisode)
    }
}
