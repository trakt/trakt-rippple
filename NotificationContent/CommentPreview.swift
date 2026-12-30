//
//  CommentPreview.swift
//  NotificationContent
//
//  Created by Kevin Cador on 16/12/2026.
//  Copyright © Trakt. All rights reserved.
//

import Emoji
import ImageIO
import UIKit

/// What a comment notification expands into: the comment it links to, the comment that one answers, and what they are about.
struct CommentPreview {
    struct Comment: Decodable {
        struct User: Decodable {
            struct Identifiers: Decodable {
                let trakt: Int64
            }

            struct Images: Decodable {
                struct Avatar: Decodable {
                    let full: String
                }

                let avatar: Avatar
            }

            let ids: Identifiers
            let username: String
            let name: String?
            let images: Images?

            /// A private user comes without a name.
            var displayName: String {
                return name.flatMap { $0.isEmpty ? nil : $0 } ?? username
            }

            var avatarURL: URL? {
                return images.flatMap { URL(string: $0.avatar.full) }
            }
        }

        struct GIF: Decodable {
            let url: String
        }

        let identifier: Int64
        let body: String
        let gif: GIF?
        let containsSpoiler: Bool
        let parentIdentifier: Int64
        let createDate: Date
        let userRating: Int?
        let user: User
        let reactions: ReactionSummary?

        enum CodingKeys: String, CodingKey {
            case identifier = "id"
            case body = "comment"
            case gif
            case containsSpoiler = "spoiler"
            case parentIdentifier = "parent_id"
            case createDate = "created_at"
            case userRating = "user_rating"
            case user
            case reactions
        }
    }

    struct Media {
        let title: String
        let subtitle: String
    }

    let comment: Comment
    let parent: Comment?
    let media: Media?
}

// MARK: - Loading

extension CommentPreview {
    /// A preview is given up rather than left waiting on a stalled connection.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 10
        return URLSession(configuration: configuration)
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let string = try decoder.singleValueContainer().decode(String.self)
            return try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(string)
        }
        return decoder
    }()

    static func load(commentId: Int64) async -> CommentPreview? {
        async let mediaItem = get(CommentPreviewMediaItem.self, path: "comments/\(commentId)/item")
        guard let comment = await get(Comment.self, path: "comments/\(commentId)?extended=reactions") else { return nil }
        let parent = comment.parentIdentifier == 0 ? nil : await get(Comment.self, path: "comments/\(comment.parentIdentifier)")
        return await CommentPreview(comment: comment, parent: parent, media: mediaItem?.media)
    }

    /// Comments and what they are about are public, so the client id is enough and the user's session stays with the app.
    private static func get<Response: Decodable>(_ type: Response.Type, path: String) async -> Response? {
        guard let url = URL(string: "\(TraktAPIConfiguration.baseURL)/\(path)") else { return nil }
        var request = URLRequest(url: url)
        request.setValue("2", forHTTPHeaderField: "trakt-api-version")
        request.setValue(TraktAPIConfiguration.clientId, forHTTPHeaderField: "trakt-api-key")

        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? decoder.decode(type, from: data)
    }

    /// The image at `url` decoded no larger than `maxPixelSize`, as an extension has little memory. A GIF gives its first frame.
    static func image(at url: URL, maxPixelSize: Int) async -> UIImage? {
        // Downloaded to a file: a GIF can weigh 15 MB and only its first frame is drawn.
        guard let (fileURL, response) = try? await session.download(from: url) else { return nil }
        defer { try? FileManager.default.removeItem(at: fileURL) }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let source = CGImageSourceCreateWithURL(fileURL as CFURL, nil) else { return nil }

        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: maxPixelSize]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
    }
}

/// What `comments/<id>/item` answers: the movie, show, season, episode or list a comment is on.
private struct CommentPreviewMediaItem: Decodable {
    struct Title: Decodable {
        let title: String
        let year: Int?
    }

    struct Season: Decodable {
        let number: Int
    }

    struct Episode: Decodable {
        let season: Int
        let number: Int
        let title: String?
    }

    struct List: Decodable {
        let name: String
    }

    let movie: Title?
    let show: Title?
    let season: Season?
    let episode: Episode?
    let list: List?

    var media: CommentPreview.Media? {
        if let movie = movie {
            return CommentPreview.Media(title: movie.title,
                                        subtitle: (["Movie"] + [movie.year].compactMap { $0.map(String.init) }).joined(separator: " · "))
        }
        if let list = list {
            return CommentPreview.Media(title: list.name, subtitle: String(localized: "List"))
        }
        guard let show = show else { return nil }

        let subtitle: String
        if let episode = episode {
            let number = String(format: "S%02dE%02d", episode.season, episode.number)
            subtitle = ([number] + [episode.title].compactMap { $0 }).joined(separator: " · ")
        } else if let season = season {
            subtitle = season.number == 0 ? String(localized: "Specials") : String(format: NSLocalizedString("Season %@", comment: ""), "\(season.number)")
        } else {
            subtitle = (["Show"] + [show.year].compactMap { $0.map(String.init) }).joined(separator: " · ")
        }
        return CommentPreview.Media(title: show.title, subtitle: subtitle)
    }
}

// MARK: - Text

extension CommentPreview.Comment {
    /// The comment as the app draws it. The app knows what the user has watched; a notification does not, so every spoiler
    /// stays hidden until `revealsSpoilers`.
    func attributedBody(font: UIFont, color: UIColor, revealsSpoilers: Bool) -> NSAttributedString {
        let markdownParser = SpoilerMarkdownParser(font: font, automaticLinkDetectionEnabled: true)
        markdownParser.color = color
        markdownParser.strike.font = font
        markdownParser.strike.color = color
        markdownParser.strike.strikeColor = color
        markdownParser.highlight.font = font
        markdownParser.highlight.color = color
        markdownParser.highlight.highlightColor = UIColor(asset: .globalTint).withAlphaComponent(0.4)
        markdownParser.mention.font = UIFont(descriptor: font.fontDescriptor.withSymbolicTraits(.traitBold) ?? font.fontDescriptor, size: 0)
        markdownParser.mention.color = color
        for spoiler in [markdownParser.spoiler, markdownParser.allSpoiler, markdownParser.displaySpoiler] {
            spoiler.font = font
            spoiler.color = color
        }

        if revealsSpoilers {
            markdownParser.spoilerStrategy = .showAllSpoilers
        } else if containsSpoiler {
            markdownParser.spoilerStrategy = .hideAllSpoilers
        } else {
            markdownParser.spoilerStrategy = .hideInlineSpoilers
        }
        return markdownParser.parse(body.htmlDecoded.emojiUnescapedString)
    }
}
