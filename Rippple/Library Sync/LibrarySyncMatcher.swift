#if targetEnvironment(macCatalyst)
import Foundation
import Moya

/// Resolves a parsed file name to Trakt movies or episodes. A title has to match exactly once: an uncertain file is
/// reported, never guessed, because a wrong match would add the wrong item to the Library.
@MainActor
final class LibrarySyncMatcher {
    enum Outcome {
        case matched([LibrarySyncMedia])
        case notFound(String)
    }

    private struct ShowKey: Hashable {
        let title: String
        let year: Int?
        let country: String?
    }

    private enum ShowLookup {
        case show(Show)
        case notFound(String)
    }

    private static let aliasLookupLimit = 5
    private static let episodesRefreshInterval: TimeInterval = 600

    private var shows = [ShowKey: ShowLookup]()
    private var episodes = [Int64: [Int: [Int: Episode]]]()
    private var episodesFetchedAt = [Int64: Date]()

    func reset() {
        shows.removeAll()
        episodes.removeAll()
        episodesFetchedAt.removeAll()
    }

    func match(_ parsed: LibrarySyncParsedName) async throws -> Outcome {
        guard parsed.isEpisode, let season = parsed.season else {
            return try await matchMovie(parsed) ?? .notFound("No movie named “\(parsed.title)” on Trakt.")
        }
        let key = ShowKey(title: LibrarySyncMatcher.normalized(parsed.title), year: parsed.year, country: parsed.country)
        let lookup: ShowLookup
        if let cached = shows[key] {
            lookup = cached
        } else {
            lookup = try await findShow(parsed)
            shows[key] = lookup
        }
        switch lookup {
        case .notFound(let reason):
            return .notFound(reason)
        case .show(let show):
            guard let showID = show.identifiers.trakt else {
                return .notFound("Trakt returned “\(show.title)” without an id.")
            }
            var seasons = try await showEpisodes(showID: showID)
            // A new episode may have been published since the show was read.
            if parsed.episodes.contains(where: { seasons[season]?[$0] == nil }), let fetchedAt = episodesFetchedAt[showID], Date().timeIntervalSince(fetchedAt) > LibrarySyncMatcher.episodesRefreshInterval {
                episodes[showID] = nil
                seasons = try await showEpisodes(showID: showID)
            }
            var media = [LibrarySyncMedia]()
            for number in parsed.episodes {
                guard let episode = seasons[season]?[number], let episodeID = episode.identifiers.trakt else {
                    return .notFound("“\(show.title)” has no season \(season) episode \(number) on Trakt.")
                }
                let code = String(format: "S%02dE%02d", season, number)
                let title = [show.title, code, episode.title].compactMap { $0 }.joined(separator: " · ")
                media.append(LibrarySyncMedia(type: .episode, traktID: episodeID, title: title))
            }
            return .matched(media)
        }
    }

    // MARK: - Movies

    /// Nil when no movie has that title at all.
    private func matchMovie(_ parsed: LibrarySyncParsedName) async throws -> Outcome? {
        let results = try await LibrarySyncMatcher.request(.search(type: .movie, query: parsed.title), as: [TraktSearchResult].self)
        var candidates = try await titled(results.compactMap(\.movie), type: .movie, parsed: parsed, id: { $0.identifiers.trakt }, titles: { [$0.officialTitle, $0.originalTitle] }, year: { $0.releaseYear })
        guard !candidates.isEmpty else { return nil }
        if let year = parsed.year {
            candidates = candidates.filter { movie in movie.releaseYear.map { abs($0 - year) <= 1 } ?? false }
            if let exact = candidates.first(where: { $0.releaseYear == year }), candidates.filter({ $0.releaseYear == year }).count == 1 {
                candidates = [exact]
            }
            guard !candidates.isEmpty else {
                return .notFound("No movie named “\(parsed.title)” from \(year) on Trakt.")
            }
        }
        candidates = LibrarySyncMatcher.narrowed(candidates) { $0.votes }
        guard candidates.count == 1, let movie = candidates.first, let movieID = movie.identifiers.trakt else {
            return .notFound("Several movies are named “\(parsed.title)”. Add the year to the file name.")
        }
        let title = movie.releaseYear.map { "\(movie.title) (\($0))" } ?? movie.title
        return .matched([LibrarySyncMedia(type: .movie, traktID: movieID, title: title)])
    }

    // MARK: - Shows

    private func findShow(_ parsed: LibrarySyncParsedName) async throws -> ShowLookup {
        let results = try await LibrarySyncMatcher.request(.search(type: .show, query: parsed.title), as: [TraktSearchResult].self)
        var candidates = try await titled(results.compactMap(\.show), type: .show, parsed: parsed, id: { $0.identifiers.trakt }, titles: { [$0.officialTitle, $0.originalTitle] }, year: { $0.releaseYear })
        guard !candidates.isEmpty else {
            return .notFound("No show named “\(parsed.title)” on Trakt.")
        }
        if let year = parsed.year {
            candidates = candidates.filter { show in show.releaseYear.map { abs($0 - year) <= 1 } ?? false }
            guard !candidates.isEmpty else {
                return .notFound("No show named “\(parsed.title)” from \(year) on Trakt.")
            }
        }
        if let country = parsed.country {
            let code = country == "uk" ? "gb" : country
            candidates = candidates.filter { $0.country?.lowercased() == code }
            guard !candidates.isEmpty else {
                return .notFound("No show named “\(parsed.title)” from \(country.uppercased()) on Trakt.")
            }
        }
        candidates = LibrarySyncMatcher.narrowed(candidates) { $0.votes }
        guard candidates.count == 1, let show = candidates.first else {
            return .notFound("Several shows are named “\(parsed.title)”. Add the year to the file name.")
        }
        return .show(show)
    }

    /// The results whose title is the parsed one. When none is, release names often use an alternative title, so the
    /// first results are checked against the aliases Trakt keeps for them.
    private func titled<T>(_ results: [T], type: SearchType, parsed: LibrarySyncParsedName, id: (T) -> Int64?, titles: (T) -> [String?], year: (T) -> Int?) async throws -> [T] {
        let accepted = LibrarySyncMatcher.acceptedTitles(for: parsed)
        var seen = Set<Int64>()
        let unique = results.filter { result in id(result).map { seen.insert($0).inserted } ?? false }
        let exact = unique.filter { LibrarySyncMatcher.matches(titles($0), accepted: accepted) }
        guard exact.isEmpty else { return exact }
        let pool = unique.filter { result in
            guard let wanted = parsed.year else { return true }
            return year(result).map { abs($0 - wanted) <= 1 } ?? false
        }
        var aliased = [T]()
        var contained = [T]()
        let name = LibrarySyncMatcher.normalized(parsed.title)
        for result in pool.prefix(LibrarySyncMatcher.aliasLookupLimit) {
            guard let resultID = id(result) else { continue }
            let aliases = try await LibrarySyncMatcher.request(.aliases(type: type, id: resultID), as: [TitleAlias].self).map(\.title)
            if LibrarySyncMatcher.matches(aliases, accepted: accepted) {
                aliased.append(result)
            } else if parsed.year != nil, year(result) == parsed.year, (titles(result) + aliases).contains(where: { LibrarySyncMatcher.isMostly($0, of: name) }) {
                contained.append(result)
            }
        }
        // A release can prefix a franchise: "Avatar The Legend of Aang…" for "The Legend of Aang…". Taken only with the
        // exact year and when a single result fits.
        return aliased.isEmpty && contained.count == 1 ? contained : aliased
    }

    private func showEpisodes(showID: Int64) async throws -> [Int: [Int: Episode]] {
        if let cached = episodes[showID] { return cached }
        let seasons = try await LibrarySyncMatcher.request(.seasons(id: showID), as: [Season].self)
        var bySeason = [Int: [Int: Episode]]()
        for season in seasons {
            for episode in season.episodes ?? [] {
                bySeason[season.number, default: [:]][episode.number] = episode
            }
        }
        episodes[showID] = bySeason
        episodesFetchedAt[showID] = Date()
        return bySeason
    }

    // MARK: - Titles

    /// Trakt keeps a year or country in some titles, such as "Castle (2009)".
    private static func acceptedTitles(for parsed: LibrarySyncParsedName) -> Set<String> {
        var titles = [parsed.title]
        if let year = parsed.year { titles.append("\(parsed.title) \(year)") }
        if let country = parsed.country { titles.append("\(parsed.title) \(country)") }
        return Set(titles.map { LibrarySyncMatcher.normalized($0) })
    }

    private static func isMostly(_ title: String?, of name: String) -> Bool {
        guard let title = title.map({ LibrarySyncMatcher.normalized($0) }), !title.isEmpty else { return false }
        return name.contains(title) && Double(title.count) >= Double(name.count) * 0.6
    }

    /// Same title and year: a result is taken only when it is far better known than the others.
    private static func narrowed<T>(_ candidates: [T], votes: (T) -> Int?) -> [T] {
        guard candidates.count > 1 else { return candidates }
        let ranked = candidates.sorted { (votes($0) ?? 0) > (votes($1) ?? 0) }
        let best = votes(ranked[0]) ?? 0
        let next = votes(ranked[1]) ?? 0
        return best >= 100 && best >= next * 10 ? [ranked[0]] : candidates
    }

    private static func matches(_ titles: [String?], accepted: Set<String>) -> Bool {
        titles.contains { title in title.map { accepted.contains(LibrarySyncMatcher.normalized($0)) } ?? false }
    }

    /// "Minions Monsters" has to equal "Minions & Monsters", and "coeur" has to equal "cœur".
    private static func normalized(_ title: String) -> String {
        let folded = title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .replacingOccurrences(of: "œ", with: "oe")
            .replacingOccurrences(of: "æ", with: "ae")
        let words = folded.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        let significant = words.filter { $0 != "and" }
        return (significant.isEmpty ? words : significant).joined()
    }

    // MARK: - Requests

    static func request<T: Decodable>(_ target: TraktAPIService, as type: T.Type, provider: MoyaProvider<TraktAPIService> = TraktAPIProvider.provider) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            provider.request(target, callbackQueue: DispatchQueue.global(qos: .utility)) { result in
                switch result {
                case .success(let moyaResponse):
                    do {
                        let response = try moyaResponse.filterSuccessfulStatusCodes()
                        try continuation.resume(returning: response.map(type, using: TraktAPIProvider.decoder))
                    } catch {
                        continuation.resume(throwing: error)
                    }
                case .failure(let error):
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    @discardableResult
    static func send(_ target: TraktAPIService) async throws -> CollectionSyncResult? {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<CollectionSyncResult?, Error>) in
            TraktAPIProvider.provider.request(target, callbackQueue: DispatchQueue.global(qos: .utility)) { result in
                switch result {
                case .success(let moyaResponse):
                    do {
                        let response = try moyaResponse.filterSuccessfulStatusCodes()
                        continuation.resume(returning: try? response.map(CollectionSyncResult.self, using: TraktAPIProvider.decoder))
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
#endif
