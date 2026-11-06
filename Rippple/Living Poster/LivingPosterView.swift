//
//  LivingPosterView.swift
//  Rippple
//
//  Created by Kevin Cador on 06/11/2026.
//  Copyright © Trakt. All rights reserved.
//

import Kingfisher
import KingfisherWebP
import UIKit

/// Renders any v1 bundle: one container per layer, each holding its still and its overlay at their rects. Knows the
/// `frames` and `reveal` overlay kinds and skips the rest. At rest, with overlays hidden, it looks like the poster.
final class LivingPosterView: UIView {
    private enum Constant {
        static let overlayFadeDuration: TimeInterval = 0.6
        static let maximumFrameCount = 300
        static let framePreloadCount = 3
    }

    private final class LayerView: UIView {
        let model: LivingPosterManifest.Layer
        let stillView = UIImageView()
        /// Set as soon as the overlay starts loading, so a cancel reaches its downloads.
        var overlayView: UIImageView?
        var animatedView: AnimatedImageView?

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
            animatedView?.stopAnimating()
            for view in [overlayView, animatedView] {
                view?.kf.cancelDownloadTask()
                view?.image = nil
            }
            overlayView?.removeFromSuperview()
            overlayView = nil
            animatedView = nil
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            if let image = model.image {
                stillView.frame = image.rect.value.resolved(in: bounds)
            }
            switch model.overlay {
            case .frames(_, let rect), .reveal(_, _, let rect):
                overlayView?.frame = rect.value.resolved(in: bounds)
                overlayView?.mask?.frame = overlayView?.bounds ?? .zero
            case .unsupported, .none:
                break
            }
        }
    }

    private static let animationOptions: KingfisherOptionsInfo = [
        .processor(WebPProcessor.default),
        .cacheSerializer(WebPSerializer.default),
        .diskCacheExpiration(.never),
        .memoryCacheExpiration(.expired),
        .requestModifier(AnyModifier { request in
            var request = request
            request.allowsConstrainedNetworkAccess = false
            return request
        })
    ]

    private static let stillOptions: KingfisherOptionsInfo = animationOptions + [.backgroundDecode]

    let manifest: LivingPosterManifest

    private let folderURL: URL
    private let layerViews: [LayerView]
    private var isCancelled = false
    private var tilt = CGPoint.zero

    init(manifest: LivingPosterManifest, folderURL: URL) {
        self.manifest = manifest
        self.folderURL = folderURL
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
        let stillLayerViews = layerViews.filter { $0.model.image != nil }
        // Starts one higher so a still that finishes right away can't call back early.
        var pending = stillLayerViews.count + 1
        var didFail = false
        let finish: (Bool) -> Void = { [weak self] didLoad in
            didFail = didFail || didLoad == false
            pending -= 1
            guard pending == 0, let self = self, self.isCancelled == false else { return }
            completion(didFail == false)
        }

        for layerView in stillLayerViews {
            guard let image = layerView.model.image, let url = assetURL(image.url) else {
                finish(false)
                continue
            }
            layerView.stillView.kf.setImage(with: url, options: LivingPosterView.stillOptions) { result in
                finish((try? result.get()) != nil)
            }
        }
        finish(true)
    }

    /// Loads every overlay the app knows, drops the ones that fail, then starts them together and fades them in.
    func loadOverlays() {
        // Starts at 1 so an overlay that finishes right away can't show the others early.
        var pending = 1
        let finish: () -> Void = { [weak self] in
            pending -= 1
            guard pending == 0, let self = self, self.isCancelled == false else { return }
            self.showOverlays()
        }

        for layerView in layerViews {
            switch layerView.model.overlay {
            case .frames(let url, _):
                guard let url = assetURL(url) else { continue }
                pending += 1
                loadFrames(url: url, in: layerView, completion: finish)
            case .reveal(let url, let maskURL, _):
                guard let url = assetURL(url), let maskURL = assetURL(maskURL) else { continue }
                pending += 1
                loadReveal(url: url, maskURL: maskURL, in: layerView, completion: finish)
            case .unsupported, .none:
                continue
            }
        }
        finish()
    }

    private func loadFrames(url: URL, in layerView: LayerView, completion: @escaping () -> Void) {
        let animatedView = makeAnimatedView()
        layerView.overlayView = animatedView
        layerView.animatedView = animatedView
        animatedView.kf.setImage(with: url, options: LivingPosterView.animationOptions) { result in
            if LivingPosterView.isPlayable(result) == false {
                layerView.removeOverlay()
            }
            completion()
        }
    }

    /// The lit still, masked by the animated alpha of `maskURL`. Both must load.
    private func loadReveal(url: URL, maskURL: URL, in layerView: LayerView, completion: @escaping () -> Void) {
        let litView = UIImageView()
        let maskView = makeAnimatedView()
        layerView.overlayView = litView
        layerView.animatedView = maskView
        var pending = 2
        var didFail = false
        let finish: (Bool) -> Void = { didLoad in
            didFail = didFail || didLoad == false
            pending -= 1
            guard pending == 0 else { return }
            if didFail {
                layerView.removeOverlay()
            } else {
                litView.mask = maskView
            }
            completion()
        }

        litView.kf.setImage(with: url, options: LivingPosterView.stillOptions) { result in
            finish((try? result.get()) != nil)
        }
        maskView.kf.setImage(with: maskURL, options: LivingPosterView.animationOptions) { result in
            finish(LivingPosterView.isPlayable(result))
        }
    }

    private func showOverlays() {
        let overlayViews = layerViews.compactMap(\.overlayView)
        guard overlayViews.isEmpty == false else { return }
        for layerView in layerViews {
            guard let overlayView = layerView.overlayView else { continue }
            overlayView.alpha = 0
            layerView.addSubview(overlayView)
            layerView.setNeedsLayout()
            layerView.layoutIfNeeded()
        }
        resumeAnimations()
        UIView.animate(withDuration: Constant.overlayFadeDuration, delay: 0, options: [.curveEaseInOut, .allowUserInteraction]) {
            overlayViews.forEach { $0.alpha = 1 }
        }
    }

    // MARK: - Playback

    /// A mask view is outside the view hierarchy, so its animated image doesn't play by itself: every overlay is
    /// started and stopped here.
    func resumeAnimations() {
        layerViews.forEach { $0.animatedView?.startAnimating() }
    }

    func pauseAnimations() {
        layerViews.forEach { $0.animatedView?.stopAnimating() }
    }

    func cancel() {
        isCancelled = true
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
            let offset = CGFloat(layerView.model.shift) * width
            layerView.transform = CGAffineTransform(translationX: offset * tilt.x, y: offset * tilt.y)
        }
    }

    // MARK: - Helpers

    private func assetURL(_ name: String) -> URL? {
        return URL(string: name, relativeTo: folderURL)?.absoluteURL
    }

    private func makeAnimatedView() -> AnimatedImageView {
        let view = AnimatedImageView()
        view.autoPlayAnimatedImage = false
        view.framePreloadCount = Constant.framePreloadCount
        return view
    }

    private static func isPlayable(_ result: Result<RetrieveImageResult, KingfisherError>) -> Bool {
        guard let frameCount = (try? result.get())?.image.kf.frameSource?.frameCount else { return false }
        return frameCount <= Constant.maximumFrameCount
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
