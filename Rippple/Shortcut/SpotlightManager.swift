//
//  SpotlightManager.swift
//  Rippple
//
//  Created by Kevin Cador on 13/11/2026.
//  Copyright © Trakt. All rights reserved.
//

import AppIntents
import CoreSpotlight
import Kingfisher
import Receiver
import UIKit

/// Keeps the movies and shows from the watchlist and To Watch searchable in Spotlight.
final class SpotlightManager {
    private struct Item {
        var entity: MediaEntity
        let posterMedia: MediaModel
    }

    private struct Signature: Equatable {
        let title: String
        let description: String?
        var hasThumbnail: Bool
    }

    static let shared = SpotlightManager()

    private static let thumbnailSize = CGSize(width: 180, height: 270)
    private static let thumbnailBatchSize = 20
    private static let thumbnailsDirectory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("SpotlightThumbnails", isDirectory: true)

    private let disposeBag = DisposeBag()
    private let index = CSSearchableIndex(name: "tv.trakt.rippple.media")

    private var watchlist = [Item]()
    private var moviesToWatch = [Item]()
    private var showsToWatch = [Item]()

    /// `nil` until the first indexing pass, which clears whatever an earlier launch or account left behind.
    private var indexedSignatures: [MediaEntity.ID: Signature]?
    private var missingThumbnailIdentifiers = Set<MediaEntity.ID>()
    private var indexingTask: _Concurrency.Task<Void, Never>?
    private var thumbnailTask: _Concurrency.Task<Void, Never>?

    private lazy var debouncedReindex = Debouncer(delay: 1.0) { [weak self] in
        guard let self = self else { return }
        self.reindex()
    }

    private init() {}

    func setup() {
        onWatchlistSearchableDataSourceChangedReceiver.listen { [weak self] dataSource in
            DispatchQueue.main.async { [weak self] in
                guard let self = self, SessionManager.shared.isLoggedOut == false else { return }
                self.watchlist = (dataSource.movies + dataSource.shows).compactMap { media in
                    SpotlightManager.item(for: media, lines: [SpotlightManager.metadata(for: media), "Watchlisted"])
                }
                self.debouncedReindex.call()
            }
        }.disposed(by: disposeBag)

        onMovieToWatchChangedReceiver.listen { [weak self] medias in
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.moviesToWatch = medias.compactMap { media in
                    SpotlightManager.item(for: media, lines: [SpotlightManager.metadata(for: media), "To Watch"])
                }
                self.debouncedReindex.call()
            }
        }.disposed(by: disposeBag)

        onEpisodeToWatchChangedReceiver.listen { [weak self] medias in
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.showsToWatch = medias.compactMap { media in
                    SpotlightManager.item(for: media, lines: SpotlightManager.progressLines(for: media))
                }
                self.debouncedReindex.call()
            }
        }.disposed(by: disposeBag)

        onUserLoggedOutReceiver.listen { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.watchlist.removeAll()
                self.moviesToWatch.removeAll()
                self.showsToWatch.removeAll()
                self.debouncedReindex.fireNow()
            }
        }.disposed(by: disposeBag)
    }

    // MARK: - Items

    private static func item(for media: MediaModel, lines: [String?]) -> Item? {
        guard var entity = MediaEntity(mediaModel: media),
              entity.type == .movie || entity.type == .show else { return nil }
        entity.spotlightDescription = lines.compactMap { $0 }.joined(separator: " · ")
        return Item(entity: entity, posterMedia: media.showProgressShow?.mediaModel ?? media)
    }

    private static func metadata(for media: MediaModel) -> String? {
        if let movie = media.movie {
            return movie.releaseYear.map { "\($0)" }
        }
        guard let episodeCount = media.show?.airedEpisodes else { return nil }
        return episodeCount == 1 ? "1 episode" : "\(episodeCount) episodes"
    }

    private static func progressLines(for media: MediaModel) -> [String?] {
        guard case .showProgress(_, let progress) = media else { return ["To Watch"] }
        let status: String
        if progress.toRewatchCount > 0 {
            status = "\(progress.toRewatchCount) to rewatch"
        } else if progress.behind > 0 {
            status = "\(progress.behind) behind"
        } else {
            status = "Up-to-date"
        }
        return ["Next: \(progress.nextEpisodeToWatch?.localizedEpisodeNumber ?? "unknown")", status]
    }

    // MARK: - Indexing

    private func reindex() {
        var items = [MediaEntity.ID: Item]()
        // To Watch comes last so its description wins for media that are also on the watchlist.
        for item in watchlist + moviesToWatch + showsToWatch {
            items[item.entity.id] = item
        }

        var itemsWithoutThumbnail = [Item]()
        var signatures = [MediaEntity.ID: Signature]()
        for (identifier, item) in items {
            let thumbnailURL = SpotlightManager.thumbnailURL(for: identifier)
            let hasThumbnail = FileManager.default.fileExists(atPath: thumbnailURL.path)
            if hasThumbnail {
                items[identifier]?.entity.spotlightThumbnailURL = thumbnailURL
            } else if missingThumbnailIdentifiers.contains(identifier) == false {
                itemsWithoutThumbnail.append(item)
            }
            signatures[identifier] = Signature(title: item.entity.title,
                                               description: item.entity.spotlightDescription,
                                               hasThumbnail: hasThumbnail)
        }

        let previousSignatures = indexedSignatures
        guard signatures != previousSignatures else { return }
        indexedSignatures = signatures

        let entities = items.values.map(\.entity).filter { signatures[$0.id] != previousSignatures?[$0.id] }
        let staleIdentifiers = previousSignatures.map { Set($0.keys).subtracting(items.keys) }

        let index = index
        let previousIndexingTask = indexingTask
        let previousThumbnailTask = thumbnailTask
        previousThumbnailTask?.cancel()
        let indexingTask = _Concurrency.Task { [weak self] in
            await previousIndexingTask?.value
            // A cancelled thumbnail pass could otherwise index an outdated description after this one.
            await previousThumbnailTask?.value
            do {
                if let staleIdentifiers = staleIdentifiers {
                    if staleIdentifiers.isEmpty == false {
                        try await index.deleteAppEntities(identifiedBy: Array(staleIdentifiers), ofType: MediaEntity.self)
                        for identifier in staleIdentifiers {
                            try? FileManager.default.removeItem(at: SpotlightManager.thumbnailURL(for: identifier))
                        }
                    }
                } else {
                    try await index.deleteAppEntities(ofType: MediaEntity.self)
                }
                if entities.isEmpty == false {
                    try await index.indexAppEntities(entities)
                }
            } catch {
                print("SpotlightManager indexing failed \(error)")
                // Forgets what was indexed so the next pass sends everything again.
                await MainActor.run { [weak self] in
                    guard let self = self else { return }
                    self.indexedSignatures = nil
                }
            }
        }
        self.indexingTask = indexingTask

        guard itemsWithoutThumbnail.isEmpty == false else {
            thumbnailTask = nil
            return
        }
        thumbnailTask = _Concurrency.Task { [weak self] in
            await indexingTask.value
            var pendingEntities = [MediaEntity]()
            for item in itemsWithoutThumbnail {
                guard _Concurrency.Task.isCancelled == false else { return }
                let thumbnailURL = SpotlightManager.thumbnailURL(for: item.entity.id)
                if await SpotlightManager.storeThumbnail(for: item.posterMedia, at: thumbnailURL) {
                    var entity = item.entity
                    entity.spotlightThumbnailURL = thumbnailURL
                    pendingEntities.append(entity)
                } else {
                    await MainActor.run { [weak self] in
                        guard let self = self else { return }
                        self.missingThumbnailIdentifiers.insert(item.entity.id)
                    }
                }
                if pendingEntities.count == SpotlightManager.thumbnailBatchSize {
                    guard _Concurrency.Task.isCancelled == false else { return }
                    await SpotlightManager.shared.indexThumbnailed(pendingEntities)
                    pendingEntities.removeAll()
                }
            }
            guard _Concurrency.Task.isCancelled == false, pendingEntities.isEmpty == false else { return }
            await SpotlightManager.shared.indexThumbnailed(pendingEntities)
        }
    }

    private func indexThumbnailed(_ entities: [MediaEntity]) async {
        guard (try? await index.indexAppEntities(entities)) != nil else { return }
        await MainActor.run {
            for entity in entities {
                indexedSignatures?[entity.id]?.hasThumbnail = true
            }
        }
    }

    // MARK: - Thumbnails

    private static func thumbnailURL(for identifier: MediaEntity.ID) -> URL {
        thumbnailsDirectory
            .appendingPathComponent(identifier.replacingOccurrences(of: ":", with: "-"))
            .appendingPathExtension("jpg")
    }

    /// Spotlight only takes a thumbnail from a local file, so the poster is saved once and reused on later passes.
    private static func storeThumbnail(for media: MediaModel, at fileURL: URL) async -> Bool {
        let posterURL: URL? = await withCheckedContinuation { continuation in
            media.posterURL(targetSize: thumbnailSize) { url in
                continuation.resume(returning: url)
            }
        }
        guard let posterURL = posterURL else { return false }

        let data: Data? = await withCheckedContinuation { continuation in
            let options = ImagesManager.shared.options(adding: [.processor(DownsamplingImageProcessor(size: thumbnailSize)),
                                                                .scaleFactor(1),
                                                                .callbackQueue(.dispatch(DispatchQueue.global(qos: .utility)))])
            KingfisherManager.shared.retrieveImage(with: posterURL, options: options) { result in
                continuation.resume(returning: (try? result.get())?.image.jpegData(compressionQuality: 0.8))
            }
        }
        guard let data = data else { return false }

        do {
            try FileManager.default.createDirectory(at: thumbnailsDirectory, withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
            return true
        } catch {
            print("SpotlightManager thumbnail failed \(error)")
            return false
        }
    }
}
