//
//  NotificationService.swift
//  NotificationService
//
//  Created by Kevin Cador on 28/04/2023.
//  Copyright © Trakt. All rights reserved.
//

import Intents
import UIKit
import UserNotifications

/// Shows who a notification is from: their avatar takes the place of the app icon and their name becomes the title.
private extension NotificationSender {
    /// A notification goes without the avatar rather than wait on a stalled connection.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 5
        return URLSession(configuration: configuration)
    }()

    /// The content with this user as its sender, or nil when their avatar can't be had.
    func content(from content: UNNotificationContent) async -> UNNotificationContent? {
        guard let avatarURL = avatarURL,
              let (avatarData, response) = try? await NotificationSender.session.data(from: avatarURL),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let pngData = UIImage(data: avatarData)?.pngData() else { return nil }

        let sender = INPerson(personHandle: INPersonHandle(value: username, type: .unknown),
                              nameComponents: nil,
                              displayName: name,
                              image: INImage(imageData: pngData),
                              contactIdentifier: nil,
                              customIdentifier: String(traktId))
        let intent = INSendMessageIntent(recipients: nil,
                                         outgoingMessageType: .outgoingMessageText,
                                         content: content.body,
                                         speakableGroupName: nil,
                                         conversationIdentifier: content.threadIdentifier,
                                         serviceName: nil,
                                         sender: sender,
                                         attachments: nil)
        let interaction = INInteraction(intent: intent, response: nil)
        interaction.direction = .incoming
        try? await interaction.donate()

        return try? content.updating(from: intent)
    }
}

class NotificationService: UNNotificationServiceExtension {
    var contentHandler: ((UNNotificationContent) -> Void)?
    var bestAttemptContent: UNMutableNotificationContent?

    override func didReceive(_ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        self.contentHandler = contentHandler
        guard let bestAttemptContent = request.content.mutableCopy() as? UNMutableNotificationContent else {
            contentHandler(request.content)
            return
        }
        self.bestAttemptContent = bestAttemptContent

        if CommentNotification(userInfo: bestAttemptContent.userInfo) != nil {
            bestAttemptContent.categoryIdentifier = CommentNotification.categoryIdentifier
        }

        do {
            if let link = bestAttemptContent.userInfo["image"] as? String,
               let url = URL(string: link),
               let data = NSData(contentsOf: url) as? Data,
               let image = UIImage(data: data),
               let pngData = image.pngData() {
                let localURL = URL(fileURLWithPath: NSTemporaryDirectory())
                    .appendingPathComponent(UUID().uuidString)
                    .appendingPathExtension("png")

                try pngData.write(to: localURL)

                let attachment = try UNNotificationAttachment(identifier: "image", url: localURL, options: [:])
                bestAttemptContent.attachments = [attachment]
            }
        } catch {
            print(error)
        }

        Task {
            if bestAttemptContent.attachments.isEmpty {
                await NotificationArtwork.attach(to: bestAttemptContent)
            }
            let sender = NotificationSender(userInfo: bestAttemptContent.userInfo)
            let content = await sender?.content(from: bestAttemptContent) ?? bestAttemptContent

            guard let encodedData = UserDefaults(suiteName: "group.tv.trakt.rippple.notificationservice")?.object(forKey: "NotificationCenterManager.notifications") as? Data else {
                contentHandler(content)
                return
            }

            guard var notifications = try? JSONDecoder().decode([RipppleNotification].self, from: encodedData) else {
                contentHandler(content)
                return
            }

            let newNotification = RipppleNotification(identifier: request.identifier,
                                                      title: bestAttemptContent.title,
                                                      subtitle: bestAttemptContent.subtitle,
                                                      body: bestAttemptContent.body,
                                                      date: Date.now,
                                                      link: (bestAttemptContent.userInfo["link"] as? String) ?? nil,
                                                      image: bestAttemptContent.attachments.isEmpty ? nil : bestAttemptContent.userInfo["image"] as? String,
                                                      versionToCheck: (bestAttemptContent.userInfo["version-check"] as? Int) ?? nil,
                                                      sender: sender,
                                                      type: bestAttemptContent.userInfo["type"] as? String)

            if notifications.contains(newNotification) {
                notifications.removeAll { $0.identifier == newNotification.identifier }
                notifications.append(newNotification)
            } else {
                notifications.append(newNotification)
            }

            if let encoded = try? JSONEncoder().encode(notifications) {
                UserDefaults(suiteName: "group.tv.trakt.rippple.notificationservice")?.set(encoded, forKey: "NotificationCenterManager.notifications")
                UserDefaults(suiteName: "group.tv.trakt.rippple.notificationservice")?.set(true, forKey: "NotificationCenterManager.notificationsReceived")
                UserDefaults(suiteName: "group.tv.trakt.rippple.notificationservice")?.synchronize()
            }

            contentHandler(content)
        }
    }

    override func serviceExtensionTimeWillExpire() {
        // Called just before the extension will be terminated by the system.
        // Use this as an opportunity to deliver your "best attempt" at modified content, otherwise the original push payload will be used.
        guard let bestAttemptContent = bestAttemptContent, let contentHandler = contentHandler else {
            return
        }
        contentHandler(bestAttemptContent)
    }
}
