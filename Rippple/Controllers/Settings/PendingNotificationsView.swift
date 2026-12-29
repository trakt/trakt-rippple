//
//  PendingNotificationsView.swift
//  Rippple
//
//  Created by Kevin Cador on 13/12/2026.
//  Copyright © Trakt. All rights reserved.
//

import Combine
import Receiver
import SwiftUI
import UserNotifications

struct PendingNotificationsView: View {
    @StateObject private var store = PendingNotificationsStore()

    var body: some View {
        RipppleForm {
            Section {
                if store.notifications.isEmpty {
                    ScheduledNotificationEmptyCellView()
                } else {
                    ForEach(store.notifications) { notification in
                        ScheduledNotificationCellView(notification: notification)
                    }
                }
            } footer: {
                Text("Pending local notifications currently scheduled on this device.")
            }
        }
        .onAppear {
            store.refresh()
        }
    }
}

private final class PendingNotificationsStore: ObservableObject {
    @Published private(set) var notifications = [ScheduledNotification]()

    private let disposeBag = DisposeBag()

    private lazy var dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    init() {
        applicationLifecycleReceiver.listen { [weak self] applicationLifecycle in
            guard case .didBecomeActive = applicationLifecycle else { return }
            self?.refresh()
        }.disposed(by: disposeBag)
    }

    func refresh() {
        UNUserNotificationCenter.current().getPendingNotificationRequests { [weak self] pendingNotificationRequests in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.notifications = pendingNotificationRequests
                    .sorted(by: self.isScheduledBefore)
                    .map { self.scheduledNotification(from: $0) }
            }
        }
    }

    private func scheduledNotification(from request: UNNotificationRequest) -> ScheduledNotification {
        let content = request.content

        return ScheduledNotification(identifier: request.identifier,
                                     title: content.title.isEmpty ? String(localized: "New Notification") : content.title,
                                     subtitle: content.subtitle,
                                     body: content.body,
                                     date: dateDescription(for: request))
    }

    private func isScheduledBefore(_ lhs: UNNotificationRequest, _ rhs: UNNotificationRequest) -> Bool {
        let lhsDate = nextTriggerDate(for: lhs) ?? .distantFuture
        let rhsDate = nextTriggerDate(for: rhs) ?? .distantFuture

        if lhsDate != rhsDate {
            return lhsDate < rhsDate
        }

        return lhs.identifier < rhs.identifier
    }

    private func dateDescription(for request: UNNotificationRequest) -> String {
        guard let date = nextTriggerDate(for: request) else {
            if request.trigger == nil {
                return String(localized: "Immediate")
            } else {
                return String(localized: "Unknown")
            }
        }

        return dateFormatter.string(from: date)
    }

    private func nextTriggerDate(for request: UNNotificationRequest) -> Date? {
        if let trigger = request.trigger as? UNCalendarNotificationTrigger {
            return trigger.nextTriggerDate()
        } else if let trigger = request.trigger as? UNTimeIntervalNotificationTrigger {
            return trigger.nextTriggerDate()
        } else {
            return nil
        }
    }
}

private struct ScheduledNotification: Hashable, Identifiable {
    let identifier: String
    let title: String
    let subtitle: String
    let body: String
    let date: String

    var id: String {
        identifier
    }
}

private struct ScheduledNotificationCellView: View {
    let notification: ScheduledNotification

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(notification.title)
                .font(.body.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(nil)

            if notification.subtitle.isEmpty == false {
                Text(notification.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(nil)
            }

            if notification.body.isEmpty == false {
                Text(notification.body)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .lineLimit(nil)
            }

            Text(notification.date)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(nil)
        }
    }
}

private struct ScheduledNotificationEmptyCellView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("No Scheduled Notifications")
                .font(.body.weight(.semibold))
                .foregroundStyle(.primary)
            Text("There are currently no pending local notifications scheduled on this device.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }
}
