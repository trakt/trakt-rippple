//
//  LivingPosterCaching.swift
//  Rippple
//
//  Created by Kevin Cador on 23/11/2026.
//  Copyright © Trakt. All rights reserved.
//

import Kingfisher
import KingfisherWebP
import UIKit

/// How the images of a living poster are fetched and kept. Stills stay decoded in memory, so a poster shown on several
/// screens is decoded once, and on disk for good, where a file never changes under its name. Low Data Mode gets none of
/// them.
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
