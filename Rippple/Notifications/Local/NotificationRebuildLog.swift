//
//  NotificationRebuildLog.swift
//  Rippple
//
//  Created by Kevin Cador on 07/12/2026.
//  Copyright © Trakt. All rights reserved.
//

import Foundation
import Receiver
import TinyStorage
import UIKit
import UserNotifications

let (onNotificationRebuildLogChangedTransmitter, onNotificationRebuildLogChangedReceiver) = Receiver<[NotificationRebuildRun]>.make(with: .warm(upTo: 1))

struct NotificationRebuildRun: Codable, Hashable, Identifiable {
    enum Action: String, Codable {
        case added
        case skipped
        case removed
        case kept
        case failed
    }

    enum Origin: String, Codable, CaseIterable {
        case foreground
        case background
        case backgroundRefresh
    }

    struct Line: Codable, Hashable {
        let action: Action
        let title: String
        let detail: String
    }

    var id = UUID()
    let scheduler: String
    var note: String?
    var lines = [Line]()
    var pendingCount: Int?
    var date = Date.now
    var lastDate = Date.now
    var origin = Origin.foreground
    var originCounts = [String: Int]()

    var repeatCount: Int {
        return originCounts.values.reduce(0, +)
    }

    init(scheduler: String) {
        self.scheduler = scheduler
    }

    init(scheduler: String, note: String) {
        self.scheduler = scheduler
        self.note = note
    }

    mutating func log(_ action: Action, _ title: String, _ detail: String) {
        lines.append(Line(action: action, title: title, detail: detail))
    }

    func hasSameOutcome(as run: NotificationRebuildRun) -> Bool {
        return scheduler == run.scheduler && note == run.note && lines == run.lines
    }
}

final class NotificationRebuildLog {
    static let shared = NotificationRebuildLog()

    private static let storageKey = "runs"
    private static let maximumRunCount = 200
    static let maximumAgeDays = 3

    private let disposeBag = DisposeBag()
    private let storage = TinyStorage(insideDirectory: URL.cachesDirectory, name: "rippple-notification-rebuild-log")
    private let queue = DispatchQueue(label: "tv.trakt.rippple.notification-rebuild-log", qos: .utility)
    private var runs = [NotificationRebuildRun]()
    private var isBackgroundRefreshRunning = false

    private init() {}

    func setup() {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.runs = self.storage.retrieve(type: [NotificationRebuildRun].self, forKey: NotificationRebuildLog.storageKey) ?? []
            onNotificationRebuildLogChangedTransmitter.broadcast(self.runs)
        }

        onUserLoggedOutReceiver.listen { [weak self] _ in
            guard let self = self else { return }
            self.queue.async { [weak self] in
                guard let self = self else { return }
                self.runs = []
                self.storage.remove(key: NotificationRebuildLog.storageKey)
                onNotificationRebuildLogChangedTransmitter.broadcast([])
            }
        }.disposed(by: disposeBag)
    }

    /// Set on the main queue, behind the rebuilds already recorded: those of a refresh that just ended still count as its own.
    func backgroundRefreshStarted() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.isBackgroundRefreshRunning = true
        }
    }

    func backgroundRefreshFinished() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.isBackgroundRefreshRunning = false
        }
    }

    func record(_ run: NotificationRebuildRun) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            var run = run
            if UIApplication.shared.applicationState != .background {
                run.origin = .foreground
            } else if self.isBackgroundRefreshRunning {
                run.origin = .backgroundRefresh
            } else {
                run.origin = .background
            }
            run.originCounts = [run.origin.rawValue: 1]
            self.queue.async { [weak self] in
                guard let self = self else { return }
                self.append(run)
            }
        }
    }

    private func append(_ run: NotificationRebuildRun) {
        // A rebuild that changes nothing only counts on the last run of its scheduler, so days of history fit.
        if let index = runs.lastIndex(where: { $0.scheduler == run.scheduler }), runs[index].hasSameOutcome(as: run) {
            var repeatedRun = runs.remove(at: index)
            repeatedRun.lastDate = run.date
            repeatedRun.pendingCount = run.pendingCount
            repeatedRun.origin = run.origin
            repeatedRun.originCounts[run.origin.rawValue, default: 0] += 1
            runs.append(repeatedRun)
        } else {
            runs.append(run)
        }

        let oldestDate = Calendar.current.date(byAdding: .day, value: -NotificationRebuildLog.maximumAgeDays, to: .now) ?? .distantPast
        runs.removeAll { $0.lastDate < oldestDate }
        runs = Array(runs.suffix(NotificationRebuildLog.maximumRunCount))

        storage.store(runs, forKey: NotificationRebuildLog.storageKey)
        onNotificationRebuildLogChangedTransmitter.broadcast(runs)
    }
}

enum LocalNotificationSchedule {
    static let lookaheadDays = 7
    static let maximumCount = 20

    static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    @MainActor
    static var incompleteShowInputsReason: String? {
        if EpisodeToWatchManager.shared.sourceRefreshFailed {
            return String(localized: "The last To Watch refresh was incomplete")
        }
        if WatchlistManager.shared.hasLoaded == false {
            return String(localized: "The watchlist has not loaded yet")
        }
        return nil
    }

    @MainActor
    static var incompleteMovieInputsReason: String? {
        if MovieToWatchManager.shared.isFirstLoad {
            return String(localized: "To Watch has not loaded yet")
        }
        if MovieToWatchManager.shared.lastRefreshFailed {
            return String(localized: "The last To Watch refresh was incomplete")
        }
        if WatchlistManager.shared.hasLoaded == false {
            return String(localized: "The watchlist has not loaded yet")
        }
        return nil
    }
}

extension UNNotificationRequest {
    var calendarTriggerDate: Date? {
        return (trigger as? UNCalendarNotificationTrigger)?.nextTriggerDate()
    }
}

extension UNUserNotificationCenter {
    /// Adds before removing, and removes nothing when `incompleteInputsReason` is set or an add failed: a rebuild from partial data,
    /// or one cut short, never leaves fewer notifications than before. Returns nil when the task was cancelled.
    func replacePendingNotifications(withIdentifierPrefix identifierPrefix: String,
                                     with candidates: [UNNotificationRequest],
                                     incompleteInputsReason: String?,
                                     run: inout NotificationRebuildRun) async -> [UNNotificationRequest]? {
        let latestTriggerDate = Calendar.current.date(byAdding: .day, value: LocalNotificationSchedule.lookaheadDays, to: .now) ?? .now
        let datedCandidates = candidates.compactMap { candidate -> (request: UNNotificationRequest, triggerDate: Date)? in
            guard let triggerDate = candidate.calendarTriggerDate else { return nil }
            return (candidate, triggerDate)
        }.sorted { $0.triggerDate < $1.triggerDate }

        var requests = [UNNotificationRequest]()
        for candidate in datedCandidates {
            if candidate.triggerDate > latestTriggerDate {
                run.log(.skipped, candidate.request.content.body, "More than \(LocalNotificationSchedule.lookaheadDays) days away")
            } else if requests.count == LocalNotificationSchedule.maximumCount {
                run.log(.skipped, candidate.request.content.body, "Over the limit of \(LocalNotificationSchedule.maximumCount), the soonest come first")
            } else {
                requests.append(candidate.request)
            }
        }

        var failedToAddRequest = false
        for request in requests {
            if Task.isCancelled { return nil }
            do {
                try await add(request)
                run.log(.added, request.content.body, request.calendarTriggerDate.map { LocalNotificationSchedule.dateFormatter.string(from: $0) } ?? "")
                addArtwork(to: request)
            } catch {
                failedToAddRequest = true
                run.log(.failed, request.content.body, error.localizedDescription)
            }
        }

        if Task.isCancelled { return nil }
        let pendingRequests = await pendingNotificationRequests()
        if Task.isCancelled { return nil }

        let requestedIdentifiers = Set(requests.map(\.identifier))
        let leftoverRequests = pendingRequests.filter {
            $0.identifier.hasPrefix(identifierPrefix) && requestedIdentifiers.contains($0.identifier) == false
        }

        if let keptReason = failedToAddRequest ? "A notification could not be added" : incompleteInputsReason {
            for request in leftoverRequests {
                run.log(.kept, request.content.body, keptReason)
            }
            run.pendingCount = pendingRequests.count
            return pendingRequests.filter { $0.identifier.hasPrefix(identifierPrefix) }
        }

        for request in leftoverRequests {
            run.log(.removed, request.content.body, request.calendarTriggerDate.map { "Was due \(LocalNotificationSchedule.dateFormatter.string(from: $0))" } ?? "")
        }
        removePendingNotificationRequests(withIdentifiers: leftoverRequests.map(\.identifier))
        run.pendingCount = pendingRequests.count - leftoverRequests.count
        return requests
    }
}
