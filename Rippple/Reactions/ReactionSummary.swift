//
//  ReactionSummary.swift
//  Rippple
//
//  Created by Kevin Cador on 16/12/2026.
//  Copyright © Trakt. All rights reserved.
//

import Foundation

struct ReactionSummary: Codable {
    let reactionCount: Int
    let userCount: Int
    let distribution: ReactionDistribution

    enum CodingKeys: String, CodingKey {
        case reactionCount = "reaction_count"
        case userCount = "user_count"
        case distribution
    }
}

struct ReactionDistribution: Codable {
    let like: Int
    let dislike: Int
    let love: Int
    let laugh: Int
    let shocked: Int
    let bravo: Int
    let spoiler: Int

    var score: Int {
        // dislike is negative = -1
        // spoiler and shocked are neutral = 0
        return like + love + laugh + bravo - dislike
    }

    /// Returns up to three emojis representing the most common reactions.
    /// Order ties are broken using the fixed priority: 👍👎❤️😂😱👏🫣
    var top3Emojis: String {
        struct ReactionEntry {
            let emoji: String
            let count: Int
            let tieOrder: Int
        }

        // Map each reaction to its emoji and count
        let reactions: [ReactionEntry] = [
            ReactionEntry(emoji: "👍", count: like, tieOrder: 0),
            ReactionEntry(emoji: "👎", count: dislike, tieOrder: 1),
            ReactionEntry(emoji: "❤️", count: love, tieOrder: 2),
            ReactionEntry(emoji: "😂", count: laugh, tieOrder: 3),
            ReactionEntry(emoji: "😱", count: shocked, tieOrder: 4),
            ReactionEntry(emoji: "👏", count: bravo, tieOrder: 5),
            ReactionEntry(emoji: "🫣", count: spoiler, tieOrder: 6)
        ]

        // Sort by count descending, then by fixed tie order
        let sorted = reactions
            .filter { $0.count > 0 }
            .sorted {
                if $0.count != $1.count {
                    return $0.count > $1.count
                } else {
                    return $0.tieOrder < $1.tieOrder
                }
            }

        // Take up to 3 and concatenate emojis
        return sorted.prefix(3).map { $0.emoji }.joined()
    }
}
