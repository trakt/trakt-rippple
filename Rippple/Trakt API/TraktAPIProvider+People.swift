//
//  TraktAPIProvider+People.swift
//  Rippple
//
//  Created by Kevin Cador on 10/12/2026.
//  Copyright © Trakt. All rights reserved.
//

import Foundation
import Moya

extension TraktAPIProvider {
    static func fetchAllPersonShowEpisodes(personId: Int64, showId: Int64, extended: Extended? = nil) async throws -> [PersonShowEpisode] {
        var pageInfo = PageInfo.firstPage(with: 250)
        var episodes = [PersonShowEpisode]()

        while true {
            let (items, nextPage) = try await fetchPersonShowEpisodesPage(personId: personId,
                                                                          showId: showId,
                                                                          pageInfo: pageInfo,
                                                                          extended: extended)
            episodes.append(contentsOf: items)

            guard let nextPage = nextPage, nextPage.page <= nextPage.pageCount else {
                return episodes
            }

            pageInfo = nextPage
        }
    }

    private static func fetchPersonShowEpisodesPage(personId: Int64,
                                                    showId: Int64,
                                                    pageInfo: PageInfo,
                                                    extended: Extended?) async throws -> ([PersonShowEpisode], PageInfo?) {
        return try await withCheckedThrowingContinuation { continuation in
            TraktAPIProvider.provider.request(.personShowEpisodes(id: personId, showId: showId, pageInfo: pageInfo, extended: extended),
                                              callbackQueue: DispatchQueue.global(qos: .userInitiated)) { result in
                switch result {
                case .success(let moyaResponse):
                    do {
                        let response = try moyaResponse.filterSuccessfulStatusCodes()
                        let items = try response.map([PersonShowEpisode].self, using: TraktAPIProvider.decoder)
                        let nextPage = response.response.flatMap { PageInfo(headers: $0.allHeaderFields)?.nextPage }
                        continuation.resume(returning: (items, nextPage))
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
