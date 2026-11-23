//
//  LivingPosterCaching.swift
//  Rippple
//
//  Created by Kevin Cador on 23/11/2026.
//  Copyright © Trakt. All rights reserved.
//

import ImageIO
import Kingfisher
import KingfisherWebP
import UIKit

/// How the images of a living poster are fetched and kept. Stills stay decoded in memory, so a poster shown on several
/// screens is decoded once; animations are kept as the files they came in, since their frames are made as they play;
/// both stay on disk for good, where a file never changes under its name. Low Data Mode gets none of them.
enum LivingPosterCaching {
    private static let requestModifier = AnyModifier { request in
        var request = request
        request.allowsConstrainedNetworkAccess = false
        return request
    }

    static let stillOptions: KingfisherOptionsInfo = [
        .processor(WebPProcessor.default),
        .cacheSerializer(LivingPosterStillSerializer()),
        .diskCacheExpiration(.never),
        .requestModifier(requestModifier),
        .backgroundDecode,
        .callbackQueue(.mainCurrentOrAsync)
    ]

    static let animationOptions: KingfisherOptionsInfo = [
        .processor(LivingPosterAnimationProcessor()),
        .cacheSerializer(LivingPosterAnimationSerializer()),
        .diskCacheExpiration(.never),
        .requestModifier(requestModifier),
        .callbackQueue(.mainCurrentOrAsync)
    ]

    /// Whether every still at `urls` is on the device, in memory or on disk. The disk is read on the cache's own queue,
    /// away from the thread that scrolls.
    static func hasStills(at urls: [URL]) async -> Bool {
        for url in urls {
            let cacheType = await ImageCache.default.imageCachedTypeAsync(forKey: url.cacheKey,
                                                                          processorIdentifier: WebPProcessor.default.identifier)
            guard cacheType.cached else { return false }
        }
        return urls.isEmpty == false
    }
}

/// Keeps a still on disk as the file it came in. KingfisherWebP's serializer does too, but it has Kingfisher process
/// an image again each time it's found in memory, on another queue: the poster would show a moment late, where this one
/// shows it right away.
private struct LivingPosterStillSerializer: CacheSerializer {
    func data(with image: KFCrossPlatformImage, original: Data?) -> Data? {
        return original ?? WebPSerializer.default.data(with: image, original: nil)
    }

    func image(with data: Data, options: KingfisherParsedOptionsInfo) -> KFCrossPlatformImage? {
        return WebPProcessor.default.process(item: .data(data), options: options)
    }
}

/// Decodes an animated WebP with ImageIO. KingfisherWebP's frame source keeps every frame it decodes, while this one
/// only decodes the frames the view asks for and keeps none, which a row of living posters needs.
private struct LivingPosterAnimationProcessor: ImageProcessor {
    /// Part of the name each file is cached under, so it stays what it was when the files only played in rows.
    let identifier = "tv.trakt.rippple.LivingPosterPreviewProcessor"

    func process(item: ImageProcessItem, options: KingfisherParsedOptionsInfo) -> KFCrossPlatformImage? {
        switch item {
        case .image(let image):
            return image
        case .data(let data):
            guard let source = LivingPosterAnimationFile(data: data) else { return nil }
            let creatingOptions = ImageCreatingOptions(scale: options.scaleFactor,
                                                       preloadAll: options.preloadAllAnimationData,
                                                       onlyFirstFrame: options.onlyLoadFirstFrame)
            return KingfisherWrapper.animatedImage(source: source, options: creatingOptions)
        }
    }
}

/// Stores the downloaded file as it is and decodes it again the same way.
private struct LivingPosterAnimationSerializer: CacheSerializer {
    func data(with image: KFCrossPlatformImage, original: Data?) -> Data? {
        return original ?? image.kf.frameSource?.data
    }

    func image(with data: Data, options: KingfisherParsedOptionsInfo) -> KFCrossPlatformImage? {
        return LivingPosterAnimationProcessor().process(item: .data(data), options: options)
    }
}

private final class LivingPosterAnimationFile: ImageFrameSource {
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
    func copy() -> LivingPosterAnimationFile {
        guard let data = data else { return self }
        return LivingPosterAnimationFile(data: data) ?? self
    }
}
