//
//  LivingPosterPreviewView.swift
//  Rippple
//
//  Created by Kevin Cador on 17/11/2026.
//  Copyright © Trakt. All rights reserved.
//

import ImageIO
import Kingfisher
import Receiver
import UIKit

/// Plays a title's living poster over a small poster: the same layered bundle as the detail card, without tilt, in the
/// size that fits the view. A poster view puts it over itself and gives it the title it shows; everything else happens
/// here. It stays hidden until the stills have loaded, fills the view the way the plain poster does, and follows the
/// Animate Posters setting, Reduce Motion, Low Power Mode and the index on its own.
final class LivingPosterPreviewView: UIView {
    private enum Constant {
        /// Motion doesn't read on a thumbnail narrower than this, so it keeps its still poster.
        static let minimumWidth: CGFloat = 50
    }

    fileprivate static let visibilityInterval: TimeInterval = 0.5

    /// The title the poster underneath shows, or nil when it shows something that has no living poster.
    var media: MediaModel? {
        didSet {
            guard media != oldValue else { return }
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
        guard media != nil, LivingPosterManager.shared.isEligible,
              let entry = LivingPosterManager.shared.entry(for: media),
              failedPath == nil || [entry.manifest, entry.manifestSmall].contains(failedPath) == false else { return false }
        return bounds.width == 0 || bounds.width >= Constant.minimumWidth
    }

    private let disposeBag = DisposeBag()
    private var needsLoad = false
    private var manifestPath: String?
    private var failedPath: String?
    private var livingView: LivingPosterLadderView?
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
            self.setNeedsLoad()
        }.disposed(by: disposeBag)
        onLivingPosterIndexChangedReceiver.listen { [weak self] _ in
            guard let self = self else { return }
            self.setNeedsLoad()
        }.disposed(by: disposeBag)

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(eligibilityChanged), name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        center.addObserver(self, selector: #selector(eligibilityChanged), name: .NSProcessInfoPowerStateDidChange, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Whether to play comes from the view's bounds, so loading waits for a layout.
    override func layoutSubviews() {
        super.layoutSubviews()
        layoutLivingView()
        loadIfNeeded()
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
    @objc private func eligibilityChanged() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.setNeedsLoad()
        }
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
        // A poster given its title before its first layout held its plain poster back without knowing its width, so
        // one that turns out to stay plain says so every time, not only when it stops showing a living poster.
        guard let entry = entry else {
            if manifestPath != nil {
                manifestPath = nil
                tearDown()
            }
            onPlainPosterNeeded?()
            return
        }
        let path = entry.manifest(forWidth: pixelWidth)
        guard path != manifestPath else { return }
        manifestPath = path
        tearDown()

        let livingView = LivingPosterLadderView(entry: entry, name: "row")
        livingView.overlayFadeDuration = transitionDuration
        livingView.fadesCachedOverlays = fadesCachedImages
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

    fileprivate func updatePlayback() {
        let isOnScreen = isOnScreen
        guard let livingView = livingView, isOnScreen != isPlaying else { return }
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

// MARK: - Decoding

/// Decodes an animated WebP with ImageIO. KingfisherWebP's frame source keeps every frame it decodes, while this one
/// only decodes the frames the view asks for and keeps none, which a row of living posters needs.
struct LivingPosterPreviewProcessor: ImageProcessor {
    let identifier = "tv.trakt.rippple.LivingPosterPreviewProcessor"

    func process(item: ImageProcessItem, options: KingfisherParsedOptionsInfo) -> KFCrossPlatformImage? {
        switch item {
        case .image(let image):
            return image
        case .data(let data):
            guard let source = LivingPosterPreviewFrameSource(data: data) else { return nil }
            let creatingOptions = ImageCreatingOptions(scale: options.scaleFactor,
                                                       preloadAll: options.preloadAllAnimationData,
                                                       onlyFirstFrame: options.onlyLoadFirstFrame)
            return KingfisherWrapper.animatedImage(source: source, options: creatingOptions)
        }
    }
}

/// Stores the downloaded file as it is and decodes it again the same way.
struct LivingPosterPreviewSerializer: CacheSerializer {
    func data(with image: KFCrossPlatformImage, original: Data?) -> Data? {
        return original ?? image.kf.frameSource?.data
    }

    func image(with data: Data, options: KingfisherParsedOptionsInfo) -> KFCrossPlatformImage? {
        return LivingPosterPreviewProcessor().process(item: .data(data), options: options)
    }
}

private final class LivingPosterPreviewFrameSource: ImageFrameSource {
    let data: Data?
    private let imageSource: CGImageSource

    init?(data: Data) {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let imageSource = CGImageSourceCreateWithData(data as CFData, options),
              CGImageSourceGetCount(imageSource) > 0 else { return nil }
        self.data = data
        self.imageSource = imageSource
    }

    var frameCount: Int {
        return CGImageSourceGetCount(imageSource)
    }

    func frame(at index: Int, maxSize: CGSize?) -> CGImage? {
        guard let maxSize = maxSize, maxSize.width >= 1, maxSize.height >= 1 else {
            return CGImageSourceCreateImageAtIndex(imageSource, index, [kCGImageSourceShouldCache: false] as CFDictionary)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(max(maxSize.width, maxSize.height))
        ]
        return CGImageSourceCreateThumbnailAtIndex(imageSource, index, options as CFDictionary)
    }

    func duration(at index: Int) -> TimeInterval {
        let properties = CGImageSourceCopyPropertiesAtIndex(imageSource, index, nil) as? [CFString: Any]
        let webP = properties?[kCGImagePropertyWebPDictionary] as? [CFString: Any]
        let delay = (webP?[kCGImagePropertyWebPUnclampedDelayTime] as? Double)
            ?? (webP?[kCGImagePropertyWebPDelayTime] as? Double)
            ?? 0
        return delay > 0.011 ? delay : 0.1
    }

    /// Each view decodes from its own source, as Kingfisher's own frame source does.
    func copy() -> LivingPosterPreviewFrameSource {
        guard let data = data else { return self }
        return LivingPosterPreviewFrameSource(data: data) ?? self
    }
}
