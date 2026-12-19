//
//  NotificationArtwork.swift
//  Rippple
//
//  Created by Kevin Cador on 04/12/2026.
//  Copyright © Trakt. All rights reserved.
//

import UIKit
import UserNotifications

enum NotificationArtwork {
    /// On unless turned off, and kept where the notification service extension can read it.
    static var isEnabled: Bool {
        get {
            return UserDefaults(suiteName: "group.tv.trakt.rippple.notificationservice")?.object(forKey: "NotificationArtwork.isEnabled") as? Bool ?? true
        }
        set {
            UserDefaults(suiteName: "group.tv.trakt.rippple.notificationservice")?.set(newValue, forKey: "NotificationArtwork.isEnabled")
        }
    }

    /// A notification goes without art rather than wait on a stalled connection.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 5
        return URLSession(configuration: configuration)
    }()

    private static let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("NotificationArtwork")
    private static let slots = ["thumb", "fanart"]

    private static let downloadsLock = NSLock()
    private static var downloads = [String: Task<String?, Never>]()

    /// Attaches Trakt's titled art of the movie or show a `ripl://movies/<trakt id>` or `ripl://shows/<trakt id>/…` link opens, its fanart
    /// when it has none, and notes the image under `image`, the key a push uses for its own.
    static func attach(to content: UNMutableNotificationContent) async {
        guard isEnabled,
              let link = content.userInfo["link"] as? String,
              let url = cleanLink(link),
              let folder = url.host, folder == "movies" || folder == "shows",
              let traktId = Int64(url.pathComponents.dropFirst().first ?? "") else { return }

        // Notifications for the same title share one download.
        let media = "\(folder)/\(traktId)"
        let download = downloadsLock.withLock { () -> Task<String?, Never> in
            let download = downloads[media] ?? Task {
                let slot = await slotOnDisk(for: media)
                downloadsLock.withLock { downloads[media] = nil }
                return slot
            }
            downloads[media] = download
            return download
        }
        let slot = await download.value

        // An attachment takes the file it is given.
        let attachmentFileURL = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension("jpg")
        guard let slot = slot,
              (try? FileManager.default.copyItem(at: fileURL(for: media, slot: slot), to: attachmentFileURL)) != nil,
              let attachment = try? UNNotificationAttachment(identifier: "artwork", url: attachmentFileURL, options: nil) else { return }

        content.attachments = [attachment]
        content.userInfo["image"] = imageURL(for: media, slot: slot)?.absoluteString
    }

    /// The `ripl://` form of a Trakt or rippple.app link, cleaned as `DeeplinkParser` cleans the links it opens.
    private static func cleanLink(_ link: String) -> URL? {
        let webPrefixes = ["rippple.app/", "www.rippple.app/", "app.trakt.tv/", "trakt.tv/", "www.trakt.tv/"].flatMap { ["https://" + $0, "http://" + $0] }
        let prefixes = webPrefixes + ["ripl://rippple.app/", "ripl://app.trakt.tv/", "ripl://trakt.tv/", "ripl://trakt/"]
        guard let prefix = prefixes.first(where: { link.lowercased().hasPrefix($0) }) else { return URL(string: link) }
        return URL(string: "ripl://" + link.dropFirst(prefix.count))
    }

    /// The image of `media` that is on disk, downloaded when there is none or it is a day old: scheduling the same notifications
    /// again downloads nothing, and Trakt is asked again the next day, as it may have titled art by then.
    private static func slotOnDisk(for media: String) async -> String? {
        let freshSlot = slots.first { slot in
            guard let modified = try? fileURL(for: media, slot: slot).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return false }
            return modified.timeIntervalSinceNow > -24 * 60 * 60
        }
        if let freshSlot = freshSlot { return freshSlot }

        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Notifications can't show WebP.
        for slot in slots {
            guard let imageURL = imageURL(for: media, slot: slot),
                  let (data, response) = try? await session.data(from: imageURL),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let jpegData = UIImage(data: data)?.jpegData(compressionQuality: 0.8),
                  (try? jpegData.write(to: fileURL(for: media, slot: slot), options: .atomic)) != nil else { continue }
            return slot
        }
        return nil
    }

    private static func imageURL(for media: String, slot: String) -> URL? {
        return URL(string: "https://media.trakt.tv/\(media)/medium/\(slot).webp")
    }

    private static func fileURL(for media: String, slot: String) -> URL {
        return directory.appendingPathComponent("\(media.replacingOccurrences(of: "/", with: "-"))-\(slot).jpg")
    }
}

extension UNUserNotificationCenter {
    /// Gives a request that was just added its art once that is ready, unless the request was removed or replaced meanwhile.
    func addArtwork(to request: UNNotificationRequest) {
        Task {
            guard let content = request.content.mutableCopy() as? UNMutableNotificationContent else { return }
            await NotificationArtwork.attach(to: content)
            guard content.attachments.isEmpty == false,
                  await pendingNotificationRequests().contains(request) else { return }
            try? await add(UNNotificationRequest(identifier: request.identifier, content: content, trigger: request.trigger))
        }
    }
}
