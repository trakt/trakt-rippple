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

/// Plays a title's living poster preview, the living poster at rest as one animated WebP, over a small poster. A poster
/// view puts it over itself and gives it the title it shows; everything else happens here. It stays hidden until the
/// preview has loaded, so the still poster underneath is the placeholder and the fallback, and it follows the Animate
/// Posters setting, Reduce Motion, Low Power Mode and the index on its own.
final class LivingPosterPreviewView: AnimatedImageView {
    private enum Constant {
        /// Motion doesn't read on a thumbnail narrower than this, so it keeps its still poster.
        static let minimumWidth: CGFloat = 50
        static let fadeDuration: TimeInterval = 0.2
    }

    fileprivate static let visibilityInterval: TimeInterval = 0.5

    private static let options: KingfisherOptionsInfo = [
        .processor(LivingPosterPreviewProcessor()),
        .cacheSerializer(LivingPosterPreviewSerializer()),
        .diskCacheExpiration(.never),
        .requestModifier(AnyModifier { request in
            var request = request
            request.allowsConstrainedNetworkAccess = false
            return request
        })
    ]

    /// The title the poster underneath shows, or nil when it shows something that has no preview.
    var media: MediaModel? {
        didSet {
            guard media != oldValue else { return }
            setNeedsLoad()
        }
    }

    /// A context menu preview: much bigger than the rows that cached its previews, so it starts from the smallest one
    /// in the cache and replaces it with the one for its size. UIKit keeps the view off screen and mirrors it into the
    /// menu, so it plays whenever it's in a window.
    var isInContextMenuPreview = false

    private let disposeBag = DisposeBag()
    private var needsLoad = false
    private var previewURL: URL?

    /// Shows the preview of `media` over `host`, making the view the first time a poster has a title to give it.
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
        contentMode = .scaleAspectFill
        clipsToBounds = true
        isHidden = true
        // A few frames ahead are enough at 15 fps, and keep a screen full of previews light.
        framePreloadCount = 3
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

    /// The preview's size comes from the view's bounds, so loading waits for a layout.
    override func layoutSubviews() {
        super.layoutSubviews()
        loadIfNeeded()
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

        let url = bounds.width >= Constant.minimumWidth
            ? LivingPosterManager.shared.previewURL(for: media, width: bounds.width * traitCollection.displayScale)
            : nil
        guard url != previewURL else { return }
        previewURL = url
        kf.cancelDownloadTask()
        image = nil
        isHidden = true
        guard let url = url else { return }

        guard isInContextMenuPreview, LivingPosterPreviewView.isCached(url) == false,
              let cachedURL = LivingPosterManager.shared.previewURLs(for: media).first(where: LivingPosterPreviewView.isCached) else {
            load(url)
            return
        }
        kf.setImage(with: cachedURL, options: LivingPosterPreviewView.options) { [weak self] result in
            guard let self = self, self.previewURL == url else { return }
            if case .success = result {
                self.reveal()
            }
            self.load(url)
        }
    }

    /// Keeps what's showing until `url` replaces it, and keeps it if `url` fails.
    private func load(_ url: URL) {
        kf.setImage(with: url, options: LivingPosterPreviewView.options + [.keepCurrentImageWhileLoading]) { [weak self] result in
            guard let self = self, self.previewURL == url, case .success = result, self.isHidden else { return }
            self.reveal()
        }
    }

    private func reveal() {
        LivingPosterPreviewVisibility.shared.watch(self)
        alpha = 0
        isHidden = false
        UIView.animate(withDuration: Constant.fadeDuration) { [weak self] in
            guard let self = self else { return }
            self.alpha = 1
        }
    }

    private static func isCached(_ url: URL) -> Bool {
        let processorIdentifier = LivingPosterPreviewProcessor().identifier
        return KingfisherManager.shared.cache.imageCachedType(forKey: url.cacheKey, processorIdentifier: processorIdentifier).cached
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
        guard isOnScreen != isAnimating else { return }
        if isOnScreen {
            startAnimating()
        } else {
            stopAnimating()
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

/// Decodes a preview with ImageIO, which reads animated WebP. KingfisherWebP's frame source keeps every frame it
/// decodes, about 200 MB for an 8 s loop, while this one only decodes the frames the view asks for and keeps none.
private struct LivingPosterPreviewProcessor: ImageProcessor {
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
private struct LivingPosterPreviewSerializer: CacheSerializer {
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
