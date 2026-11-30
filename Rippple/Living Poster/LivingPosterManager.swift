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

/// Keeps the index of published living posters, fetches their manifests, and lets a single detail card animate at a time.
/// Main-thread confined, except the plain-poster lookups that ImagesManager makes.
final class LivingPosterManager {
    static let shared = LivingPosterManager()

    /// How often an active app asks for the index again. The CDN keeps it for as long, and an unchanged one comes back
    /// as a 304 from `URLCache`, so a new upload shows within about a minute without a relaunch.
    private static let indexRefreshInterval: TimeInterval = 60
    private static let enabledKey = "AnimatedPosters.enabled"
    private static let indexStorageKey = "LivingPosterManager.index"
    private static let manifestsStorageKey = "LivingPosterManager.manifests"
    /// A screen of posters asks for its manifests one after the other; they're saved together once it has them.
    private static let manifestsStoreDelay: TimeInterval = 2

    private var entries = [String: LivingPosterIndex.Entry]()
    private var isLoadingIndex = false
    private var manifests = [String: LivingPosterManifest]()
    /// Each manifest as it was downloaded, kept on disk so a launch shows living posters without fetching them again.
    private var manifestData = [String: Data]()
    private var manifestCompletions = [String: [(LivingPosterManifest?) -> Void]]()
    private var pendingManifestsStore: DispatchWorkItem?
    private var indexRefreshTimer: Timer?
    private let disposeBag = DisposeBag()
    private struct YieldedController {
        weak var controller: LivingPosterController?
    }

    private weak var activeController: LivingPosterController?
    /// The ones that gave way to the active one, the latest last: it takes over again when the active one leaves.
    private var yieldedControllers = [YieldedController]()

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
        applicationLifecycleReceiver.listen { [weak self] applicationLifecycle in
            guard let self = self else { return }
            switch applicationLifecycle {
            case .didFinishLaunching:
                break
            case .didBecomeActive:
                self.refreshIndex()
                self.startIndexRefreshTimer()
            case .didEnterBackground:
                self.indexRefreshTimer?.invalidate()
                self.indexRefreshTimer = nil
            }
        }.disposed(by: disposeBag)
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

    /// Whether living posters animate: unless turned off, and never with Reduce Motion or Low Power Mode. They show
    /// their layers either way. Low Data Mode is handled by the requests themselves.
    var animates: Bool {
        return isEnabled
            && UIAccessibility.isReduceMotionEnabled == false
            && ProcessInfo.processInfo.isLowPowerModeEnabled == false
    }

    // MARK: - Index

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

    private func startIndexRefreshTimer() {
        indexRefreshTimer?.invalidate()
        let timer = Timer(timeInterval: LivingPosterManager.indexRefreshInterval, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            self.refreshIndex()
        }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        indexRefreshTimer = timer
    }

    private func refreshIndex() {
        guard isLoadingIndex == false else { return }
        isLoadingIndex = true

        LivingPosterAPIProvider.provider.request(.index, callbackQueue: DispatchQueue.global(qos: .utility)) { [weak self] result in
            let index = try? result.get().map(LivingPosterIndex.self, using: LivingPosterAPIProvider.decoder)
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.isLoadingIndex = false
                guard let index = index, index.schema == "living-poster-index/1" else { return }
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

    /// The manifest at `path` when the app already has it. One kept from an earlier launch is read the first time
    /// it's asked for: reading them all at launch holds it up for posters that mostly never show.
    func cachedManifest(at path: String) -> LivingPosterManifest? {
        if let manifest = manifests[path] {
            return manifest
        }
        guard let data = manifestData[path] else { return nil }
        guard let manifest = try? LivingPosterAPIProvider.decoder.decode(LivingPosterManifest.self, from: data) else {
            manifestData[path] = nil
            return nil
        }
        manifests[path] = manifest
        return manifest
    }

    /// Calls back on the main thread with the manifest at `path`, or nil when the request failed. A manifest never
    /// changes at its path, so each is fetched once, whoever asks for it meanwhile.
    func manifest(at path: String, completion: @escaping (LivingPosterManifest?) -> Void) {
        if let manifest = cachedManifest(at: path) {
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
        manifestData = TinyStorage.cache.retrieve(type: [String: Data].self, forKey: LivingPosterManager.manifestsStorageKey) ?? [:]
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
        let previousController = activeController
        activeController = controller
        forget(controller)
        guard let previousController = previousController, previousController !== controller else { return }
        yieldedControllers.append(YieldedController(controller: previousController))
        previousController.deactivate()
    }

    /// An active controller that is being released reads as none here, and the next one takes over all the same.
    func resign(_ controller: LivingPosterController) {
        forget(controller)
        guard activeController == nil || activeController === controller else { return }
        activeController = yieldedControllers.popLast()?.controller
        activeController?.reactivate()
    }

    private func forget(_ controller: LivingPosterController) {
        yieldedControllers.removeAll { $0.controller == nil || $0.controller === controller }
    }
}
