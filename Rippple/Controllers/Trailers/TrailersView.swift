//
//  TrailersView.swift
//  Trailers
//
//  Created by Kevin Cador on 30/05/2024.
//  Copyright © Trakt. All rights reserved.
//

import Kingfisher
import SwiftUI
import UIKit

struct TrailersView: View {
    @Environment(\.colorScheme) private var colorScheme

    var mediaModel: MediaModel
    var filter: VideoTypeFilter

    @State private var videos = [Video]()

    private var visibleVideos: [Video] {
        videos.filter { video in
            guard let type = video.type else { return true }
            return !filter.hiddenTypes.contains(type)
        }
    }

    @State private var lastRefreshDate: Date?
    @State private var error: Error?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                if let error = error {
                    VStack(alignment: .center, spacing: 10) {
                        // Image ?
                        Text(error.localizedDescription)
                            .multilineTextAlignment(.center)
                        Button {
                            withAnimation {
                                self.error = nil
                            } completion: {
                                Task {
                                    await refreshData()
                                }
                            }
                        } label: {
                            HStack {
                                Text("Retry")
                                Image(systemName: "arrow.clockwise").fontWeight(.heavy)
                            }
                        }.tint(Color(UIColor(asset: .globalTint)))
                    }.frame(maxWidth: .infinity)
                        .padding(.top, 100)
                        .padding()
                } else if videos.isEmpty {
                    if lastRefreshDate == nil {
                        VStack(alignment: .center, spacing: 10) {
                            // Image for loading
                            Text("Loading...")
                                .multilineTextAlignment(.center)
                        }.frame(maxWidth: .infinity)
                            .padding(.top, 100)
                            .padding()
                    } else {
                        VStack(alignment: .center, spacing: 10) {
                            // Image for empty
                            Text("No Video Available Yet!")
                                .multilineTextAlignment(.center)
                        }.frame(maxWidth: .infinity)
                            .padding(.top, 100)
                            .padding()
                    }
                } else if visibleVideos.isEmpty {
                    VStack(alignment: .center, spacing: 10) {
                        Text("No videos match your filters.")
                            .multilineTextAlignment(.center)
                    }.frame(maxWidth: .infinity)
                        .padding(.top, 100)
                        .padding()
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 12)], spacing: 12) {
                        ForEach(visibleVideos) { video in
                            ZStack {
                                if colorScheme == .dark {
                                    RoundedRectangle(cornerRadius: ViewRadius.large.rawValue)
                                        .fill(Color(UIColor.ripppleCardBackground))
                                        .stroke(Color(UIColor.clear), lineWidth: 0.0)
                                } else {
                                    RoundedRectangle(cornerRadius: ViewRadius.large.rawValue)
                                        .fill(Color(UIColor.ripppleCardBackground))
                                        .stroke(Color(UIColor.lightGray.lighter().withAlphaComponent(0.5)), lineWidth: 0.3)
                                        .shadow(color: Color(UIColor.lightGray.lighter().withAlphaComponent(0.8)),
                                                radius: 3)
                                }
                                VStack(alignment: .leading, spacing: 4) {
                                    Button {
                                        UIApplication.shared.open(video.url)
                                    } label: {
                                        Color(UIColor.tertiarySystemFill)
                                            .aspectRatio(16 / 9, contentMode: .fit)
                                            .frame(maxWidth: .infinity)
                                            .overlay {
                                                KFImage(video.youTubeThumbnailURL)
                                                    .resizable()
                                                    .aspectRatio(contentMode: .fill)
                                            }
                                            .clipped()
                                            .overlay {
                                                Image(systemName: "play.circle.fill")
                                                    .font(.system(size: 48))
                                                    .symbolRenderingMode(.palette)
                                                    .foregroundStyle(.white, .black.opacity(0.4))
                                                    .shadow(radius: 5)
                                            }
                                            .clipShape(RoundedRectangle(cornerRadius: ViewRadius.large.rawValue))
                                    }.buttonStyle(.plain)
                                        .accessibilityLabel("Play \(video.title) on YouTube")
                                        .padding([.top, .trailing, .leading], 6)
                                    // Reserves two title lines so cards in a row match while short titles stay centered.
                                    ZStack(alignment: .leading) {
                                        VStack(alignment: .leading) {
                                            Text(" ")
                                                .font(.callout)
                                                .fontWeight(.bold)
                                                .lineLimit(2, reservesSpace: true)
                                            Text(" ")
                                                .font(.callout.uppercaseSmallCaps())
                                        }.hidden()
                                        VStack(alignment: .leading) {
                                            HStack {
                                                Text(video.title)
                                                    .font(.callout)
                                                    .fontWeight(.bold)
                                                    .lineLimit(2)
                                                Spacer(minLength: 8)
                                                ShareLink(item: video.url) {
                                                    Image(systemName: "square.and.arrow.up")
                                                        .symbolRenderingMode(.hierarchical)
                                                        .foregroundStyle(Color(UIColor(asset: .globalTint)))
                                                        .fontWeight(.bold)
                                                }.buttonStyle(.plain)
                                            }
                                            video.metaText
                                                .font(.callout.uppercaseSmallCaps())
                                                .foregroundStyle(.secondary)
                                        }
                                    }.contentShape(Rectangle())
                                        .onTapGesture {
                                            UIApplication.shared.open(video.url)
                                        }.padding(10)
                                        .padding([.leading, .trailing], 4)
                                }
                            }
                        }
                    }
                }
            }.padding(12)
        }.navigationBarTitleDisplayMode(.inline)
            .task {
                await refreshData()
            }
    }

    private func refreshData() async {
        filter.startLoading()
        do {
            switch mediaModel {
            case .movie(let movie):
                let type = TraktObjectType.movie(movieId: movie.identifiers.trakt!)
                videos = try await fetchVideos(for: .videos(type: type)).filter { $0.site == "youtube" }
            case .show(let show):
                let type = TraktObjectType.show(showId: show.identifiers.trakt!)
                videos = try await fetchVideos(for: .videos(type: type)).filter { $0.site == "youtube" }
            case .season(let season, let show):
                let type = TraktObjectType.season(showId: show.identifiers.trakt!,
                                                  season: season.number)
                videos = try await fetchVideos(for: .videos(type: type)).filter { $0.site == "youtube" }
            case .episode(let episode, let show):
                let type = TraktObjectType.episode(showId: show.identifiers.trakt!,
                                                   season: episode.season,
                                                   episode: episode.number)
                videos = try await fetchVideos(for: .videos(type: type)).filter { $0.site == "youtube" }
            default:
                fatalError("Media type not supported")
            }
            videos = videos.sortedForDisplay()
            lastRefreshDate = .now
            filter.finishLoading(with: videos)
        } catch {
            filter.failLoading()
            withAnimation {
                self.error = error
            }
        }
    }

    private func fetchVideos(for service: TraktAPIService) async throws -> [Video] {
        return try await withCheckedThrowingContinuation { continuation in
            TraktAPIProvider.provider.request(service, callbackQueue: DispatchQueue.global(qos: .userInitiated)) { result in
                switch result {
                case .success(let moyaResponse):
                    do {
                        let response = try moyaResponse.filterSuccessfulStatusCodes()
                        let videos = try response.map([Video].self, using: TraktAPIProvider.decoder)
                        continuation.resume(returning: videos)
                    } catch {
                        continuation.resume(throwing: error)
                        print("Videos call error: \(error)")
                    }
                case .failure(let error):
                    continuation.resume(throwing: error)
                    print("Videos call error: \(error)")
                }
            }
        }
    }
}

@Observable
final class VideoTypeFilter {
    enum LoadState {
        case loading
        case loaded
        case failed
    }

    private(set) var loadState = LoadState.loading {
        didSet {
            onChange?()
        }
    }

    private(set) var hiddenTypes = Set<String>()
    private(set) var types = [(name: String, count: Int)]()
    private(set) var untypedCount = 0

    @ObservationIgnored var onChange: (() -> Void)?

    var visibleTypes: [(name: String, count: Int)] {
        types.filter { !hiddenTypes.contains($0.name) }
    }

    func startLoading() {
        loadState = .loading
    }

    func failLoading() {
        loadState = .failed
    }

    func finishLoading(with videos: [Video]) {
        untypedCount = videos.count(where: { $0.type == nil })
        let counts = Dictionary(grouping: videos.compactMap(\.type), by: { $0 }).mapValues(\.count)
        types = counts.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .map { (name: $0.key, count: $0.value) }
        hiddenTypes = types.count > 1 ? hiddenTypes.intersection(counts.keys) : []
        loadState = .loaded
    }

    func toggle(_ type: String) {
        if hiddenTypes.contains(type) {
            hiddenTypes.remove(type)
        } else {
            hiddenTypes.insert(type)
        }
    }
}

extension [Video] {
    /// Trailers first, then everything else, each oldest to newest; undated videos close their group.
    func sortedForDisplay() -> [Video] {
        enumerated().sorted { lhs, rhs in
            let lhsIsTrailer = lhs.element.type == "trailer"
            let rhsIsTrailer = rhs.element.type == "trailer"
            if lhsIsTrailer != rhsIsTrailer { return lhsIsTrailer }
            switch (lhs.element.publishedDate, rhs.element.publishedDate) {
            case (let lhsDate?, let rhsDate?) where lhsDate != rhsDate:
                return lhsDate < rhsDate
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            default:
                return lhs.offset < rhs.offset
            }
        }.map(\.element)
    }
}

extension Video {
    var youTubeThumbnailURL: URL? {
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let videoId: String?
        if url.host()?.hasSuffix("youtu.be") == true {
            videoId = url.pathComponents.last
        } else {
            videoId = components?.queryItems?.first(where: { $0.name == "v" })?.value
        }
        guard let videoId = videoId, !videoId.isEmpty else { return nil }
        return URL(string: "https://i.ytimg.com/vi/\(videoId)/hqdefault.jpg")
    }

    var metaText: Text {
        if let type = type, let size = size, let publishedDate = publishedDate {
            return Text("\(type) · \(Text(size, format: .number.grouping(.never)))p · \(Text(publishedDate, style: .date))")
        } else if let type = type, let size = size {
            return Text("\(type) · \(Text(size, format: .number.grouping(.never)))p")
        } else if let type = type, let publishedDate = publishedDate {
            return Text("\(type) · \(Text(publishedDate, style: .date))")
        } else if let size = size, let publishedDate = publishedDate {
            return Text("\(Text(size, format: .number.grouping(.never)))p · \(Text(publishedDate, style: .date))")
        } else if let type = type {
            return Text("\(type)")
        } else if let size = size {
            return Text("\(Text(size, format: .number.grouping(.never)))p")
        } else if let publishedDate = publishedDate {
            return Text("\(Text(publishedDate, style: .date))")
        } else {
            return Text("")
        }
    }
}
