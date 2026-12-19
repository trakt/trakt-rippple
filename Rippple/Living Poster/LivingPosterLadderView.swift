//
//  LivingPosterLadderView.swift
//  Rippple
//
//  Created by Kevin Cador on 23/11/2026.
//  Copyright © Trakt. All rights reserved.
//

import UIKit

/// Shows a title's living poster in the bundle its size calls for. When that's the full one and it isn't on the device
/// yet, the small one fills the wait, at once when a row already has it and a third of the wait when not, and the full
/// one takes its place once everything it needs has loaded. Both are laid out the same and play from the same
/// timeline, so nothing moves and the animations carry on from the same frame: the poster only gets sharper.
final class LivingPosterLadderView: UIView {
    private enum Constant {
        /// The full bundle downloads behind the small one, which is what shows first.
        static let fullBundlePriority: Float = 0.25
    }

    /// How long the animations take to fade in over the stills; nil shows them at once.
    var overlayFadeDuration: TimeInterval? {
        didSet {
            views.forEach { $0.overlayFadeDuration = overlayFadeDuration }
        }
    }

    /// When false, animations fade in only when one of their images was downloaded, as posters do.
    var fadesCachedOverlays = true {
        didSet {
            views.forEach { $0.fadesCachedOverlays = fadesCachedOverlays }
        }
    }

    /// See `LivingPosterView.animates`.
    var animates = true {
        didSet {
            guard animates != oldValue else { return }
            views.forEach { $0.animates = animates }
        }
    }

    /// Whether what showed first had to be downloaded.
    private(set) var didDownloadStills = false
    /// The poster's width over its height, and how it tilts, once something shows.
    private(set) var posterAspect: CGFloat?
    private(set) var tiltSettings: LivingPosterManifest.Tilt?

    private let entry: LivingPosterIndex.Entry
    private let name: String
    private let isSmooth: Bool
    private var shownView: LivingPosterView?
    private var smallView: LivingPosterView?
    private var targetView: LivingPosterView?
    private var completion: ((Bool) -> Void)?
    private var posterSize: CGSize?
    /// The small bundle's manifest, until it's asked for.
    private var smallPath: String?
    private var isLoadingSmall = false
    private var didTargetFail = false
    private var isCancelled = false
    private var wantsPlayback = true
    private var tilt = CGPoint.zero

    private var views: [LivingPosterView] {
        return [shownView, smallView, targetView].compactMap { $0 }
    }

    /// `name` tells the posters apart in Instruments. See `LivingPosterView` for `isSmooth`.
    init(entry: LivingPosterIndex.Entry, name: String, isSmooth: Bool = false) {
        self.entry = entry
        self.name = name
        self.isSmooth = isSmooth
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Loading

    /// Loads the living poster for a view `pixelWidth` pixels wide. `posterSize` is the size of the poster it stands in
    /// for, or nil when it's fitted to the bundle's own shape. Calls back once, when it has something to show, or with
    /// false when the title gets the plain poster.
    func load(pixelWidth: CGFloat, posterSize: CGSize?, completion: @escaping (Bool) -> Void) {
        self.completion = completion
        self.posterSize = posterSize
        let path = entry.manifest(forWidth: pixelWidth)
        smallPath = path == entry.manifestSmall ? nil : entry.manifestSmall
        loadTarget(at: path, downloadPriority: smallPath == nil ? nil : Constant.fullBundlePriority)
        // A bundle whose stills are in memory is on screen by now.
        guard shownView == nil, isCancelled == false, smallPath != nil else { return }
        // The small bundle fills the wait for the full one. There's no wait to fill when the full one is on the device.
        let urls = stillURLs(at: path)
        guard urls.isEmpty == false else {
            loadSmall()
            return
        }
        Task { [weak self] in
            let hasStills = await LivingPosterCaching.hasStills(at: urls)
            guard let self = self, self.isCancelled == false, self.shownView == nil, hasStills == false else { return }
            self.loadSmall()
        }
    }

    /// Where every still of the bundle is, or nothing when the app doesn't have its manifest yet. A bundle shows only
    /// once they've all loaded, so one that's missing means a wait, or no poster at all without a network.
    private func stillURLs(at path: String) -> [URL] {
        guard let manifest = LivingPosterManager.shared.cachedManifest(at: path) else { return [] }
        let folderURL = LivingPosterAPIService.folderURL(forManifest: path)
        let names = manifest.layers.compactMap { $0.still?.url }
        let urls = names.compactMap { URL(string: $0, relativeTo: folderURL)?.absoluteURL }
        return urls.count == names.count ? urls : []
    }

    private func loadTarget(at path: String, downloadPriority: Float?) {
        LivingPosterManager.shared.manifest(at: path) { [weak self] manifest in
            guard let self = self, self.isCancelled == false else { return }
            guard let manifest = manifest, self.isValid(manifest, at: path) else {
                self.targetDidFail()
                return
            }
            let view = self.makeView(manifest, at: path, name: self.name, downloadPriority: downloadPriority)
            self.targetView = view
            view.loadStills { [weak self] didLoad in
                guard let self = self, self.targetView === view else { return }
                guard didLoad else {
                    #if DEBUG
                    print("Living poster \(path) shows the plain poster: a still failed")
                    #endif
                    self.targetDidFail()
                    return
                }
                self.targetDidLoadStills(view)
            }
        }
    }

    /// The small bundle is a third of the full one and what the rows play, so it's often on the device already. It
    /// gives way as soon as the full one has something to show.
    private func loadSmall() {
        guard let path = smallPath else { return }
        smallPath = nil
        isLoadingSmall = true
        LivingPosterManager.shared.manifest(at: path) { [weak self] manifest in
            guard let self = self, self.isCancelled == false, self.isLoadingSmall else { return }
            guard let manifest = manifest, self.isValid(manifest, at: path) else {
                self.smallDidFail()
                return
            }
            let view = self.makeView(manifest, at: path, name: "\(self.name) small", downloadPriority: nil)
            self.smallView = view
            view.loadStills { [weak self] didLoad in
                guard let self = self, self.smallView === view else { return }
                guard didLoad else {
                    self.smallDidFail()
                    return
                }
                self.isLoadingSmall = false
                self.show(view)
                view.loadOverlays()
            }
        }
    }

    /// The small bundle, when it's showing, stays up until every animation of the full one is ready at the frame the
    /// timeline is at, then they trade places between two frames. When the full one can't play all the small one does,
    /// the small one stays: a sharper poster isn't worth one that stops moving.
    private func targetDidLoadStills(_ view: LivingPosterView) {
        guard let smallView = smallView, smallView === shownView, smallView.isShowingOverlays else {
            replaceShownView(with: view)
            view.loadOverlays()
            return
        }
        view.loadOverlays(showsWhenReady: false) { [weak self] in
            guard let self = self, self.targetView === view else { return }
            guard view.overlayCount >= smallView.overlayCount else {
                self.targetDidFail()
                return
            }
            self.replaceShownView(with: view)
            view.showOverlays(animated: false)
        }
    }

    /// A small bundle that's already showing is still the living poster, so it stays. One that hasn't shown yet may
    /// be all the device has, so it gets its turn before the plain poster does.
    private func targetDidFail() {
        targetView?.cancel()
        targetView = nil
        guard shownView == nil else { return }
        didTargetFail = true
        guard isLoadingSmall == false else { return }
        guard smallPath == nil else {
            loadSmall()
            return
        }
        finish(false)
    }

    /// Without the small bundle the title waits for the full one, or gets the plain poster when that one failed too.
    private func smallDidFail() {
        smallView?.cancel()
        smallView = nil
        isLoadingSmall = false
        guard didTargetFail, shownView == nil else { return }
        finish(false)
    }

    private func replaceShownView(with view: LivingPosterView) {
        let previousView = shownView
        show(view)
        previousView?.cancel()
        previousView?.removeFromSuperview()
        // A small bundle that was still loading has nothing left to load for.
        smallView?.cancel()
        smallView = nil
        isLoadingSmall = false
    }

    private func show(_ view: LivingPosterView) {
        let isFirst = shownView == nil
        view.frame = bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.setTilt(tilt)
        addSubview(view)
        shownView = view
        guard isFirst else { return }
        didDownloadStills = view.didDownloadStills
        posterAspect = CGFloat(view.manifest.poster.width / view.manifest.poster.height)
        tiltSettings = view.manifest.tilt
        finish(true)
    }

    private func finish(_ didLoad: Bool) {
        let completion = completion
        self.completion = nil
        completion?(didLoad)
    }

    private func makeView(_ manifest: LivingPosterManifest, at path: String, name: String, downloadPriority: Float?) -> LivingPosterView {
        let view = LivingPosterView(manifest: manifest, path: path, name: name, downloadPriority: downloadPriority, isSmooth: isSmooth)
        view.overlayFadeDuration = overlayFadeDuration
        view.fadesCachedOverlays = fadesCachedOverlays
        view.animates = animates
        if wantsPlayback == false {
            view.pauseAnimations()
        }
        return view
    }

    private func isValid(_ manifest: LivingPosterManifest, at path: String) -> Bool {
        do {
            try manifest.validate(posterSize: posterSize, posterRef: entry.tmdbPoster)
            return true
        } catch {
            #if DEBUG
            print("Living poster \(path) shows the plain poster: \(error)")
            #endif
            return false
        }
    }

    // MARK: - Playback

    func resumeAnimations() {
        wantsPlayback = true
        views.forEach { $0.resumeAnimations() }
    }

    func pauseAnimations() {
        wantsPlayback = false
        views.forEach { $0.pauseAnimations() }
    }

    func cancel() {
        isCancelled = true
        completion = nil
        views.forEach { $0.cancel() }
        shownView?.removeFromSuperview()
        shownView = nil
        smallView = nil
        targetView = nil
        smallPath = nil
        isLoadingSmall = false
    }

    /// `tilt` runs from -1 to 1 on each axis.
    func setTilt(_ tilt: CGPoint) {
        self.tilt = tilt
        shownView?.setTilt(tilt)
    }
}
