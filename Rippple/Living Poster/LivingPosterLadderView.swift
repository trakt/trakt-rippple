//
//  LivingPosterLadderView.swift
//  Rippple
//
//  Created by Kevin Cador on 23/11/2026.
//  Copyright © Trakt. All rights reserved.
//

import UIKit

/// Shows a title's living poster in the bundle its size calls for. When that's the full one and the small one is
/// already on the device, the small one shows first, right away, and the full one takes its place once everything it
/// needs has loaded. Both are laid out the same and play from the same timeline, so nothing moves and the animations
/// carry on from the same frame: the poster only gets sharper.
final class LivingPosterLadderView: UIView {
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

    /// Whether what showed first had to be downloaded.
    private(set) var didDownloadStills = false
    /// The poster's width over its height, and how it tilts, once something shows.
    private(set) var posterAspect: CGFloat?
    private(set) var tiltSettings: LivingPosterManifest.Tilt?

    private let entry: LivingPosterIndex.Entry
    private let name: String
    private var shownView: LivingPosterView?
    private var smallView: LivingPosterView?
    private var targetView: LivingPosterView?
    private var completion: ((Bool) -> Void)?
    private var isCancelled = false
    private var wantsPlayback = true
    private var tilt = CGPoint.zero

    private var views: [LivingPosterView] {
        return [shownView, smallView, targetView].compactMap { $0 }
    }

    /// `name` tells the posters apart in Instruments.
    init(entry: LivingPosterIndex.Entry, name: String) {
        self.entry = entry
        self.name = name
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
        let path = entry.manifest(forWidth: pixelWidth)
        loadTarget(at: path, posterSize: posterSize)
        // A bundle whose stills are in memory is on screen by now.
        guard shownView == nil, isCancelled == false, path != entry.manifestSmall, let smallPath = entry.manifestSmall,
              let manifest = LivingPosterManager.shared.cachedManifest(at: smallPath),
              isValid(manifest, at: smallPath, posterSize: posterSize) else { return }
        loadSmall(manifest, at: smallPath)
    }

    private func loadTarget(at path: String, posterSize: CGSize?) {
        LivingPosterManager.shared.manifest(at: path) { [weak self] manifest in
            guard let self = self, self.isCancelled == false else { return }
            guard let manifest = manifest, self.isValid(manifest, at: path, posterSize: posterSize) else {
                self.targetDidFail()
                return
            }
            let view = self.makeView(manifest, at: path, name: self.name, cacheOnly: false)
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

    /// Only what the device already has: the small bundle is there to fill the wait, not to add to it.
    private func loadSmall(_ manifest: LivingPosterManifest, at path: String) {
        let view = makeView(manifest, at: path, name: "\(name) small", cacheOnly: true)
        smallView = view
        view.loadStills { [weak self] didLoad in
            guard let self = self, self.smallView === view else { return }
            guard didLoad, self.shownView == nil else {
                view.cancel()
                self.smallView = nil
                return
            }
            self.show(view)
            view.loadOverlays()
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

    /// A small bundle that's already showing is still the living poster, so it stays.
    private func targetDidFail() {
        targetView?.cancel()
        targetView = nil
        guard shownView == nil else { return }
        smallView?.cancel()
        smallView = nil
        finish(false)
    }

    private func replaceShownView(with view: LivingPosterView) {
        let previousView = shownView
        show(view)
        previousView?.cancel()
        previousView?.removeFromSuperview()
        smallView = nil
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

    private func makeView(_ manifest: LivingPosterManifest, at path: String, name: String, cacheOnly: Bool) -> LivingPosterView {
        let view = LivingPosterView(manifest: manifest, folderURL: LivingPosterAPIService.folderURL(forManifest: path),
                                    name: name, cacheOnly: cacheOnly)
        view.overlayFadeDuration = overlayFadeDuration
        view.fadesCachedOverlays = fadesCachedOverlays
        if wantsPlayback == false {
            view.pauseAnimations()
        }
        return view
    }

    private func isValid(_ manifest: LivingPosterManifest, at path: String, posterSize: CGSize?) -> Bool {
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
    }

    /// `tilt` runs from -1 to 1 on each axis.
    func setTilt(_ tilt: CGPoint) {
        self.tilt = tilt
        shownView?.setTilt(tilt)
    }
}
