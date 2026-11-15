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
/// takes it away when the poster leaves the screen or the user stops being eligible. The plain poster stays underneath
/// as the loading state and the fallback.
final class LivingPosterController {
    private enum Constant {
        static let appearanceDelay: TimeInterval = 0.3
        static let perspective: CGFloat = -1 / 1000
        /// Share of the bundle's full tilt that the poster reaches; beyond it, the layers separate enough to break the illusion.
        static let tiltRange: CGFloat = 0.625
        static let liftShadowOpacity: Float = 0.35
        static let liftShadowRadius: CGFloat = 18
        static let liftShadowOffset: CGFloat = 12
    }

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
    private var tiltController: LivingPosterTiltController?
    private let liftView = UIView()
    private let liftClipView = UIView()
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
    }

    // MARK: - Inputs

    func setMedia(_ media: MediaModel?) {
        tearDown()
        self.media = media
        isPosterLoaded = false
    }

    /// A table keeps the rows it stops showing in the window, hidden, so the host says when its row shows.
    func setDisplayed(_ isDisplayed: Bool) {
        self.isDisplayed = isDisplayed
        update()
    }

    func posterDidLoad(_ didLoad: Bool) {
        isPosterLoaded = didLoad
        update()
    }

    /// Called when anything that decides whether to show it changes, such as the poster moving in or out of a window.
    func update() {
        guard canShow else {
            tearDown()
            return
        }
        guard livingView == nil, pendingStart == nil, isLoading == false else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.pendingStart = nil
            self.start()
        }
        pendingStart = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Constant.appearanceDelay, execute: work)
    }

    /// Another living poster took over.
    func deactivate() {
        tearDown()
    }

    // MARK: - Loading

    private var entry: LivingPosterIndex.Entry? {
        return LivingPosterManager.shared.entry(for: media)
    }

    private var canShow: Bool {
        return isPosterLoaded
            && isDisplayed
            && gestureView?.window != nil
            && LivingPosterManager.shared.isEligible
            && entry != nil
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
            guard let manifest = manifest, let posterSize = self.cardView?.image?.size else {
                self.isLoading = false
                return
            }
            do {
                try manifest.validate(posterSize: posterSize, posterRef: entry.tmdbPoster)
            } catch {
                #if DEBUG
                print("Living poster \(entry.manifest) shows the plain poster: \(error)")
                #endif
                self.isLoading = false
                return
            }

            let livingView = LivingPosterView(manifest: manifest, folderURL: LivingPosterAPIService.folderURL(forManifest: entry.manifest))
            self.livingView = livingView
            livingView.loadStills { [weak self] didLoad in
                guard let self = self, self.livingView === livingView else { return }
                self.isLoading = false
                guard didLoad, self.canShow, let cardView = self.cardView, let gestureView = self.gestureView else {
                    #if DEBUG
                    print("Living poster \(entry.manifest) shows the plain poster: a still failed")
                    #endif
                    self.tearDown()
                    return
                }
                self.show(livingView, in: cardView, gestureView: gestureView)
            }
        }
    }

    /// The stills reproduce the poster, so the stack goes in with no transition; only the overlays fade in.
    private func show(_ livingView: LivingPosterView, in cardView: UIImageView, gestureView: UIView) {
        livingView.frame = cardView.bounds
        livingView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        cardView.addSubview(livingView)
        LivingPosterManager.shared.activate(self)

        let tiltController = LivingPosterTiltController(view: gestureView)
        tiltController.onUpdate = { [weak self] tilt, lift in
            guard let self = self else { return }
            self.apply(tilt: tilt, lift: lift)
        }
        self.tiltController = tiltController

        livingView.loadOverlays()
    }

    private func tearDown() {
        pendingStart?.cancel()
        pendingStart = nil
        tiltController?.invalidate()
        tiltController = nil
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

    private func apply(tilt input: CGPoint, lift: CGFloat) {
        guard let livingView = livingView, let cardView = cardView else { return }
        let tilt = CGPoint(x: input.x * Constant.tiltRange, y: input.y * Constant.tiltRange)
        livingView.setTilt(tilt)

        guard tilt != .zero || lift > 0 else {
            settle(livingView, in: cardView)
            return
        }
        raise(livingView, from: cardView)

        let maximumAngle = CGFloat(livingView.manifest.tilt?.maxDegrees ?? 0) * .pi / 180
        let liftScale = CGFloat(livingView.manifest.tilt?.liftScale ?? 1)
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

    /// The card clips to the rounded media card it sits in, so while it tilts the stack moves into a copy of the card
    /// placed in the cell, over everything else, where it can grow past the card and over the rows around it.
    private func raise(_ livingView: LivingPosterView, from cardView: UIImageView) {
        guard livingView.superview !== liftClipView, let gestureView = gestureView else { return }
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
        livingView.frame = bounds
        liftClipView.addSubview(livingView)
        cell?.layer.zPosition = 1
        raisedCell = cell
    }

    /// Back inside the card at rest, where it looks exactly the same.
    private func settle(_ livingView: LivingPosterView, in cardView: UIImageView) {
        guard livingView.superview !== cardView else { return }
        livingView.frame = cardView.bounds
        cardView.addSubview(livingView)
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
