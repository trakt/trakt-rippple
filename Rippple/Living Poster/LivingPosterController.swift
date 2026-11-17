//
//  LivingPosterController.swift
//  Rippple
//
//  Created by Kevin Cador on 06/11/2026.
//  Copyright © Trakt. All rights reserved.
//

import Receiver
import UIKit

/// Shows a poster's living version over it once the plain poster has loaded and stayed on screen for a moment, and
/// takes it away when the poster leaves the screen or the user stops being eligible. A title known to have one can
/// skip the plain poster: the card then waits for the living version, and gets the plain poster only if that fails.
/// Any loaded poster tilts, living or not.
final class LivingPosterController {
    private enum Constant {
        static let appearanceDelay: TimeInterval = 0.3
        static let perspective: CGFloat = -1 / 1000
        /// Share of the bundle's full tilt that the poster reaches; beyond it, the layers separate enough to break the illusion.
        static let tiltRange: CGFloat = 0.625
        static let liftShadowOpacity: Float = 0.35
        static let liftShadowRadius: CGFloat = 18
        static let liftShadowOffset: CGFloat = 12
        /// The tilt of a poster with no living version, or whose bundle gives none.
        static let maximumDegrees: Double = 6
        static let liftScale: Double = 1.04
        /// Matches the plain poster's fade.
        static let heldFadeDuration: TimeInterval = 0.15
    }

    /// The living version is on screen in place of a plain poster that was never loaded.
    var onLivingPosterShown: (() -> Void)?
    /// The plain poster was held back for a living version that won't show after all.
    var onPlainPosterNeeded: (() -> Void)?
    private(set) var isPlainPosterHeld = false

    private weak var gestureView: UIView?
    private weak var cardView: UIImageView?
    private let disposeBag = DisposeBag()
    private var observers = [NSObjectProtocol]()

    private var media: MediaModel?
    private var isPosterLoaded = false
    private var isDisplayed = true
    /// A manifest request can't be cancelled, so this outlives a tear down until the request answers.
    private var isLoading = false
    private var pendingStart: DispatchWorkItem?
    private var livingView: LivingPosterView?
    /// Set from giving way to another living poster until the plain poster that replaces this one has loaded.
    private var isYielding = false
    private var tiltController: LivingPosterTiltController?
    private let liftView = UIView()
    private let liftClipView = UIView()
    /// Stands in for the poster while it tilts when there's no living version to lift.
    private let stillView = UIImageView()
    private weak var raisedCell: UITableViewCell?

    /// Gestures go on `gestureView`; the layers go inside `cardView`, the plain poster, and take its clipping and border.
    init(gestureView: UIView, cardView: UIImageView) {
        self.gestureView = gestureView
        self.cardView = cardView

        liftView.isUserInteractionEnabled = false
        liftView.layer.shadowColor = UIColor.black.cgColor
        liftView.layer.shadowOpacity = 0
        liftClipView.layer.masksToBounds = true
        liftClipView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        liftView.addSubview(liftClipView)
        stillView.clipsToBounds = true

        let center = NotificationCenter.default
        let update: (Notification) -> Void = { [weak self] _ in
            guard let self = self else { return }
            self.update()
        }
        observers = [
            center.addObserver(forName: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil, queue: .main, using: update),
            center.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main, using: update),
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                guard let self = self else { return }
                self.livingView?.pauseAnimations()
            },
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                guard let self = self else { return }
                self.livingView?.resumeAnimations()
            }
        ]

        onAnimatedPostersEnabledChangedReceiver.listen { [weak self] _ in
            guard let self = self else { return }
            self.update()
        }.disposed(by: disposeBag)
    }

    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        tearDown()
        removeTilt()
    }

    // MARK: - Inputs

    func setMedia(_ media: MediaModel?) {
        tearDown()
        removeTilt()
        self.media = media
        isPosterLoaded = false
        isPlainPosterHeld = false
        isYielding = false
    }

    /// Holds the plain poster back when the title has a living version to show instead, and says whether it did.
    func holdPlainPosterIfLiving() -> Bool {
        guard isExpectingLivingPoster else { return false }
        isPlainPosterHeld = true
        update()
        return true
    }

    /// A table keeps the rows it stops showing in the window, hidden, so the host says when its row shows.
    func setDisplayed(_ isDisplayed: Bool) {
        self.isDisplayed = isDisplayed
        update()
    }

    func posterDidLoad(_ didLoad: Bool) {
        isPosterLoaded = didLoad
        // This poster stays plain for now: coming alive again would take over from the poster it just gave way to,
        // and the two would go on replacing each other.
        guard isYielding == false else {
            isYielding = false
            updateTilt()
            return
        }
        update()
    }

    /// Called when anything that decides whether to show it changes, such as the poster moving in or out of a window.
    func update() {
        if isPlainPosterHeld, isExpectingLivingPoster == false {
            releasePlainPoster()
        }
        updateTilt()
        guard canShow else {
            tearDown()
            return
        }
        guard livingView == nil, pendingStart == nil, isLoading == false else { return }
        // With nothing else on the card, waiting only keeps the loading indicator up longer.
        guard isPlainPosterHeld == false else {
            start()
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.pendingStart = nil
            self.start()
        }
        pendingStart = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Constant.appearanceDelay, execute: work)
    }

    /// Another living poster took over. A card that skipped its plain poster is empty without the living one, so it
    /// gets the plain poster now.
    func deactivate() {
        tearDown()
        guard isPlainPosterHeld else { return }
        isYielding = true
        releasePlainPoster()
    }

    // MARK: - Loading

    private var entry: LivingPosterIndex.Entry? {
        return LivingPosterManager.shared.entry(for: media)
    }

    private var isExpectingLivingPoster: Bool {
        return LivingPosterManager.shared.isEligible && entry != nil
    }

    private var canShow: Bool {
        return (isPosterLoaded || isPlainPosterHeld)
            && isDisplayed
            && gestureView?.window != nil
            && isExpectingLivingPoster
    }

    /// The living version won't show, so the card gets the plain poster after all.
    private func releasePlainPoster() {
        guard isPlainPosterHeld else { return }
        isPlainPosterHeld = false
        onPlainPosterNeeded?()
    }

    private func start() {
        guard canShow, let entry = entry else { return }
        let requestedMedia = media
        isLoading = true

        LivingPosterManager.shared.manifest(at: entry.manifest) { [weak self] manifest in
            guard let self = self else { return }
            // The poster may have changed or left the screen since, so it starts over from where it is now.
            guard self.canShow, self.media == requestedMedia, self.entry == entry else {
                self.isLoading = false
                self.update()
                return
            }
            // A held-back poster has no image yet, so the card's own shape stands in for it.
            guard let manifest = manifest, let cardView = self.cardView,
                  let posterSize = cardView.image?.size ?? (self.isPlainPosterHeld ? cardView.bounds.size : nil) else {
                self.isLoading = false
                self.releasePlainPoster()
                return
            }
            do {
                try manifest.validate(posterSize: posterSize, posterRef: entry.tmdbPoster)
            } catch {
                #if DEBUG
                print("Living poster \(entry.manifest) shows the plain poster: \(error)")
                #endif
                self.isLoading = false
                self.releasePlainPoster()
                return
            }

            let livingView = LivingPosterView(manifest: manifest, folderURL: LivingPosterAPIService.folderURL(forManifest: entry.manifest))
            self.livingView = livingView
            livingView.loadStills { [weak self] didLoad in
                guard let self = self, self.livingView === livingView else { return }
                self.isLoading = false
                guard didLoad, self.canShow, let cardView = self.cardView else {
                    #if DEBUG
                    print("Living poster \(entry.manifest) shows the plain poster: a still failed")
                    #endif
                    self.tearDown()
                    if didLoad == false {
                        self.releasePlainPoster()
                    }
                    return
                }
                self.show(livingView, in: cardView)
            }
        }
    }

    /// The stills reproduce the poster, so over a plain one the stack goes in with no transition and only the overlays
    /// fade in. On an empty card the stack fades in the way a plain poster would.
    private func show(_ livingView: LivingPosterView, in cardView: UIImageView) {
        livingView.frame = cardView.bounds
        livingView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        cardView.addSubview(livingView)
        if isPlainPosterHeld {
            livingView.alpha = 0
            UIView.animate(withDuration: Constant.heldFadeDuration) {
                livingView.alpha = 1
            }
        }
        LivingPosterManager.shared.activate(self)
        livingView.loadOverlays()
        updateTilt()
        if isPlainPosterHeld {
            onLivingPosterShown?()
        }
    }

    private func tearDown() {
        pendingStart?.cancel()
        pendingStart = nil
        if let livingView = livingView {
            isLoading = false
            livingView.cancel()
            livingView.removeFromSuperview()
            self.livingView = nil
            lower()
            LivingPosterManager.shared.resign(self)
        }
    }

    // MARK: - Tilt

    /// The living version once it's on the card. While its stills load, the plain poster is still what shows and tilts.
    private var shownLivingView: LivingPosterView? {
        return livingView?.superview == nil ? nil : livingView
    }

    /// Tilting is the user's own gesture, so it doesn't wait for the living version, only skips Reduce Motion.
    private var canTilt: Bool {
        return (isPosterLoaded || shownLivingView != nil)
            && isDisplayed
            && gestureView?.window != nil
            && UIAccessibility.isReduceMotionEnabled == false
    }

    private func updateTilt() {
        guard canTilt else {
            removeTilt()
            return
        }
        guard tiltController == nil, let gestureView = gestureView else { return }
        let tiltController = LivingPosterTiltController(view: gestureView)
        tiltController.onUpdate = { [weak self] tilt, lift in
            guard let self = self else { return }
            self.apply(tilt: tilt, lift: lift)
        }
        self.tiltController = tiltController
    }

    private func removeTilt() {
        tiltController?.invalidate()
        tiltController = nil
        settle()
    }

    private func apply(tilt input: CGPoint, lift: CGFloat) {
        guard let cardView = cardView else { return }
        let tilt = CGPoint(x: input.x * Constant.tiltRange, y: input.y * Constant.tiltRange)
        shownLivingView?.setTilt(tilt)

        guard tilt != .zero || lift > 0 else {
            settle()
            return
        }
        raise(from: cardView)

        let maximumAngle = CGFloat(shownLivingView?.manifest.tilt?.maxDegrees ?? Constant.maximumDegrees) * .pi / 180
        let liftScale = CGFloat(shownLivingView?.manifest.tilt?.liftScale ?? Constant.liftScale)
        // The edge that leans back shrinks; growing by as much keeps the card over its resting frame, so nothing
        // behind it ever shows.
        let size = cardView.bounds.size
        let depth = (abs(sin(tilt.x * maximumAngle)) * size.width + abs(sin(tilt.y * maximumAngle)) * size.height) / 2
        let coverScale = 1 / ((1 - depth * abs(Constant.perspective)) * cos(max(abs(tilt.x), abs(tilt.y)) * maximumAngle))
        let scale = max(coverScale, 1 + (liftScale - 1) * lift)
        var transform = CATransform3DIdentity
        transform.m34 = Constant.perspective
        transform = CATransform3DRotate(transform, tilt.x * maximumAngle, 0, 1, 0)
        transform = CATransform3DRotate(transform, -tilt.y * maximumAngle, 1, 0, 0)
        transform = CATransform3DScale(transform, scale, scale, 1)
        liftView.layer.transform = transform
        liftView.layer.shadowOpacity = Constant.liftShadowOpacity * Float(lift)
        liftView.layer.shadowOffset = CGSize(width: 0, height: Constant.liftShadowOffset * lift)
    }

    // MARK: - Lift

    /// The card clips to the rounded media card it sits in, so while it tilts the living stack, or a still of the poster,
    /// moves into a copy of the card placed in the cell, over everything else, where it can grow past the card and over
    /// the rows around it.
    private func raise(from cardView: UIImageView) {
        let content: UIView = shownLivingView ?? stillView
        guard content.superview !== liftClipView, let gestureView = gestureView else { return }
        let cell = sequence(first: gestureView, next: \.superview).first { $0 is UITableViewCell } as? UITableViewCell
        let host: UIView = cell?.contentView ?? gestureView

        let bounds = cardView.bounds
        liftView.layer.transform = CATransform3DIdentity
        liftView.bounds = bounds
        liftView.center = cardView.convert(CGPoint(x: bounds.midX, y: bounds.midY), to: host)
        // Siblings are depth-sorted against the tilted card, so without this the half that leans back would let the
        // card underneath cut through.
        liftView.layer.zPosition = bounds.width + bounds.height
        liftView.layer.shadowRadius = Constant.liftShadowRadius
        liftView.layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: cardView.layer.cornerRadius).cgPath
        liftClipView.frame = bounds
        liftClipView.layer.cornerRadius = cardView.layer.cornerRadius
        liftClipView.layer.cornerCurve = cardView.layer.cornerCurve
        liftClipView.layer.borderWidth = cardView.layer.borderWidth
        liftClipView.layer.borderColor = cardView.layer.borderColor

        host.addSubview(liftView)
        stillView.image = cardView.image
        stillView.contentMode = cardView.contentMode
        // A living version that shows up mid-tilt takes the still's place.
        stillView.removeFromSuperview()
        content.frame = bounds
        liftClipView.addSubview(content)
        cell?.layer.zPosition = 1
        raisedCell = cell
    }

    /// Back inside the card at rest, where it looks exactly the same.
    private func settle() {
        if let livingView = shownLivingView, let cardView = cardView, livingView.superview === liftClipView {
            livingView.frame = cardView.bounds
            cardView.addSubview(livingView)
        }
        stillView.removeFromSuperview()
        stillView.image = nil
        lower()
    }

    private func lower() {
        liftView.removeFromSuperview()
        liftView.layer.transform = CATransform3DIdentity
        liftView.layer.shadowOpacity = 0
        raisedCell?.layer.zPosition = 0
        raisedCell = nil
    }
}
