//
//  LivingPosterPreviewView.swift
//  Rippple
//
//  Created by Kevin Cador on 17/11/2026.
//  Copyright © Trakt. All rights reserved.
//

import Receiver
import UIKit

/// Plays a title's living poster over a small poster: the same layered bundle as the detail card, without tilt, in the
/// size that fits the view. A poster view puts it over itself and gives it the title it shows; everything else happens
/// here. It stays hidden until the stills have loaded, fills the view the way the plain poster does, and follows the
/// Animate Posters setting, Reduce Motion, Low Power Mode and the index on its own.
final class LivingPosterPreviewView: UIView {
    private enum Constant {
        /// Motion doesn't read on a thumbnail narrower than this, so it shows its layers without their animations.
        static let minimumWidth: CGFloat = 50
        /// A poster this wide plays at 60 frames a second, twice what bundles are made at: motion that large shows
        /// the difference, and there are only so many posters that size on a screen. The bigger posters of a rail
        /// are 166 points wide, the smaller ones 100.
        static let smoothWidth: CGFloat = 150
    }

    fileprivate static let visibilityInterval: TimeInterval = 0.5

    /// The title the poster underneath shows, or nil when it shows something that has no living poster.
    var media: MediaModel? {
        didSet {
            guard media != oldValue else { return }
            // A bundle that failed for one title gets another go the next time the view shows it.
            failedPath = nil
            setNeedsLoad()
        }
    }

    /// A context menu preview: UIKit keeps the view off screen and mirrors it into the menu, so it plays whenever it's
    /// in a window.
    var isInContextMenuPreview = false

    /// The host poster's own fade, so the living poster appears the way the plain one would: nil never fades.
    var transitionDuration: TimeInterval?
    /// When false, it fades in only when something had to be downloaded.
    var fadesCachedImages = true

    /// Called when the living poster won't show after all, so the host shows its plain poster instead.
    var onPlainPosterNeeded: (() -> Void)?

    /// Whether the living poster should show, so the host can leave its plain poster out: two pictures of the same
    /// poster never quite line up, and swapping one for the other shows a shift.
    var isExpectingLivingPoster: Bool {
        guard media != nil, let entry = LivingPosterManager.shared.entry(for: media) else { return false }
        return failedPath == nil || [entry.manifest, entry.manifestSmall].contains(failedPath) == false
    }

    private let disposeBag = DisposeBag()
    private var needsLoad = false
    private var manifestPath: String?
    private var failedPath: String?
    private var livingView: LivingPosterLadderView?
    private var isSmooth = false
    private var isPlaying = false

    /// Shows the living poster of `media` over `host`, making the view the first time a poster has a title to give it.
    static func show(_ media: MediaModel?, over host: UIView, in view: inout LivingPosterPreviewView?) {
        if view == nil, media != nil {
            view = LivingPosterPreviewView(over: host)
        }
        view?.media = media
    }

    private init(over host: UIView) {
        super.init(frame: host.bounds)
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        isUserInteractionEnabled = false
        clipsToBounds = true
        isHidden = true
        host.addSubview(self)

        onAnimatedPostersEnabledChangedReceiver.listen { [weak self] _ in
            guard let self = self else { return }
            self.updateAnimates()
        }.disposed(by: disposeBag)
        onLivingPosterIndexChangedReceiver.listen { [weak self] _ in
            guard let self = self else { return }
            self.setNeedsLoad()
        }.disposed(by: disposeBag)

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(animatesChanged), name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        center.addObserver(self, selector: #selector(animatesChanged), name: .NSProcessInfoPowerStateDidChange, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Whether to play, and how many frames a second, comes from the view's bounds, so loading waits for a layout.
    override func layoutSubviews() {
        super.layoutSubviews()
        layoutLivingView()
        // A poster resized past the width that plays smoothly is made again at its new rate.
        if livingView != nil, isSmooth != isWideEnoughForSmooth {
            needsLoad = true
        }
        loadIfNeeded()
        updateAnimates()
    }

    private var isWideEnoughForSmooth: Bool {
        return bounds.width >= Constant.smoothWidth
    }

    /// Fills the view and keeps the poster's shape, cropping what's left over, as the plain poster does.
    private func layoutLivingView() {
        guard let livingView = livingView else { return }
        guard let aspect = livingView.posterAspect, bounds.height > 0, aspect > 0 else {
            livingView.frame = bounds
            return
        }
        let size = bounds.width / bounds.height > aspect
            ? CGSize(width: bounds.width, height: bounds.width / aspect)
            : CGSize(width: bounds.height * aspect, height: bounds.height)
        livingView.frame = CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
    }

    /// Back in a window, it plays at once rather than at the next visibility check.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, livingView != nil else { return }
        updatePlayback()
    }

    /// The power state change can come from any thread.
    @objc private func animatesChanged() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.updateAnimates()
        }
    }

    private func updateAnimates() {
        guard let livingView = livingView, livingView.animates != animates else { return }
        livingView.animates = animates
        updatePlayback()
    }

    private var animates: Bool {
        return LivingPosterManager.shared.animates && bounds.width >= Constant.minimumWidth
    }

    private func setNeedsLoad() {
        needsLoad = true
        setNeedsLayout()
    }

    private func loadIfNeeded() {
        guard needsLoad, bounds.width > 0 else { return }
        needsLoad = false

        let pixelWidth = bounds.width * traitCollection.displayScale
        let entry = isExpectingLivingPoster ? LivingPosterManager.shared.entry(for: media) : nil
        // A host may have held its plain poster back for a living poster that won't show after all, so it's told
        // every time, not only when a living poster stops showing.
        guard let entry = entry else {
            if manifestPath != nil {
                manifestPath = nil
                tearDown()
            }
            onPlainPosterNeeded?()
            return
        }
        let path = entry.manifest(forWidth: pixelWidth)
        let isSmooth = isWideEnoughForSmooth
        guard path != manifestPath || isSmooth != self.isSmooth else { return }
        manifestPath = path
        self.isSmooth = isSmooth
        tearDown()

        let livingView = LivingPosterLadderView(entry: entry, name: "row", isSmooth: isSmooth)
        livingView.overlayFadeDuration = transitionDuration
        livingView.fadesCachedOverlays = fadesCachedImages
        livingView.animates = animates
        livingView.frame = bounds
        addSubview(livingView)
        self.livingView = livingView
        livingView.load(pixelWidth: pixelWidth, posterSize: nil) { [weak self] didLoad in
            guard let self = self, self.livingView === livingView else { return }
            guard didLoad else {
                self.fail(path)
                return
            }
            self.layoutLivingView()
            self.reveal(didDownload: livingView.didDownloadStills)
        }
    }

    private func fail(_ path: String) {
        failedPath = path
        manifestPath = nil
        tearDown()
        onPlainPosterNeeded?()
    }

    private func tearDown() {
        livingView?.cancel()
        livingView?.removeFromSuperview()
        livingView = nil
        isPlaying = false
        isHidden = true
    }

    private func reveal(didDownload: Bool) {
        LivingPosterPreviewVisibility.shared.watch(self)
        isPlaying = true
        isHidden = false
        guard let duration = transitionDuration, fadesCachedImages || didDownload else {
            alpha = 1
            return
        }
        alpha = 0
        UIView.animate(withDuration: duration) { [weak self] in
            guard let self = self else { return }
            self.alpha = 1
        }
    }
}

// MARK: - Visibility

extension LivingPosterPreviewView {
    private var isOnScreen: Bool {
        guard let window = window else { return false }
        var view: UIView? = self
        while let current = view {
            if current.isHidden { return false }
            view = current.superview
        }
        return isInContextMenuPreview || convert(bounds, to: nil).intersects(window.bounds)
    }

    /// A poster whose animations are off has nothing to pause, so it isn't looked for on screen.
    fileprivate func updatePlayback() {
        guard let livingView = livingView, livingView.animates else { return }
        let isOnScreen = isOnScreen
        guard isOnScreen != isPlaying else { return }
        isPlaying = isOnScreen
        if isOnScreen {
            livingView.resumeAnimations()
        } else {
            livingView.pauseAnimations()
        }
    }
}

/// Pauses the previews that are out of sight. A table or collection keeps cells in the window that it doesn't show,
/// hidden for reuse or laid out past its edge, and an animated image view goes on playing there, so a slow timer checks
/// the loaded previews. It runs only while there are some.
private final class LivingPosterPreviewVisibility: NSObject {
    static let shared = LivingPosterPreviewVisibility()

    private let views = NSHashTable<LivingPosterPreviewView>.weakObjects()
    private var timer: Timer?

    func watch(_ view: LivingPosterPreviewView) {
        views.add(view)
        guard timer == nil else { return }
        let timer = Timer(timeInterval: LivingPosterPreviewView.visibilityInterval, target: self, selector: #selector(check), userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    @objc private func check() {
        let views = views.allObjects
        guard views.isEmpty == false else {
            timer?.invalidate()
            timer = nil
            return
        }
        views.forEach { $0.updatePlayback() }
    }
}
