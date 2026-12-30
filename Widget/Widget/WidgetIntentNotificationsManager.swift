//
//  WidgetIntentNotificationsManager.swift
//  Rippple
//
//  Created by Kevin Cador on 27/08/2026.
//  Copyright © Trakt. All rights reserved.
//

import Foundation
import UserNotifications

enum WidgetIntentNotificationMetadata {
    static let identifierPrefix = "WidgetIntentAction."

    static func matches(identifier: String) -> Bool {
        identifier.hasPrefix(WidgetIntentNotificationMetadata.identifierPrefix)
    }
}

enum RipppleNotificationUserInfoKey {
    static let isTransient = "is-transient-notification"
}

protocol WidgetIntentNotificationFailureProviding {
    var widgetIntentNotificationFailure: WidgetIntentNotificationsManager.Failure { get }
}

final class WidgetIntentNotificationsManager {
    struct Media {
        let description: String
        let deeplink: URL
    }

    enum Action {
        case checkIn(Media)
        case markWatched(Media)
        case refreshCurrentlyWatching
        case cancelCheckIn(Media?)
    }

    enum Failure {
        case generic
        case checkInAlreadyInProgress
    }

    struct Notification {
        fileprivate let identifier: String
        fileprivate let action: Action
        fileprivate let shouldDeliver: Bool
    }

    static let shared = WidgetIntentNotificationsManager()

    private static let defaults = UserDefaults(suiteName: "group.tv.trakt.rippple")!
    private static let notificationsEnabledKey = "WidgetIntentNotificationsManager.notificationsEnabled"
    private static let widgetReloadDeliveryDelay: TimeInterval = 1.0

    private enum State {
        case loading
        case success
        case failure(Failure)
    }

    private init() {}

    var notificationsEnabled: Bool {
        get {
            WidgetIntentNotificationsManager.defaults.bool(forKey: WidgetIntentNotificationsManager.notificationsEnabledKey)
        }
        set {
            WidgetIntentNotificationsManager.defaults.set(newValue,
                                                          forKey: WidgetIntentNotificationsManager.notificationsEnabledKey)
            WidgetIntentNotificationsManager.defaults.synchronize()
        }
    }

    func start(action: Action) -> Notification {
        let notification = Notification(identifier: "\(WidgetIntentNotificationMetadata.identifierPrefix)\(UUID().uuidString)",
                                        action: action,
                                        shouldDeliver: notificationsEnabled)
        update(notification, state: .loading)
        return notification
    }

    func succeed(_ notification: Notification) {
        // Interactive widgets render after the intent returns, so deliver confirmation just after that handoff.
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: WidgetIntentNotificationsManager.widgetReloadDeliveryDelay,
                                                        repeats: false)
        update(notification, state: .success, trigger: trigger)
    }

    func fail(_ notification: Notification, error: Error) {
        let failure = (error as? WidgetIntentNotificationFailureProviding)?.widgetIntentNotificationFailure ?? .generic
        update(notification, state: .failure(failure))
    }

    private func update(_ notification: Notification,
                        state: State,
                        trigger: UNNotificationTrigger? = nil) {
        switch state {
        case .loading, .success:
            guard notification.shouldDeliver else { return }
        case .failure:
            break
        }

        let content = UNMutableNotificationContent()
        content.title = title(for: notification.action, state: state)
        content.body = body(for: notification.action, state: state)
        content.interruptionLevel = .active

        var userInfo: [AnyHashable: Any] = [RipppleNotificationUserInfoKey.isTransient: true]
        if let media = media(for: notification.action) {
            userInfo["link"] = media.deeplink.absoluteString
        }
        content.userInfo = userInfo

        let request = UNNotificationRequest(identifier: notification.identifier,
                                            content: content,
                                            trigger: trigger)
        UNUserNotificationCenter.current().add(request) { error in
            if let error = error {
                print("Unable to update widget intent notification: \(error)")
            }
        }
    }

    private func title(for action: Action, state: State) -> String {
        switch (action, state) {
        case (.checkIn, .loading):
            return String(localized: "Checking in…")
        case (.checkIn, .success):
            return String(localized: "Checked in")
        case (.checkIn, .failure(.checkInAlreadyInProgress)):
            return String(localized: "You’re already checked in")
        case (.checkIn, .failure(.generic)):
            return String(localized: "Check-in failed")
        case (.markWatched, .loading):
            return String(localized: "Updating history…")
        case (.markWatched, .success):
            return String(localized: "Added to history")
        case (.markWatched, .failure):
            return String(localized: "History update failed")
        case (.refreshCurrentlyWatching, .loading):
            return String(localized: "Refreshing…")
        case (.refreshCurrentlyWatching, .success):
            return String(localized: "Up to date")
        case (.refreshCurrentlyWatching, .failure):
            return String(localized: "Couldn’t refresh")
        case (.cancelCheckIn, .loading):
            return String(localized: "Canceling check-in…")
        case (.cancelCheckIn, .success):
            return String(localized: "Check-in canceled")
        case (.cancelCheckIn, .failure):
            return String(localized: "Couldn’t cancel check-in")
        }
    }

    private func body(for action: Action, state: State) -> String {
        switch (action, state) {
        case (.checkIn(let media), .loading):
            return media.description
        case (.checkIn(let media), .success):
            return String(format: NSLocalizedString("You’re checked in to %@.", comment: ""), "\(media.description)")
        case (.checkIn(let media), .failure(.checkInAlreadyInProgress)):
            return String(format: NSLocalizedString("Open Rippple to cancel your current check-in before checking in to %@.", comment: ""), "\(media.description)")
        case (.checkIn(let media), .failure(.generic)):
            return String(format: NSLocalizedString("Something went wrong while checking in to %@. Open Rippple to try again from the app.", comment: ""), "\(media.description)")
        case (.markWatched(let media), .loading):
            return String(format: NSLocalizedString("Marking %@ as watched.", comment: ""), "\(media.description)")
        case (.markWatched(let media), .success):
            return String(format: NSLocalizedString("%@ is now in your watched history.", comment: ""), "\(media.description)")
        case (.markWatched(let media), .failure):
            return String(format: NSLocalizedString("Something went wrong while adding %@ to your watched history. Open Rippple to try again from the app.", comment: ""), "\(media.description)")
        case (.refreshCurrentlyWatching, .loading):
            return String(localized: "Checking for your latest activity.")
        case (.refreshCurrentlyWatching, .success):
            return String(localized: "Your latest activity is now up to date.")
        case (.refreshCurrentlyWatching, .failure):
            return String(localized: "Something went wrong while refreshing your latest activity. Open Rippple to try again from the app.")
        case (.cancelCheckIn(let media), .loading):
            return media.map { String(format: NSLocalizedString("Canceling your check-in to %@.", comment: ""), "\($0.description)") } ?? String(localized: "Canceling your current check-in.")
        case (.cancelCheckIn(let media), .success):
            return media.map { String(format: NSLocalizedString("Your check-in to %@ has been canceled.", comment: ""), "\($0.description)") } ?? String(localized: "Your check-in has been canceled.")
        case (.cancelCheckIn(let media), .failure):
            return media.map { String(format: NSLocalizedString("Something went wrong while canceling your check-in to %@. Open Rippple to try again from the app.", comment: ""), "\($0.description)") }
                ?? "Something went wrong while canceling your check-in. Open Rippple to try again from the app."
        }
    }

    private func media(for action: Action) -> Media? {
        switch action {
        case .checkIn(let media), .markWatched(let media):
            return media
        case .cancelCheckIn(let media):
            return media
        case .refreshCurrentlyWatching:
            return nil
        }
    }
}
