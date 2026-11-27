//
//  LivingPosterView.swift
//  Rippple
//
//  Created by Kevin Cador on 06/11/2026.
//  Copyright © Trakt. All rights reserved.
//

import Kingfisher
import os
import UIKit

/// Renders any v1 bundle: one container per layer, each holding its still and its overlay at their rects. Knows the
/// `frames` and `reveal` overlay kinds and skips the rest. At rest, with overlays hidden, it looks like the poster.
/// Every image is cached as it's used: stills decoded in memory, so a poster shown on several screens is decoded once,
/// and animations as the files they came in.
final class LivingPosterView: UIView {
    private enum Constant {
        static let overlayFadeDuration: TimeInterval = 0.6
    }

    private final class LayerView: UIView {
        let model: LivingPosterManifest.Layer
        let stillView = UIImageView()
        /// What shows over the still: the animation of a `frames` overlay, or the lit still of a `reveal` one.
        var overlayView: UIView?
        var litView: UIImageView?
        var animationView: LivingPosterAnimationView?
        var animationTask: DownloadTask?
        var maskTasks = [DownloadTask]()
        /// Where particles the app draws go: the part of the overlay's rect their frames cover.
        var particleRect: CGRect?

        init(model: LivingPosterManifest.Layer) {
            self.model = model
            super.init(frame: .zero)
            addSubview(stillView)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        func removeOverlay() {
            animationView?.pause()
            animationTask?.cancel()
            maskTasks.forEach { $0.cancel() }
            maskTasks = []
            particleRect = nil
            litView?.kf.cancelDownloadTask()
            litView?.image = nil
            overlayView?.removeFromSuperview()
            overlayView = nil
            litView = nil
            animationView = nil
            animationTask = nil
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            if let image = model.image {
                stillView.frame = image.rect.value.resolved(in: bounds)
            }
            switch model.overlay {
            case .frames(_, let rect, _), .reveal(_, _, let rect, _):
                overlayView?.frame = (particleRect ?? rect.value).resolved(in: bounds)
                overlayView?.mask?.frame = overlayView?.bounds ?? .zero
            case .unsupported, .none:
                break
            }
        }
    }

    /// Notes whether any image had to be downloaded, which decides whether it fades in.
    private final class LoadTracker {
        var didDownload = false

        func note(_ result: Result<RetrieveImageResult, KingfisherError>) {
            if (try? result.get())?.cacheType == CacheType.none {
                didDownload = true
            }
            LivingPosterView.signpostSource(of: result)
        }
    }

    private static let signposter = OSSignposter(subsystem: Bundle.main.bundleIdentifier ?? "Rippple", category: "LivingPoster")
    private static var playingCount = 0

    let manifest: LivingPosterManifest

    private let folderURL: URL
    private let name: String
    private let layerViews: [LayerView]
    private let stillOptions: KingfisherOptionsInfo
    private let animationOptions: KingfisherOptionsInfo
    private let timeline: LivingPosterTimeline
    private let tracker = LoadTracker()
    private var isCancelled = false
    private var wantsPlayback = true
    private var isPlaying = false

    /// How long the animations take to fade in over the stills; nil shows them at once.
    var overlayFadeDuration: TimeInterval? = Constant.overlayFadeDuration
    /// When false, animations fade in only when one of their images was downloaded, as posters do.
    var fadesCachedOverlays = true
    /// Whether any still had to be downloaded, once they've loaded.
    var didDownloadStills: Bool {
        return tracker.didDownload
    }

    /// The animations are on screen. It stays false for a bundle with none, or whose animations all failed.
    private(set) var isShowingOverlays = false
    /// How many animations loaded, once `loadOverlays` has called back.
    var overlayCount: Int {
        return layerViews.filter { $0.overlayView != nil }.count
    }

    private var tilt = CGPoint.zero

    /// `name` tells the views apart in Instruments. A `downloadPriority`, from 0 to 1, puts its downloads behind or
    /// ahead of the others.
    init(manifest: LivingPosterManifest, folderURL: URL, name: String, downloadPriority: Float? = nil) {
        self.manifest = manifest
        self.folderURL = folderURL
        self.name = name
        let priority: KingfisherOptionsInfo = downloadPriority.map { [.downloadPriority($0)] } ?? []
        stillOptions = LivingPosterCaching.stillOptions + priority
        animationOptions = LivingPosterCaching.animationOptions + priority
        timeline = LivingPosterTimeline.shared(for: folderURL)
        layerViews = manifest.layers.map { LayerView(model: $0) }
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        clipsToBounds = true
        layerViews.forEach { addSubview($0) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if isPlaying {
            timeline.pause()
            LivingPosterView.playingCount -= 1
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Containers carry the tilt as a transform, so they're placed by bounds and center rather than frame.
        for layerView in layerViews {
            layerView.bounds = CGRect(origin: .zero, size: bounds.size)
            layerView.center = CGPoint(x: bounds.midX, y: bounds.midY)
        }
        applyTilt()
    }

    // MARK: - Loading

    /// Downloads and decodes every still into its view. Calls back with false when any still fails, which means the
    /// plain poster. Nothing is on screen until then, so the stills appear all at once.
    func loadStills(completion: @escaping (Bool) -> Void) {
        let tracker = tracker
        let stillLayerViews = layerViews.filter { $0.model.image != nil }
        let label = signpostLabel
        let signpost = LivingPosterView.signposter.beginInterval("Stills", id: LivingPosterView.signposter.makeSignpostID(),
                                                                 "\(label, privacy: .public)")
        // Starts one higher so a still that finishes right away can't call back early.
        var pending = stillLayerViews.count + 1
        var didFail = false
        let finish: (Bool) -> Void = { [weak self] didLoad in
            didFail = didFail || didLoad == false
            pending -= 1
            guard pending == 0 else { return }
            LivingPosterView.signposter.endInterval("Stills", signpost, "\(didFail ? "failed" : "loaded", privacy: .public)")
            guard let self = self, self.isCancelled == false else { return }
            completion(didFail == false)
        }

        for layerView in stillLayerViews {
            guard let image = layerView.model.image, let url = assetURL(image.url) else {
                finish(false)
                continue
            }
            layerView.stillView.kf.setImage(with: url, options: stillOptions) { result in
                tracker.note(result)
                finish((try? result.get()) != nil)
            }
        }
        finish(true)
    }

    /// Loads every overlay the app knows and drops the ones that fail. They start together, at the frame the title's
    /// timeline has reached, and fade in: right away, or when `showOverlays` is called if `showsWhenReady` is false.
    /// `completion` is called once they're ready.
    func loadOverlays(showsWhenReady: Bool = true, completion: (() -> Void)? = nil) {
        let label = signpostLabel
        let signpost = LivingPosterView.signposter.beginInterval("Overlays", id: LivingPosterView.signposter.makeSignpostID(),
                                                                 "\(label, privacy: .public)")
        // Starts at 1 so an overlay that finishes right away can't show the others early.
        var pending = 1
        let finish: () -> Void = { [weak self] in
            pending -= 1
            guard pending == 0 else { return }
            LivingPosterView.signposter.endInterval("Overlays", signpost)
            guard let self = self, self.isCancelled == false else { return }
            self.catchUpOverlays { [weak self] in
                guard let self = self, self.isCancelled == false else { return }
                if showsWhenReady {
                    self.showOverlays()
                }
                completion?()
            }
        }

        for layerView in layerViews {
            switch layerView.model.overlay {
            case .frames(let url, let rect, let particles):
                guard let url = assetURL(url) else { continue }
                pending += 1
                if let particles = particles, LivingPosterView.drawsParticles {
                    loadParticles(particles, rect: rect.value, framesURL: url, in: layerView, completion: finish)
                } else {
                    loadFrames(url: url, in: layerView, completion: finish)
                }
            case .reveal(let url, let maskURL, _, let light):
                guard let url = assetURL(url), let maskURL = assetURL(maskURL) else { continue }
                pending += 1
                loadReveal(url: url, maskURL: maskURL, light: LivingPosterView.makesLight ? light : nil, in: layerView, completion: finish)
            case .unsupported, .none:
                continue
            }
        }
        finish()
    }

    private func loadFrames(url: URL, in layerView: LayerView, completion: @escaping () -> Void) {
        loadAnimation(url: url, in: layerView) { animationView in
            if let animationView = animationView {
                layerView.overlayView = animationView
            } else {
                layerView.removeOverlay()
            }
            completion()
        }
    }

    /// The stills an overlay the app draws goes by, as they load: where each group of particles shows, or how strongly
    /// each pixel takes a light.
    private final class OverlayStills {
        var images: [CGImage?]
        var pending = 1
        var didFail = false

        init(count: Int) {
            images = Array(repeating: nil, count: count)
        }
    }

    /// A debug build can play the frames of particles instead of drawing them, to compare the two.
    private static var drawsParticles: Bool {
        #if DEBUG
        return UserDefaults.standard.bool(forKey: "LivingPoster.playsParticleFrames") == false
        #else
        return true
        #endif
    }

    /// A debug build can play the mask of a light instead of making it, to compare the two.
    private static var makesLight: Bool {
        #if DEBUG
        return UserDefaults.standard.bool(forKey: "LivingPoster.playsLightMasks") == false
        #else
        return true
        #endif
    }

    /// Particles the bundle describes are drawn from that description, and their frames stay on the server. A mask
    /// that won't load means the frames after all.
    private func loadParticles(_ particles: LivingPosterManifest.Particles, rect: CGRect, framesURL: URL, in layerView: LayerView,
                               completion: @escaping () -> Void) {
        // Particles that are all off the poster never show, so there's nothing to load.
        guard let frame = LivingPosterParticleSource.Frame(rect: rect, bundleSize: manifest.bundleSize) else {
            completion()
            return
        }
        let tracker = tracker
        let masks = OverlayStills(count: particles.systems.count)
        let finish: () -> Void = { [weak self] in
            masks.pending -= 1
            guard masks.pending == 0, let self = self, self.isCancelled == false else { return }
            guard masks.didFail == false else {
                self.loadFrames(url: framesURL, in: layerView, completion: completion)
                return
            }
            // The frames file names this layer of this bundle, so views drawing the same particles share them.
            let animationView = LivingPosterAnimationView(key: "particles:\(framesURL.absoluteString)", timeline: self.timeline) {
                LivingPosterParticleSource(particles: particles, frame: frame, masks: masks.images)
            }
            layerView.animationView = animationView
            animationView.prepare { didPrepare in
                if didPrepare, layerView.animationView === animationView {
                    layerView.particleRect = frame.rect
                    layerView.overlayView = animationView
                } else {
                    layerView.removeOverlay()
                }
                completion()
            }
        }

        for (index, system) in particles.systems.enumerated() {
            guard let name = system.maskURL else { continue }
            guard let url = assetURL(name) else {
                masks.didFail = true
                continue
            }
            masks.pending += 1
            let task = KingfisherManager.shared.retrieveImage(with: url, options: stillOptions) { result in
                // Kingfisher calls back on the main thread, as the options ask.
                MainActor.assumeIsolated {
                    tracker.note(result)
                    if let image = (try? result.get())?.image.cgImage {
                        masks.images[index] = image
                    } else {
                        masks.didFail = true
                    }
                    finish()
                }
            }
            if let task = task {
                layerView.maskTasks.append(task)
            }
        }
        finish()
    }

    /// The lit still, masked by the animated alpha of `maskURL`, or by the mask the app makes from `light`. Both must
    /// load.
    private func loadReveal(url: URL, maskURL: URL, light: LivingPosterManifest.Light?, in layerView: LayerView,
                            completion: @escaping () -> Void) {
        let tracker = tracker
        let litView = UIImageView()
        layerView.overlayView = litView
        layerView.litView = litView
        var pending = 2
        var didFail = false
        let finish: (Bool) -> Void = { didLoad in
            didFail = didFail || didLoad == false
            pending -= 1
            guard pending == 0 else { return }
            if didFail || layerView.litView !== litView {
                layerView.removeOverlay()
            } else {
                litView.mask = layerView.animationView
            }
            completion()
        }

        litView.kf.setImage(with: url, options: stillOptions) { result in
            tracker.note(result)
            finish((try? result.get()) != nil)
        }
        if let light = light {
            loadLight(light, maskURL: maskURL, in: layerView) { animationView in
                finish(animationView != nil)
            }
        } else {
            loadAnimation(url: maskURL, in: layerView) { animationView in
                finish(animationView != nil)
            }
        }
    }

    /// A light the bundle describes has its mask made from that description, and the mask's file stays on the server.
    /// A still that won't load, or that no mask can be made from, means the file after all. Calls back with the mask, or with nil when it can't play.
    private func loadLight(_ light: LivingPosterManifest.Light, maskURL: URL, in layerView: LayerView,
                           completion: @escaping (LivingPosterAnimationView?) -> Void) {
        let tracker = tracker
        let stills = OverlayStills(count: light.sources.count)
        let finish: () -> Void = { [weak self] in
            stills.pending -= 1
            guard stills.pending == 0, let self = self, self.isCancelled == false else { return }
            guard stills.didFail == false else {
                self.loadAnimation(url: maskURL, in: layerView, completion: completion)
                return
            }
            // The mask's file names this layer of this bundle, so views showing the same light share its frames.
            let animationView = LivingPosterAnimationView(key: "light:\(maskURL.absoluteString)", timeline: self.timeline) {
                LivingPosterLightSource(light: light, stills: stills.images)
            }
            layerView.animationView = animationView
            animationView.prepare { [weak self] didPrepare in
                guard layerView.animationView === animationView else {
                    completion(nil)
                    return
                }
                guard didPrepare else {
                    // Stills that loaded can still be ones no mask can be made from: the file is the mask then too.
                    guard let self = self, self.isCancelled == false else {
                        completion(nil)
                        return
                    }
                    self.loadAnimation(url: maskURL, in: layerView, completion: completion)
                    return
                }
                completion(animationView)
            }
        }

        for (index, source) in light.sources.enumerated() {
            guard let name = source.stillURL else { continue }
            guard let url = assetURL(name) else {
                stills.didFail = true
                continue
            }
            stills.pending += 1
            let task = KingfisherManager.shared.retrieveImage(with: url, options: stillOptions) { result in
                // Kingfisher calls back on the main thread, as the options ask.
                MainActor.assumeIsolated {
                    tracker.note(result)
                    if let image = (try? result.get())?.image.cgImage {
                        stills.images[index] = image
                    } else {
                        stills.didFail = true
                    }
                    finish()
                }
            }
            if let task = task {
                layerView.maskTasks.append(task)
            }
        }
        finish()
    }

    /// Calls back with the layer's animation, showing the frame the timeline is at, or with nil when it can't play.
    private func loadAnimation(url: URL, in layerView: LayerView, completion: @escaping (LivingPosterAnimationView?) -> Void) {
        let tracker = tracker
        let timeline = timeline
        layerView.animationTask = KingfisherManager.shared.retrieveImage(with: url, options: animationOptions) { [weak self] result in
            // Kingfisher calls back on the main thread, as the options ask.
            MainActor.assumeIsolated {
                tracker.note(result)
                guard let self = self, self.isCancelled == false, let data = (try? result.get())?.image.kf.frameSource?.data else {
                    completion(nil)
                    return
                }
                let animationView = LivingPosterAnimationView(data: data, url: url, timeline: timeline)
                layerView.animationView = animationView
                animationView.prepare { didPrepare in
                    guard didPrepare, layerView.animationView === animationView else {
                        completion(nil)
                        return
                    }
                    completion(animationView)
                }
            }
        }
    }

    /// An animation that was ready before the others waited for them. When the timeline played on meanwhile, because
    /// another view of the title is on screen, each moves to the frame it's at now, so they all show in step.
    private func catchUpOverlays(completion: @escaping () -> Void) {
        let animationViews = layerViews.compactMap(\.animationView)
        guard timeline.isPlaying, animationViews.isEmpty == false else {
            completion()
            return
        }
        var pending = animationViews.count
        for animationView in animationViews {
            animationView.catchUp {
                pending -= 1
                guard pending == 0 else { return }
                completion()
            }
        }
    }

    /// Puts the loaded overlays over their stills and starts them. `animated` fades them in when posters would.
    func showOverlays(animated: Bool = true) {
        guard isCancelled == false, isShowingOverlays == false else { return }
        let overlayViews = layerViews.compactMap(\.overlayView)
        guard overlayViews.isEmpty == false else { return }
        isShowingOverlays = true
        for layerView in layerViews {
            guard let overlayView = layerView.overlayView else { continue }
            overlayView.alpha = 0
            layerView.addSubview(overlayView)
            layerView.setNeedsLayout()
            layerView.layoutIfNeeded()
        }
        updatePlayback()
        guard animated, let duration = overlayFadeDuration, fadesCachedOverlays || tracker.didDownload else {
            overlayViews.forEach { $0.alpha = 1 }
            return
        }
        UIView.animate(withDuration: duration, delay: 0, options: [.curveEaseInOut, .allowUserInteraction]) {
            overlayViews.forEach { $0.alpha = 1 }
        }
    }

    // MARK: - Playback

    func resumeAnimations() {
        wantsPlayback = true
        updatePlayback()
    }

    func pauseAnimations() {
        wantsPlayback = false
        updatePlayback()
    }

    /// Animations play once they're on screen, for as long as the host wants them to. Instruments shows how many
    /// living posters play at once, and how many animated images that takes.
    private func updatePlayback() {
        let animationViews = layerViews.compactMap(\.animationView)
        let shouldPlay = wantsPlayback && isShowingOverlays && isCancelled == false && animationViews.isEmpty == false
        guard shouldPlay != isPlaying else { return }
        isPlaying = shouldPlay
        if shouldPlay {
            timeline.play()
            animationViews.forEach { $0.play() }
        } else {
            timeline.pause()
            // While another view of the title plays, this one goes on following the timeline out of sight, so it's
            // at the right frame the moment it shows again. Its animations leave the clock when the timeline stops.
            if isCancelled || timeline.isPlaying == false {
                animationViews.forEach { $0.pause() }
            }
        }
        LivingPosterView.playingCount += shouldPlay ? 1 : -1
        let label = signpostLabel
        let animatedCount = animationViews.count
        let playingCount = LivingPosterView.playingCount
        let position = timeline.position()
        let event: StaticString = shouldPlay ? "Play" : (isCancelled == false && timeline.isPlaying ? "Follow" : "Pause")
        LivingPosterView.signposter.emitEvent(event,
                                              "\(label, privacy: .public) at \(position, format: .fixed(precision: 2), privacy: .public) s, \(animatedCount, privacy: .public) animated images, \(playingCount, privacy: .public) posters playing")
    }

    /// Where each image came from: the network, the disk cache or the memory cache.
    private static func signpostSource(of result: Result<RetrieveImageResult, KingfisherError>) {
        guard let value = try? result.get() else { return }
        let source: String
        switch value.cacheType {
        case .none: source = "network"
        case .disk: source = "disk"
        case .memory: source = "memory"
        }
        let name = value.source.url?.lastPathComponent ?? ""
        signposter.emitEvent("Image", "\(source, privacy: .public) \(name, privacy: .public)")
    }

    private var signpostLabel: String {
        return "\(name) \(folderURL.lastPathComponent)"
    }

    func cancel() {
        isCancelled = true
        updatePlayback()
        for layerView in layerViews {
            layerView.stillView.kf.cancelDownloadTask()
            layerView.stillView.image = nil
            layerView.removeOverlay()
        }
    }

    // MARK: - Tilt

    /// `tilt` runs from -1 to 1 on each axis.
    func setTilt(_ tilt: CGPoint) {
        self.tilt = tilt
        applyTilt()
    }

    private func applyTilt() {
        let width = bounds.width
        for layerView in layerViews {
            let shift = CGFloat(layerView.model.shift) * width
            let shiftY = CGFloat(layerView.model.shiftY ?? layerView.model.shift) * width
            layerView.transform = CGAffineTransform(translationX: shift * tilt.x, y: shiftY * tilt.y)
        }
    }

    // MARK: - Helpers

    private func assetURL(_ name: String) -> URL? {
        return URL(string: name, relativeTo: folderURL)?.absoluteURL
    }
}

private extension CGRect {
    func resolved(in bounds: CGRect) -> CGRect {
        return CGRect(x: bounds.minX + minX * bounds.width,
                      y: bounds.minY + minY * bounds.height,
                      width: width * bounds.width,
                      height: height * bounds.height)
    }
}
