//
//  TraktAPIProvider+UpNext.swift
//  Rippple
//
//  Created by Kevin Cador on 09/12/2026.
//  Copyright © Trakt. All rights reserved.
//

import Foundation
import Moya

/// One show's progress as `sync/progress/up_next_nitro` reports it: counts and dates, no seasons.
struct UpNextProgress {
    let aired: Int
    let completed: Int
    let lastWatchedAt: Date?
    let resetAt: Date?
    let nextEpisode: Episode?
    let lastEpisode: Episode?

    /// up_next points back to a skipped episode, where /progress looks after the last one watched: the two disagree on what's next.
    var nextEpisodeIsBeforeLastWatched: Bool {
        guard let nextEpisode = nextEpisode, let lastEpisode = lastEpisode else { return false }
        return (nextEpisode.season, nextEpisode.number) < (lastEpisode.season, lastEpisode.number)
    }
}

struct UpNextEntry: Decodable {
    let showId: Int64
    let progress: UpNextProgress

    private enum CodingKeys: String, CodingKey {
        case show
        case progress
    }

    private enum ShowKeys: String, CodingKey {
        case ids
    }

    private enum ProgressKeys: String, CodingKey {
        case aired
        case completed
        case lastWatchedAt = "last_watched_at"
        case resetAt = "reset_at"
        case nextEpisode = "next_episode"
        case lastEpisode = "last_episode"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let ids = try container.nestedContainer(keyedBy: ShowKeys.self, forKey: .show).decode(Identifiers.self, forKey: .ids)
        guard let showId = ids.trakt else {
            throw DecodingError.dataCorruptedError(forKey: .show, in: container, debugDescription: "Show without a Trakt id")
        }
        self.showId = showId

        let progress = try container.nestedContainer(keyedBy: ProgressKeys.self, forKey: .progress)
        // A field that fails to decode only costs this show its shortcut: it falls back to /progress.
        self.progress = try UpNextProgress(aired: progress.decode(Int.self, forKey: .aired),
                                           completed: progress.decode(Int.self, forKey: .completed),
                                           lastWatchedAt: try? progress.decodeIfPresent(Date.self, forKey: .lastWatchedAt),
                                           resetAt: try? progress.decodeIfPresent(Date.self, forKey: .resetAt),
                                           nextEpisode: try? progress.decodeIfPresent(Episode.self, forKey: .nextEpisode),
                                           lastEpisode: try? progress.decodeIfPresent(Episode.self, forKey: .lastEpisode))
    }
}

/// Drops an entry that doesn't decode instead of failing the whole page.
private struct FailableUpNextEntry: Decodable {
    let entry: UpNextEntry?

    init(from decoder: Decoder) throws {
        entry = try? UpNextEntry(from: decoder)
    }
}

extension TraktAPIProvider {
    private static let upNextPageLimit = 250
    private static let upNextMaxPages = 20

    static func fetchUpNextProgress(completion: @escaping (Result<[Int64: UpNextProgress], Error>) -> Void) {
        _Concurrency.Task {
            do {
                try await completion(.success(fetchUpNextProgressAsync()))
            } catch {
                completion(.failure(error))
            }
        }
    }

    /// The in-progress and never-started shows (`all`) plus the completed ones (`completed`): every show up_next knows.
    private static func fetchUpNextProgressAsync() async throws -> [Int64: UpNextProgress] {
        var summaries = [Int64: UpNextProgress]()
        for intent in ["all", "completed"] {
            for entry in try await fetchAllUpNextEntries(intent: intent) {
                summaries[entry.showId] = entry.progress
            }
        }
        return summaries
    }

    private static func fetchAllUpNextEntries(intent: String) async throws -> [UpNextEntry] {
        var entries = [UpNextEntry]()
        // The pagination headers are wrong on this route (a fixed item count), so page until a page comes back short.
        for page in 1...upNextMaxPages {
            let pageEntries = try await fetchUpNextPage(intent: intent, page: page)
            entries.append(contentsOf: pageEntries.compactMap(\.entry))
            // Rows that didn't decode still count, or one bad row would end paging early.
            if pageEntries.count < upNextPageLimit { break }
        }
        return entries
    }

    private static func fetchUpNextPage(intent: String, page: Int) async throws -> [FailableUpNextEntry] {
        return try await withCheckedThrowingContinuation { continuation in
            TraktAPIProvider.noChacheProvider.request(.upNextNitro(intent: intent, page: page, limit: upNextPageLimit),
                                                      callbackQueue: DispatchQueue.global(qos: .utility)) { result in
                switch result {
                case .success(let moyaResponse):
                    do {
                        let response = try moyaResponse.filterSuccessfulStatusCodes()
                        let entries = try response.map([FailableUpNextEntry].self, using: TraktAPIProvider.decoder)
                        continuation.resume(returning: entries)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                case .failure(let error):
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
