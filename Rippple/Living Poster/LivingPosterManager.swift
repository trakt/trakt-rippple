//
//  LivingPosterManager.swift
//  Rippple
//
//  Created by Kevin Cador on 06/11/2026.
//  Copyright © Trakt. All rights reserved.
//

import Moya
import Receiver
import TinyStorage
import UIKit

let (onAnimatedPostersEnabledChangedTransmitter, onAnimatedPostersEnabledChangedReceiver) = Receiver<Bool>.make(with: .hot)
let (onLivingPosterIndexChangedTransmitter, onLivingPosterIndexChangedReceiver) = Receiver<Void>.make(with: .hot)

/// Keeps the index of published living posters, fetches their manifests, and keeps a single living poster on screen.
/// Main-thread confined, except the plain-poster lookups that ImagesManager makes.
final class LivingPosterManager {
    static let shared = LivingPosterManager()

    /// How long the index is trusted before coming back to the foreground asks for it again.
    private static let indexLifetime: TimeInterval = 15 * 60
    private static let enabledKey = "AnimatedPosters.enabled"
    private static let indexStorageKey = "LivingPosterManager.index"
    private static let manifestsStorageKey = "LivingPosterManager.manifests"
    /// A screen of posters asks for its manifests one after the other; they're saved together once it has them.
    private static let manifestsStoreDelay: TimeInterval = 2

    private var entries = [String: LivingPosterIndex.Entry]()
    private var indexLoadedAt: Date?
    private var isLoadingIndex = false
    private var manifests = [String: LivingPosterManifest]()
    /// Each manifest as it was downloaded, kept on disk so a launch shows living posters without fetching them again.
    private var manifestData = [String: Data]()
    private var manifestCompletions = [String: [(LivingPosterManifest?) -> Void]]()
    private var pendingManifestsStore: DispatchWorkItem?
    private var foregroundObserver: NSObjectProtocol?
    private weak var activeController: LivingPosterController?

    private let posterLock = NSLock()
    private var posterPaths = [LivingPosterIndex.MediaType: [Int64: String]]()

    private init() {}

    /// Restores the last index so plain posters match the living ones from launch, then refreshes it.
    func setup() {
        if let index = TinyStorage.cache.retrieve(type: LivingPosterIndex.self, forKey: LivingPosterManager.indexStorageKey) {
            apply(index)
        }
        restoreManifests()
        refreshIndex()
        foregroundObserver = NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification,
                                                                    object: nil,
                                                                    queue: .main) { [weak self] _ in
            guard let self = self else { return }
            self.refreshIndex()
        }
    }

    /// The opt-out in Appearance settings. On by default.
    var isEnabled: Bool {
        get {
            return UserDefaults.standard.object(forKey: LivingPosterManager.enabledKey) as? Bool ?? true
        }
        set {
            UserDefaults.standard.set(newValue, forKey: LivingPosterManager.enabledKey)
            onAnimatedPostersEnabledChangedTransmitter.broadcast(newValue)
        }
    }

    /// Unless turned off, and never with Reduce Motion or Low Power Mode. Low Data Mode is handled by the requests
    /// themselves.
    var isEligible: Bool {
        return isEnabled
            && UIAccessibility.isReduceMotionEnabled == false
            && ProcessInfo.processInfo.isLowPowerModeEnabled == false
    }

    // MARK: - Index

    /// The animated preview a small poster `width` pixels wide shows for the title, when the user sees living posters:
    /// the first size wider than the poster, as TMDb posters are picked, or the largest one.
    func previewURL(for media: MediaModel?, width: CGFloat) -> URL? {
        let previews = previewSizes(for: media)
        return (previews.first { $0.width > Double(width) } ?? previews.last)?.url
    }

    /// Every size of the title's animated preview, smallest first, when the user sees living posters.
    func previewURLs(for media: MediaModel?) -> [URL] {
        return previewSizes(for: media).map(\.url)
    }

    private func previewSizes(for media: MediaModel?) -> [(width: Double, url: URL)] {
        guard isEligible, let previews = entry(for: media)?.preview else { return [] }
        return previews
            .compactMap { key, path in
                guard key.hasPrefix("w"), let width = Double(key.dropFirst()) else { return nil }
                return (width: width, url: LivingPosterAPIService.baseURL.appendingPathComponent(path))
            }
            .sorted { $0.width < $1.width }
    }

    /// The title's published living poster, or nil when it has none.
    func entry(for media: MediaModel?) -> LivingPosterIndex.Entry? {
        switch media {
        case .movie(let movie):
            return entry(for: .movie, id: movie.identifiers.trakt)
        case .show(let show), .showProgress(let show, _):
            return entry(for: .show, id: show.identifiers.trakt)
        case .episode, .season, .list, .none:
            return nil
        }
    }

    private func entry(for type: LivingPosterIndex.MediaType, id: Int64?) -> LivingPosterIndex.Entry? {
        guard let id = id else { return nil }
        return entries["\(type.rawValue):\(id)"]
    }

    /// The TMDb poster a title's living poster was built from, which every user sees as its plain poster. Any thread.
    func posterPath(for type: LivingPosterIndex.MediaType, tmdbId: Int64) -> String? {
        posterLock.lock()
        defer { posterLock.unlock() }
        return posterPaths[type]?[tmdbId]
    }

    private func refreshIndex() {
        guard isLoadingIndex == false else { return }
        if let indexLoadedAt = indexLoadedAt, Date().timeIntervalSince(indexLoadedAt) < LivingPosterManager.indexLifetime {
            return
        }
        isLoadingIndex = true

        LivingPosterAPIProvider.provider.request(.index, callbackQueue: DispatchQueue.global(qos: .utility)) { [weak self] result in
            let index = try? result.get().map(LivingPosterIndex.self, using: LivingPosterAPIProvider.decoder)
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.isLoadingIndex = false
                guard let index = index, index.schema == "living-poster-index/1" else { return }
                self.indexLoadedAt = Date()
                guard index.items != self.entries else { return }
                self.apply(index)
                TinyStorage.cache.store(index, forKey: LivingPosterManager.indexStorageKey)
                onLivingPosterIndexChangedTransmitter.broadcast(())
            }
        }
    }

    private func apply(_ index: LivingPosterIndex) {
        entries = index.items
        var posterPaths = [LivingPosterIndex.MediaType: [Int64: String]]()
        for (key, entry) in index.items {
            guard let type = LivingPosterIndex.MediaType(rawValue: String(key.prefix { $0 != ":" })) else { continue }
            posterPaths[type, default: [:]][entry.tmdbId] = entry.tmdbPoster
        }
        posterLock.lock()
        self.posterPaths = posterPaths
        posterLock.unlock()
    }

    // MARK: - Manifests

    /// The manifest at `path` when the app already has it.
    func cachedManifest(at path: String) -> LivingPosterManifest? {
        return manifests[path]
    }

    /// Calls back on the main thread with the manifest at `path`, or nil when the request failed. A manifest never
    /// changes at its path, so each is fetched once, whoever asks for it meanwhile.
    func manifest(at path: String, completion: @escaping (LivingPosterManifest?) -> Void) {
        if let manifest = manifests[path] {
            completion(manifest)
            return
        }
        manifestCompletions[path, default: []].append(completion)
        guard manifestCompletions[path]?.count == 1 else { return }

        LivingPosterAPIProvider.provider.request(.manifest(path), callbackQueue: DispatchQueue.global(qos: .utility)) { [weak self] result in
            let response = try? result.get()
            let manifest = try? response?.map(LivingPosterManifest.self, using: LivingPosterAPIProvider.decoder)
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                if let manifest = manifest, let data = response?.data {
                    self.manifests[path] = manifest
                    self.manifestData[path] = data
                    self.setNeedsManifestsStore()
                }
                let completions = self.manifestCompletions.removeValue(forKey: path) ?? []
                completions.forEach { $0(manifest) }
            }
        }
    }

    private func restoreManifests() {
        guard let stored = TinyStorage.cache.retrieve(type: [String: Data].self, forKey: LivingPosterManager.manifestsStorageKey) else { return }
        for (path, data) in stored {
            guard let manifest = try? LivingPosterAPIProvider.decoder.decode(LivingPosterManifest.self, from: data) else { continue }
            manifests[path] = manifest
            manifestData[path] = data
        }
    }

    private func setNeedsManifestsStore() {
        guard pendingManifestsStore == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.pendingManifestsStore = nil
            self.storeManifests()
        }
        pendingManifestsStore = work
        DispatchQueue.main.asyncAfter(deadline: .now() + LivingPosterManager.manifestsStoreDelay, execute: work)
    }

    /// Keeps only the manifests the index still names, so titles that got a new version don't pile up.
    private func storeManifests() {
        if entries.isEmpty == false {
            let current = Set(entries.values.flatMap { [$0.manifest, $0.manifestSmall].compactMap { $0 } })
            manifestData = manifestData.filter { current.contains($0.key) }
        }
        TinyStorage.cache.store(manifestData, forKey: LivingPosterManager.manifestsStorageKey)
    }

    // MARK: - One at a time

    func activate(_ controller: LivingPosterController) {
        if let activeController = activeController, activeController !== controller {
            activeController.deactivate()
        }
        activeController = controller
    }

    func resign(_ controller: LivingPosterController) {
        guard activeController === controller else { return }
        activeController = nil
    }
}
