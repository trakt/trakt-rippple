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

/// A push about a comment: a reply to it, a reaction to it, or a mention in it.
struct CommentNotification {
    enum Kind: String {
        case reply = "notification.reply"
        case reaction = "notification.reaction"
        case mention = "notification.mention"
    }

    /// Notifications of this category expand into a preview of the comment.
    static let categoryIdentifier = "comment-preview"

    let kind: Kind
    let commentId: Int64

    init?(userInfo: [AnyHashable: Any]) {
        self.init(type: userInfo["type"] as? String, link: userInfo["link"] as? String)
    }

    init?(notification: RipppleNotification) {
        self.init(type: notification.type, link: notification.link)
    }

    private init?(type: String?, link: String?) {
        guard let kind = type.flatMap(Kind.init(rawValue:)), let link = link else { return nil }

        // A web or `ripl://` address of the comment, `…/comments/<id>`.
        let components = link.split(separator: "/")
        guard let index = components.firstIndex(of: "comments"),
              components.indices.contains(index + 1),
              let commentId = Int64(components[index + 1].prefix { ("0"..."9").contains($0) }) else { return nil }

        self.kind = kind
        self.commentId = commentId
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
    /// Trakt's name for what happened, `notification.reply` for one. Notifications kept before it was stored have none.
    let type: String?

    /// iOS puts the sender's name in place of the title.
    var displayTitle: String {
        if let sender = sender { return sender.name }
        return title.isEmpty ? String(localized: "New Notification") : title
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(identifier)
    }

    static func == (lhs: RipppleNotification, rhs: RipppleNotification) -> Bool {
        return lhs.identifier == rhs.identifier
    }
}
