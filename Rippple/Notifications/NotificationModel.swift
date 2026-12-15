//
//  NotificationModel.swift
//  Rippple
//
//  Created by Kevin Cador on 28/04/2023.
//  Copyright © Trakt. All rights reserved.
//

import Foundation

/// The Trakt user a push names under `data.user`.
struct NotificationSender: Codable {
    let traktId: Int64
    let username: String
    let name: String

    var avatarURL: URL? {
        return URL(string: "https://media.trakt.tv/users/\(traktId)/avatar.webp")
    }

    init?(userInfo: [AnyHashable: Any]) {
        guard let data = userInfo["data"] as? [String: Any],
              let user = data["user"] as? [String: Any],
              let traktId = ((user["ids"] as? [String: Any])?["trakt"] as? NSNumber)?.int64Value,
              let username = user["username"] as? String else { return nil }

        self.traktId = traktId
        self.username = username
        // A private user comes without a name.
        name = (user["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? username
    }
}

struct RipppleNotification: Encodable, Decodable, Hashable, Equatable {
    let identifier: String
    let title: String
    let subtitle: String
    let body: String
    let date: Date
    let link: String?
    let image: String?
    let versionToCheck: Int?
    let sender: NotificationSender?

    /// iOS puts the sender's name in place of the title.
    var displayTitle: String {
        if let sender = sender { return sender.name }
        return title.isEmpty ? "New Notification" : title
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(identifier)
    }

    static func == (lhs: RipppleNotification, rhs: RipppleNotification) -> Bool {
        return lhs.identifier == rhs.identifier
    }
}
