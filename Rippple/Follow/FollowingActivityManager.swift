//
//  FollowingActivityManager.swift
//  Rippple
//
//  Created by Kevin Cador on 02/12/2026.
//  Copyright © Trakt. All rights reserved.
//

import Receiver
import TinyStorage
import UIKit

let (onFollowingActivityChangedTransmitter, onFollowingActivityChangedReceiver) = Receiver<Void>.make(with: .hot)

enum FollowingActivity: Equatable {
    case watching(progress: CGFloat)
    case recent
}

final class FollowingActivityManager {
    static let shared = FollowingActivityManager()

    private static let refreshInterval: TimeInterval = 120
    private static let recentInterval: TimeInterval = 24 * 60 * 60

    private let disposeBag = DisposeBag()

    private var watchingSpans = [String: WatchingSpan]()
    private var lastWatchDates = [String: Date]()
    private var refreshTimer: Timer?
    private var lastRefreshDate: Date?
    /// Counts the sign-outs, so an answer is only kept for the session that asked for it.
    private var sessionCount = 0

    private init() {}

    /// The activity changes every few minutes and a save writes the whole cache again, so saves and removals run here,
    /// in the order they were asked for.
    private let storageQueue = DispatchQueue(label: "tv.trakt.rippple.following-activity-storage", qos: .utility)

    func setup() {
        if let savedActivity = TinyStorage.cache.retrieve(type: SavedActivity.self, forKey: FollowingActivityManager.activityStorageKey) {
            watchingSpans = savedActivity.watchingSpans
            lastWatchDates = savedActivity.lastWatchDates
            DispatchQueue.main.async {
                onFollowingActivityChangedTransmitter.broadcast(())
            }
        }

        FollowManager.shared.onFollowingChangedReceiver.listen { _ in
            DispatchQueue.main.async {
                onFollowingActivityChangedTransmitter.broadcast(())
            }
        }.disposed(by: disposeBag)

        applicationLifecycleReceiver.listen { [weak self] applicationLifecycle in
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                switch applicationLifecycle {
                case .didFinishLaunching, .didBecomeActive:
                    self.startRefreshingIfInForeground()
                case .didEnterBackground:
                    if self.hasForegroundScene == false {
                        self.stopRefreshing()
                    }
                }
            }
        }.disposed(by: disposeBag)

        onSettingsChangedReceiver.listen { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.hasForegroundScene else { return }
                self.refreshIfNeeded()
            }
        }.disposed(by: disposeBag)

        onUserLoggedOutReceiver.listen { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.sessionCount += 1
                self.watchingSpans.removeAll()
                self.lastWatchDates.removeAll()
                self.lastRefreshDate = nil
                self.storageQueue.async {
                    TinyStorage.cache.remove(key: FollowingActivityManager.activityStorageKey)
                }
                onFollowingActivityChangedTransmitter.broadcast(())
            }
        }.disposed(by: disposeBag)

        startRefreshingIfInForeground()
    }

    func activity(for user: User) -> FollowingActivity? {
        let now = Date()
        switch standing(for: user, now: now) {
        case .watching(let span):
            let duration = span.expireDate.timeIntervalSince(span.startDate)
            guard duration > 0 else { return .watching(progress: 0) }
            return .watching(progress: min(max(now.timeIntervalSince(span.startDate) / duration, 0), 1))
        case .recent:
            return .recent
        case nil:
            return nil
        }
    }

    /// People watching now, then the ones who watched in the last day, newest first.
    var activeFollowing: [User] {
        let now = Date()
        return FollowManager.shared.allFollowing
            .compactMap { user in
                standing(for: user, now: now).map { (user: user, standing: $0) }
            }
            .sorted { $0.standing.precedes($1.standing) }
            .map(\.user)
    }

    var orderedFollowing: [User] {
        let active = activeFollowing
        let activeUsers = Set(active)
        return active + FollowManager.shared.allFollowing.filter { activeUsers.contains($0) == false }
    }
}

private extension FollowingActivityManager {
    static let activityStorageKey = "FollowingActivityManager.activity"

    struct WatchingSpan: Codable, Equatable {
        let startDate: Date
        let expireDate: Date
    }

    struct SavedActivity: Codable, Equatable {
        let watchingSpans: [String: WatchingSpan]
        let lastWatchDates: [String: Date]
    }

    enum Standing {
        case watching(WatchingSpan)
        case recent(Date)

        func precedes(_ other: Standing) -> Bool {
            switch (self, other) {
            case (.watching(let span), .watching(let otherSpan)):
                return span.startDate > otherSpan.startDate
            case (.watching, .recent):
                return true
            case (.recent, .watching):
                return false
            case (.recent(let date), .recent(let otherDate)):
                return date > otherDate
            }
        }
    }

    func standing(for user: User, now: Date) -> Standing? {
        let slug = user.slug
        let span = watchingSpans[slug]
        if let span, span.expireDate > now {
            return .watching(span)
        }

        // A watch that ended since the last refresh isn't in the activities yet.
        let lastWatchDate = [lastWatchDates[slug], span?.expireDate].compactMap { $0 }.max()
        guard let lastWatchDate, now.timeIntervalSince(lastWatchDate) < FollowingActivityManager.recentInterval else {
            return nil
        }
        return .recent(lastWatchDate)
    }

    /// Each window reports on its own, a report can land after its window left, and the app can be launched in the
    /// background: polling follows whether a window is in front right now.
    var hasForegroundScene: Bool {
        UIApplication.shared.connectedScenes.contains { scene in
            scene.activationState == .foregroundActive || scene.activationState == .foregroundInactive
        }
    }

    /// The manager keeps the activity fresh on its own while the app is in front: screens only listen for changes.
    func startRefreshingIfInForeground() {
        guard hasForegroundScene else { return }
        refreshIfNeeded()

        guard refreshTimer == nil else { return }
        refreshTimer = Timer.scheduledTimer(withTimeInterval: FollowingActivityManager.refreshInterval, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            self.refresh()
        }
    }

    func stopRefreshing() {
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    func refreshIfNeeded() {
        if let lastRefreshDate, Date().timeIntervalSince(lastRefreshDate) < FollowingActivityManager.refreshInterval {
            return
        }
        refresh()
    }

    func refresh() {
        guard SessionManager.shared.isLoggedOut == false else { return }
        lastRefreshDate = Date()
        let sessionCount = sessionCount

        Task {
            async let watchingEntries: [FollowingWatchingEntry]? = FollowingActivityManager.fetch(.followingWatching)
            async let activityEntries: [FollowingActivityEntry]? = FollowingActivityManager.fetch(.followingActivities)
            let (watching, activities) = await(watchingEntries, activityEntries)

            await MainActor.run {
                self.apply(watchingEntries: watching, activityEntries: activities, sessionCount: sessionCount)
            }
        }
    }

    /// A failed request keeps what the last one returned.
    func apply(watchingEntries: [FollowingWatchingEntry]?, activityEntries: [FollowingActivityEntry]?, sessionCount: Int) {
        guard sessionCount == self.sessionCount, SessionManager.shared.isLoggedOut == false else { return }
        let previousActivity = SavedActivity(watchingSpans: watchingSpans, lastWatchDates: lastWatchDates)

        if let watchingEntries {
            let spans = watchingEntries.compactMap { entry -> (String, WatchingSpan)? in
                guard let slug = entry.user?.slug, let startDate = entry.startDate, let expireDate = entry.expireDate else {
                    return nil
                }
                return (slug, WatchingSpan(startDate: startDate, expireDate: expireDate))
            }
            watchingSpans = Dictionary(spans, uniquingKeysWith: { first, _ in first })
        }

        if let activityEntries {
            let dates = activityEntries.compactMap { entry -> (String, Date)? in
                guard let slug = entry.user?.slug, let activityDate = entry.activityDate else { return nil }
                return (slug, activityDate)
            }
            lastWatchDates = Dictionary(dates, uniquingKeysWith: max)
        }

        let activity = SavedActivity(watchingSpans: watchingSpans, lastWatchDates: lastWatchDates)
        if activity != previousActivity {
            storageQueue.async {
                TinyStorage.cache.store(activity, forKey: FollowingActivityManager.activityStorageKey)
            }
        }

        onFollowingActivityChangedTransmitter.broadcast(())
    }

    static func fetch<Entry: Decodable>(_ service: TraktAPIService) async -> [Entry]? {
        await withCheckedContinuation { continuation in
            TraktAPIProvider.noChacheProvider.request(service,
                                                      callbackQueue: DispatchQueue.global(qos: .utility)) { result in
                do {
                    let response = try result.get().filterSuccessfulStatusCodes()
                    try continuation.resume(returning: response.map([Entry].self, using: TraktAPIProvider.decoder))
                } catch {
                    print("Following activity request failed! \(error)")
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}

private struct FollowingMember: Decodable {
    struct Identifiers: Decodable {
        let slug: String?
    }

    let username: String?
    let ids: Identifiers?

    var slug: String? {
        ids?.slug ?? username?.slugify()
    }
}

private struct FollowingWatchingEntry: Decodable {
    let user: FollowingMember?
    let startDate: Date?
    let expireDate: Date?

    enum CodingKeys: String, CodingKey {
        case user
        case startDate = "started_at"
        case expireDate = "expires_at"
    }
}

private struct FollowingActivityEntry: Decodable {
    let user: FollowingMember?
    let activityDate: Date?

    enum CodingKeys: String, CodingKey {
        case user
        case activityDate = "activity_at"
    }
}
