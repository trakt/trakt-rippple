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

    /// A cold launch asks for every To Watch show at once, which trips Cloudflare's per-IP rate limit: shows are fetched one at a time instead.
    /// Two at a time still tripped it (about 350 requests in 20 s), and a 429 then holds the queue for minutes.
    private static let maxShowsInFlight = 1

    fileprivate struct QueuedShowFetch {
        let showId: Int64
        /// The back lane serves the most recently watched shows first, so the top of To Watch fills first.
        let lastWatchedAt: Date?
        let accountGeneration: Int
        let start: (_ release: @escaping () -> Void) -> Void
        /// Called instead of `start` when the account changed while it waited: answers nil without a request.
        let cancel: () -> Void
    }

    private static let savedProgressKey = "ProgressManager.savedProgress"
    private static let savedProgressDatesKey = "ProgressManager.savedProgressDates"
    /// A To Watch refresh reuses progress fetched this recently without asking again, even across a relaunch.
    /// Watching, the show page and Trakt activity reset a show's entry, so only background refreshes rely on it.
    private static let recentProgressLifetime: TimeInterval = 30 * 60
    /// How long a progress request waits for up_next before going to /progress anyway.
    private static let upNextWaitTimeout: TimeInterval = 10
    private static let upNextLifetime: TimeInterval = 30 * 60
    private static let upNextRetryDelay: TimeInterval = 5 * 60
    /// A show whose /progress gave the same answer this many times within `repeatWindow` is answered from that answer
    /// until the window ends: a refresh loop then stops instead of hitting Trakt's rate limit.
    private static let repeatLimit = 3
    private static let repeatWindow: TimeInterval = 60

    private struct RepeatedAnswer {
        let showShowProgress: ShowShowProgress
        let since: Date
        var count: Int
    }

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
    /// Bumped on logout: fetches from the previous account are skipped and their answers never cached.
    private var accountGeneration = 0
    private var upNextSummaries = [Int64: UpNextProgress]()
    private var upNextWaiters = [() -> Void]()
    /// Full /progress results kept across launches, reused while up_next still reports the same counts and dates.
    private var savedProgress = [Int64: ShowShowProgress]()
    /// When each saved entry was fetched.
    private var savedProgressDates = [Int64: Date]()
    /// Callers waiting on a show's fetch, queued or running: they all get the same answer.
    private var progressFetchesInFlight = [Int64: [(ShowProgress?) -> Void]]()
    private var runningShowFetches = Set<Int64>()
    private var repeatedAnswers = [Int64: RepeatedAnswer]()
    private var showsInFlight = 0
    /// User actions and the show page.
    private var frontLaneFetches = [QueuedShowFetch]()
    /// To Watch refreshes and everything else.
    private var backLaneFetches = [QueuedShowFetch]()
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
        show.mediaModel.forceProgress { _ in }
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

    /// `/progress`, then the episode to rewatch if there is one.
    private func fetchFullProgress(for show: Show, showId: Int64, completion: @escaping (ShowProgress?) -> Void) {
        if let repeated = repeatedAnswer(showId: showId) {
            print("ProgressCache - \(show.title) gave the same progress \(ProgressManager.repeatLimit) times in a minute, not asking again yet")
            cache.setValue(repeated, forKey: showId)
            completion(repeated.showProgress)
            return
        }
        let generation = currentAccountGeneration()
        TraktAPIProvider.noChacheProvider.request(.showProgress(id: showId, includesSpecials: false),
                                                  callbackQueue: .global(qos: .utility)) { [weak self] result in
            guard let self = self else { return }
            let progress: ShowProgress
            do {
                progress = try result.get().filterSuccessfulStatusCodes().map(ShowProgress.self, using: TraktAPIProvider.decoder)
            } catch {
                print("Error Fetching Show progress \(error)")
                completion(nil)
                return
            }

            guard let nextToRewatch = progress.nextToRewatch else {
                completion(self.cacheProgress(progress, for: show, showId: showId, generation: generation))
                return
            }
            TraktAPIProvider.provider.request(.episode(id: String(showId),
                                                       season: nextToRewatch.0.number,
                                                       episode: nextToRewatch.1.number),
                                              callbackQueue: .global(qos: .utility)) { [weak self] result in
                guard let self = self else { return }
                var finalProgress = progress
                do {
                    let episode = try result.get().filterSuccessfulStatusCodes().map(Episode.self, using: TraktAPIProvider.decoder)
                    finalProgress = progress.with(nextEpisode: episode)
                } catch {
                    print("Error fetching episode for next to rewatch \(error)")
                }
                completion(self.cacheProgress(finalProgress, for: show, showId: showId, generation: generation))
            }
        }
    }

    /// Returns nil, caching nothing, when the account changed while the fetch ran.
    private func cacheProgress(_ progress: ShowProgress, for show: Show, showId: Int64, generation: Int) -> ShowProgress? {
        guard generation == currentAccountGeneration() else { return nil }
        let showShowProgress = ShowShowProgress(show: show, showProgress: progress)
        recordAnswer(showShowProgress, showId: showId)
        cache.setValue(showShowProgress, forKey: showId)
        save(showShowProgress, showId: showId)
        onProgressCacheChangedTransmitter.broadcast(showShowProgress)
        return progress
    }

    private func repeatedAnswer(showId: Int64) -> ShowShowProgress? {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard let repeated = repeatedAnswers[showId] else { return nil }
        guard Date().timeIntervalSince(repeated.since) < ProgressManager.repeatWindow else {
            repeatedAnswers[showId] = nil
            return nil
        }
        return repeated.count >= ProgressManager.repeatLimit ? repeated.showShowProgress : nil
    }

    private func recordAnswer(_ showShowProgress: ShowShowProgress, showId: Int64) {
        stateLock.lock()
        defer { stateLock.unlock() }
        if var repeated = repeatedAnswers[showId],
           Date().timeIntervalSince(repeated.since) < ProgressManager.repeatWindow,
           repeated.showShowProgress.showProgress.hasSameDisplayedProgress(as: showShowProgress.showProgress) {
            repeated.count += 1
            repeatedAnswers[showId] = repeated
        } else {
            repeatedAnswers[showId] = RepeatedAnswer(showShowProgress: showShowProgress, since: Date(), count: 1)
        }
    }

    private func forgetRepeatedAnswer(showId: Int64) {
        stateLock.lock()
        repeatedAnswers[showId] = nil
        stateLock.unlock()
    }

    private func currentAccountGeneration() -> Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        return accountGeneration
    }
}

extension UpNextProgress {
    /// up_next can lag behind /progress for a show just watched. It only decides for a show when the app has no full progress that is as recent.
    func isNewer(than progress: ShowProgress?) -> Bool {
        guard let progress = progress else { return true }
        guard !progress.matches(self), let lastWatchedAt = lastWatchedAt else { return false }
        guard let progressLastWatchedAt = progress.lastWatchedAt else { return true }
        return lastWatchedAt.timeIntervalSince(progressLastWatchedAt) >= 1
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

    /// Same row on screen: same next episode and the same counts. `ShowProgress` equality can't tell, every instance has its own id.
    func hasSameDisplayedProgress(as other: ShowProgress) -> Bool {
        aired == other.aired &&
            completed == other.completed &&
            lastWatchedAt == other.lastWatchedAt &&
            resetAt == other.resetAt &&
            nextEpisodeToWatch?.identifiers == other.nextEpisodeToWatch?.identifiers &&
            lastAiredEpisode?.identifiers == other.lastAiredEpisode?.identifiers &&
            behind == other.behind &&
            leftToWatch == other.leftToWatch &&
            toRewatchCount == other.toRewatchCount &&
            isNeverStartedSummary == other.isNeverStartedSummary
    }

    func matches(_ summary: UpNextProgress) -> Bool {
        aired == summary.aired &&
            completed == summary.completed &&
            isSameMinute(lastWatchedAt, summary.lastWatchedAt) &&
            isSameMinute(resetAt, summary.resetAt)
    }

    /// Progress dates come cut to the minute, while up_next keeps the seconds.
    private func isSameMinute(_ lhs: Date?, _ rhs: Date?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            return true
        case (let lhs?, let rhs?):
            return floor(lhs.timeIntervalSince1970 / 60) == floor(rhs.timeIntervalSince1970 / 60)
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
        // Old summaries could vouch for progress that changed since: until the new read lands, /progress answers.
        upNextSummaries.removeAll()
        upNextGeneration += 1
        let generation = upNextGeneration
        upNextWaiters.append(completion)
        stateLock.unlock()

        syncUpNext(generation: generation)
    }

    func waitForUpNext() async {
        await withCheckedContinuation { continuation in
            waitForUpNext {
                continuation.resume()
            }
        }
    }

    func upNextSummary(showId: Int64) -> UpNextProgress? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return upNextSummaries[showId]
    }

    /// Whether `toWatchProgress()` will answer without asking Trakt. Same checks, without their cache writes or broadcasts.
    func hasLocalToWatchProgress(showId: Int64) -> Bool {
        if cache.value(forKey: showId) != nil {
            return true
        }
        stateLock.lock()
        defer { stateLock.unlock() }
        let summary = upNextSummaries[showId]
        if let saved = savedProgress[showId] {
            if let summary = summary, saved.showProgress.matches(summary) {
                return true
            }
            if summary == nil, let fetchedAt = savedProgressDates[showId],
               Date().timeIntervalSince(fetchedAt) < ProgressManager.recentProgressLifetime {
                return true
            }
        }
        guard let summary = summary else { return false }
        return summary.completed == 0 && summary.aired > 0 && summary.resetAt == nil && summary.nextEpisode != nil
    }

    /// Progress already in memory or saved on disk, without a request or a cache-hit broadcast.
    func knownProgress(showId: Int64) -> ShowProgress? {
        if let cached = cache.value(forKey: showId) {
            return cached.showProgress
        }
        stateLock.lock()
        defer { stateLock.unlock() }
        return savedProgress[showId]?.showProgress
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
        accountGeneration += 1
        upNextGeneration += 1
        upNextState = .idle
        upNextSummaries.removeAll()
        savedProgress.removeAll()
        repeatedAnswers.removeAll()
        savedProgressDates.removeAll()
        let waiters = upNextWaiters
        upNextWaiters.removeAll()
        stateLock.unlock()

        savedProgressQueue.async { [weak self] in
            guard let self = self else { return }
            self.savedProgressWriteWorkItem?.cancel()
            self.savedProgressWriteWorkItem = nil
            TinyStorage.cache.remove(key: ProgressManager.savedProgressKey)
            TinyStorage.cache.remove(key: ProgressManager.savedProgressDatesKey)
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
            let dates = TinyStorage.cache.retrieve(type: [Int64: Date].self, forKey: ProgressManager.savedProgressDatesKey) ?? [:]
            var loaded = [Int64: ShowShowProgress]()
            for entry in entries {
                if let showId = entry.show.identifiers.trakt {
                    loaded[showId] = entry
                }
            }
            self.stateLock.lock()
            // Anything fetched while loading is newer than the disk copy.
            self.savedProgress.merge(loaded) { current, _ in current }
            self.savedProgressDates.merge(dates.filter { loaded[$0.key] != nil }) { current, _ in current }
            self.stateLock.unlock()
        }
    }

    func save(_ showShowProgress: ShowShowProgress, showId: Int64) {
        stateLock.lock()
        savedProgress[showId] = showShowProgress
        savedProgressDates[showId] = Date()
        stateLock.unlock()
        scheduleSavedProgressWrite()
    }

    private func forgetSavedProgress(showId: Int64) {
        stateLock.lock()
        savedProgress.removeValue(forKey: showId)
        savedProgressDates.removeValue(forKey: showId)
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
                let dates = self.savedProgressDates
                self.stateLock.unlock()
                TinyStorage.cache.store(entries, forKey: ProgressManager.savedProgressKey)
                TinyStorage.cache.store(dates, forKey: ProgressManager.savedProgressDatesKey)
            }
            self.savedProgressWriteWorkItem = workItem
            self.savedProgressQueue.asyncAfter(deadline: .now() + 2, execute: workItem)
        }
    }

    /// A saved entry fetched less than `recentProgressLifetime` ago, for a show up_next has nothing on (or hasn't answered yet).
    func recentSavedProgress(showId: Int64) -> ShowProgress? {
        stateLock.lock()
        let saved = savedProgress[showId]
        let fetchedAt = savedProgressDates[showId]
        let summary = upNextSummaries[showId]
        stateLock.unlock()
        guard let saved = saved,
              let fetchedAt = fetchedAt,
              summary == nil,
              Date().timeIntervalSince(fetchedAt) < ProgressManager.recentProgressLifetime else { return nil }
        // A never-started entry has no seasons: it stays out of the cache the show page reads.
        if !saved.showProgress.isNeverStartedSummary {
            cache.setValue(saved, forKey: showId)
            onProgressCacheHitTransmitter.broadcast(saved)
        }
        return saved.showProgress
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

    /// A show up_next lists as never started gets its entry from up_next alone.
    func neverStartedProgress(for show: Show, showId: Int64) async -> ShowProgress? {
        guard let summary = upNextSummary(showId: showId),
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
        save(ShowShowProgress(show: show, showProgress: progress), showId: showId)
        return progress
    }
}

extension ProgressManager {
    /// Waits its turn in the back lane with the progress fetches, so a burst of them can't trip Trakt's rate limit.
    func lastAiredEpisode(showId: Int64) async -> Episode? {
        await withCheckedContinuation { continuation in
            enqueueBack(showId: showId, lastWatchedAt: nil, cancel: { continuation.resume(returning: nil) }) { release in
                TraktAPIProvider.provider.request(.lastEpisode(id: showId),
                                                  callbackQueue: .global(qos: .utility)) { result in
                    let episode = try? result.get().filterSuccessfulStatusCodes().map(Episode.self, using: TraktAPIProvider.decoder)
                    continuation.resume(returning: episode)
                    release()
                }
            }
        }
    }
}

// MARK: - Progress requests

private extension ProgressManager {
    /// Back lane. One fetch per show: every caller asking meanwhile gets the same answer.
    func fetchProgress(for show: Show, showId: Int64, completion: @escaping (ShowProgress?) -> Void) {
        stateLock.lock()
        if progressFetchesInFlight[showId] != nil {
            progressFetchesInFlight[showId]?.append(completion)
            stateLock.unlock()
            return
        }
        progressFetchesInFlight[showId] = [completion]
        let lastWatchedAt = upNextSummaries[showId]?.lastWatchedAt ?? savedProgress[showId]?.showProgress.lastWatchedAt
        stateLock.unlock()

        enqueueBack(showId: showId, lastWatchedAt: lastWatchedAt, cancel: { [weak self] in
            guard let self = self else { return }
            self.completeSharedFetch(showId: showId, progress: nil)
        }) { [weak self] release in
            guard let self = self else { return }
            self.runSharedFetch(for: show, showId: showId, release: release)
        }
    }

    /// Front lane, for the show page. Joins a fetch already queued or running for the show, moving it forward.
    func fetchProgressFirst(for show: Show, showId: Int64, completion: @escaping (ShowProgress?) -> Void) {
        stateLock.lock()
        if progressFetchesInFlight[showId] != nil {
            progressFetchesInFlight[showId]?.append(completion)
            stateLock.unlock()
            promote(showId: showId)
            return
        }
        progressFetchesInFlight[showId] = [completion]
        stateLock.unlock()

        enqueueFront(showId: showId, cancel: { [weak self] in
            guard let self = self else { return }
            self.completeSharedFetch(showId: showId, progress: nil)
        }) { [weak self] release in
            guard let self = self else { return }
            self.runSharedFetch(for: show, showId: showId, release: release)
        }
    }

    /// Front lane, after a user action: the answer must come from after the action, so a fetch already running doesn't count.
    func forceFetchProgress(for show: Show, showId: Int64, completion: @escaping (ShowProgress?) -> Void) {
        // The answer must come from Trakt, even for a show the repeat guard is holding back.
        forgetRepeatedAnswer(showId: showId)
        stateLock.lock()
        if progressFetchesInFlight[showId] != nil, !runningShowFetches.contains(showId) {
            progressFetchesInFlight[showId]?.append(completion)
            stateLock.unlock()
            promote(showId: showId)
            return
        }
        stateLock.unlock()

        enqueueFront(showId: showId, cancel: { completion(nil) }) { [weak self] release in
            guard let self = self else { return }
            self.fetchFullProgress(for: show, showId: showId) { progress in
                completion(progress)
                release()
            }
        }
    }

    private func runSharedFetch(for show: Show, showId: Int64, release: @escaping () -> Void) {
        stateLock.lock()
        runningShowFetches.insert(showId)
        stateLock.unlock()

        fetchFullProgress(for: show, showId: showId) { [weak self] progress in
            guard let self = self else { return }
            self.completeSharedFetch(showId: showId, progress: progress)
            release()
        }
    }

    private func completeSharedFetch(showId: Int64, progress: ShowProgress?) {
        stateLock.lock()
        runningShowFetches.remove(showId)
        let completions = progressFetchesInFlight.removeValue(forKey: showId) ?? []
        stateLock.unlock()
        for completion in completions {
            completion(progress)
        }
    }
}

// MARK: - Show queue

private extension ProgressManager {
    func enqueueFront(showId: Int64, cancel: @escaping () -> Void, start: @escaping (_ release: @escaping () -> Void) -> Void) {
        stateLock.lock()
        frontLaneFetches.append(QueuedShowFetch(showId: showId,
                                                lastWatchedAt: nil,
                                                accountGeneration: accountGeneration,
                                                start: start,
                                                cancel: cancel))
        stateLock.unlock()
        startNextShowFetches()
    }

    func enqueueBack(showId: Int64, lastWatchedAt: Date?, cancel: @escaping () -> Void, start: @escaping (_ release: @escaping () -> Void) -> Void) {
        stateLock.lock()
        backLaneFetches.append(QueuedShowFetch(showId: showId,
                                               lastWatchedAt: lastWatchedAt,
                                               accountGeneration: accountGeneration,
                                               start: start,
                                               cancel: cancel))
        stateLock.unlock()
        startNextShowFetches()
    }

    func promote(showId: Int64) {
        stateLock.lock()
        let promoted = backLaneFetches.filter { $0.showId == showId }
        backLaneFetches.removeAll { $0.showId == showId }
        frontLaneFetches.append(contentsOf: promoted)
        stateLock.unlock()
    }

    func startNextShowFetches() {
        while true {
            stateLock.lock()
            guard showsInFlight < ProgressManager.maxShowsInFlight, let next = dequeueNextShowFetch() else {
                stateLock.unlock()
                return
            }
            guard next.accountGeneration == accountGeneration else {
                stateLock.unlock()
                next.cancel()
                continue
            }
            showsInFlight += 1
            stateLock.unlock()

            var released = false
            let releaseLock = NSLock()
            next.start { [weak self] in
                releaseLock.lock()
                let alreadyReleased = released
                released = true
                releaseLock.unlock()
                guard let self = self, !alreadyReleased else { return }
                self.stateLock.lock()
                self.showsInFlight -= 1
                self.stateLock.unlock()
                self.startNextShowFetches()
            }
        }
    }

    /// Call with `stateLock` held.
    func dequeueNextShowFetch() -> QueuedShowFetch? {
        if !frontLaneFetches.isEmpty {
            return frontLaneFetches.removeFirst()
        }
        guard let index = backLaneFetches.indices.max(by: {
            (backLaneFetches[$0].lastWatchedAt ?? .distantPast) < (backLaneFetches[$1].lastWatchedAt ?? .distantPast)
        }) else { return nil }
        return backLaneFetches.remove(at: index)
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
        ProgressManager.shared.forceFetchProgress(for: show, showId: showId, completion: completion)
    }

    func forceProgress() async -> ShowProgress? {
        await withCheckedContinuation { continuation in
            forceProgress { progress in
                continuation.resume(returning: progress)
            }
        }
    }

    /// `progress(with:)` from the front lane: the user is looking at this show.
    func showPageProgress(with completion: @escaping (_ progress: ShowProgress?) -> Void) {
        guard UserManager.shared.currentUser != nil,
              let show = show,
              let showId = show.identifiers.trakt else {
            completion(nil)
            return
        }

        if let cachedProgress = ProgressManager.shared.cache.value(forKey: showId) {
            onProgressCacheHitTransmitter.broadcast(cachedProgress)
            completion(cachedProgress.showProgress)
            return
        }

        ProgressManager.shared.waitForUpNext {
            if let savedProgress = ProgressManager.shared.currentSavedProgress(showId: showId) {
                completion(savedProgress)
                return
            }
            ProgressManager.shared.fetchProgressFirst(for: show, showId: showId, completion: completion)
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
        if let recentProgress = ProgressManager.shared.recentSavedProgress(showId: showId) {
            print("ProgressCache - Using recent saved progress for \(show.title)")
            return recentProgress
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
