#if targetEnvironment(macCatalyst)
import Foundation

struct LibrarySyncParsedName: Equatable {
    let title: String
    let year: Int?
    /// A trailing country tag such as the "US" in "The Office US".
    let country: String?
    let season: Int?
    let episodes: [Int]
    let quality: CollectionSyncItems.Metadata

    var isEpisode: Bool {
        season != nil && !episodes.isEmpty
    }
}

/// Reads a release-style file name into a title and, for episodes, a season and episode numbers.
/// The markers come from parse-torrent-name (MIT), see THIRD_PARTY_NOTICES.md.
enum LibrarySyncFileNameParser {
    private struct EpisodeMarker {
        let range: NSRange
        let season: Int
        let episodes: [Int]
    }

    private static let websiteExpression = expression(#"^\s*\[[^\]]*\]\s*"#)
    private static let seasonEpisodeExpression = expression(#"(?<![a-z0-9])s(\d{1,2})[ ._-]?e(\d{1,3})((?:-?e\d{1,3})*)(?!\d)"#)
    private static let crossExpression = expression(#"(?<![a-z0-9])(\d{1,2})x(\d{2,3})(?![a-z0-9])"#)
    private static let wordedExpression = expression(#"(?<![a-z0-9])season[ ._-]?(\d{1,2})[ ._-]*episode[ ._-]?(\d{1,3})(?!\d)"#)
    private static let followingEpisodeExpression = expression(#"(-?)e(\d{1,3})"#)
    private static let yearExpression = expression(#"(?<![a-z0-9])[\[\(]?((?:19|20)\d{2})[\]\)]?(?![a-z0-9])"#)
    private static let releaseExpression = expression(#"(?<![a-z0-9])(\d{3,4}[pi]|4k|uhd|blu-?ray|b[dr]rip|bdremux|remux|web-?dl|web-?rip|hdtv|pdtv|hdrip|dvdrip|dvdscr|hdcam|camrip|telesync|xvid|divx|[hx][ .]?26[45]|hevc|aac|ac3|dts|ddp?[ .]?5[ .]?1|atmos|proper|repack|unrated|remastered|hdr10|hdr|10bit|imax)(?![a-z0-9])"#)
    private static let countries: Set<String> = ["us", "uk", "au", "ca", "nz"]

    private static func expression(_ pattern: String) -> NSRegularExpression {
        // The patterns are literals, so a failure is a programming error caught on first use.
        try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    static func parse(_ fileName: String) -> LibrarySyncParsedName? {
        var name = (fileName as NSString).deletingPathExtension.replacingOccurrences(of: "_", with: " ")
        while let match = websiteExpression.firstMatch(in: name, range: NSRange(location: 0, length: (name as NSString).length)) {
            let stripped = (name as NSString).replacingCharacters(in: match.range, with: "")
            if stripped.trimmingCharacters(in: .whitespaces).isEmpty { break }
            name = stripped
        }
        let text = name as NSString
        let fullRange = NSRange(location: 0, length: text.length)

        let marker = episodeMarker(in: text, range: fullRange)
        let titleLimit = marker?.range.location ?? text.length
        let year = releaseYear(in: text, before: titleLimit)

        var titleEnd = titleLimit
        if let year = year {
            titleEnd = min(titleEnd, year.range.location)
        } else if marker == nil, let release = releaseExpression.matches(in: name, range: fullRange).first(where: { $0.range.location > 0 }) {
            titleEnd = release.range.location
        }

        var title = clean(text.substring(to: titleEnd))
        var country: String?
        let words = title.split(separator: " ")
        if words.count > 1, let last = words.last, countries.contains(last.lowercased()) {
            country = last.lowercased()
            title = words.dropLast().joined(separator: " ")
        }
        guard !title.isEmpty else { return nil }
        return LibrarySyncParsedName(title: title, year: year?.value, country: country, season: marker?.season, episodes: marker?.episodes ?? [], quality: quality(in: text.substring(from: titleEnd)))
    }

    /// Read after the title only, so that a word of the title is never taken for a quality.
    private static func quality(in release: String) -> CollectionSyncItems.Metadata {
        let text = release.lowercased()
        func has(_ pattern: String) -> Bool {
            text.range(of: "(?<![a-z0-9])(?:\(pattern))(?![a-z])", options: .regularExpression) != nil
        }
        var quality = CollectionSyncItems.Metadata()
        let resolutions = [("2160p|4k|uhd", "uhd_4k"), ("1080p", "hd_1080p"), ("1080i", "hd_1080i"), ("720p", "hd_720p"), ("576p", "sd_576p"), ("576i", "sd_576i"), ("480p", "sd_480p"), ("480i", "sd_480i")]
        quality.resolution = resolutions.first { has($0.0) }?.1
        let ranges = [("dv|dovi|dolby[ .-]?vision", "dolby_vision"), (#"hdr10\+|hdr10plus"#, "hdr10_plus"), ("hdr10|hdr", "hdr10"), ("hlg", "hlg")]
        quality.hdr = ranges.first { has($0.0) }?.1
        let isPlus = has(#"ddp|dd\+|e-?ac-?3"#)
        let sounds = [("atmos", isPlus ? "dolby_digital_plus_atmos" : "dolby_atmos"), ("truehd", "dolby_truehd"), ("dts[ .:-]?x", "dts_x"), ("dts[ .-]?hd[ .-]?hra?", "dts_hr"),
                      ("dts[ .-]?hd|dts[ .-]?ma", "dts_ma"), ("dts", "dts"), (#"ddp|dd\+|e-?ac-?3"#, "dolby_digital_plus"), ("ac-?3|dd", "dolby_digital"), ("flac", "flac"),
                      ("aac", "aac"), ("lpcm|pcm", "lpcm"), ("opus", "ogg_opus"), ("mp3", "mp3")]
        quality.audio = sounds.first { has($0.0) }?.1
        if let range = text.range(of: #"(?<!\d)[12567]\.[01](?!\d)"#, options: .regularExpression), ["1.0", "2.0", "2.1", "5.1", "6.1", "7.1"].contains(String(text[range])) {
            quality.audioChannels = String(text[range])
        }
        return quality
    }

    private static func episodeMarker(in text: NSString, range: NSRange) -> EpisodeMarker? {
        let name = text as String
        if let match = seasonEpisodeExpression.firstMatch(in: name, range: range),
           let season = Int(text.substring(with: match.range(at: 1))),
           let first = Int(text.substring(with: match.range(at: 2))) {
            var episodes = [first]
            var isRange = false
            let following = match.range(at: 3)
            if following.location != NSNotFound, following.length > 0 {
                let matches = followingEpisodeExpression.matches(in: name, range: following)
                for extra in matches {
                    if let number = Int(text.substring(with: extra.range(at: 2))) { episodes.append(number) }
                }
                isRange = matches.count == 1 && matches[0].range(at: 1).length > 0
            }
            // "S01E01-E03" names the first and last episode of a run.
            if isRange, episodes.count == 2, episodes[1] > episodes[0], episodes[1] - episodes[0] < 30 {
                episodes = Array(episodes[0]...episodes[1])
            }
            return EpisodeMarker(range: match.range, season: season, episodes: episodes)
        }
        for expression in [crossExpression, wordedExpression] {
            if let match = expression.firstMatch(in: name, range: range),
               let season = Int(text.substring(with: match.range(at: 1))),
               let episode = Int(text.substring(with: match.range(at: 2))) {
                return EpisodeMarker(range: match.range, season: season, episodes: [episode])
            }
        }
        return nil
    }

    /// The last plausible year wins, so "Blade Runner 2049 2017" and "1917 2019" keep the number in their title.
    private static func releaseYear(in text: NSString, before limit: Int) -> (value: Int, range: NSRange)? {
        let latestYear = Calendar.current.component(.year, from: Date()) + 1
        let matches = yearExpression.matches(in: text as String, range: NSRange(location: 0, length: limit))
        for match in matches.reversed() where match.range.location > 0 {
            if let value = Int(text.substring(with: match.range(at: 1))), value >= 1900, value <= latestYear {
                return (value, match.range)
            }
        }
        return nil
    }

    private static func clean(_ rawTitle: String) -> String {
        var title = rawTitle.trimmingCharacters(in: .whitespaces)
        let dots = title.filter { $0 == "." }.count
        let spaces = title.filter { $0 == " " }.count
        if dots > spaces {
            title = title.replacingOccurrences(of: ".", with: " ")
        }
        while let last = title.last, " -._([{".contains(last) {
            title.removeLast()
        }
        while let first = title.first, " -._".contains(first) {
            title.removeFirst()
        }
        return title.split(separator: " ").joined(separator: " ")
    }
}
#endif
