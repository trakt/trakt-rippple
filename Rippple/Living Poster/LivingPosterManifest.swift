//
//  LivingPosterManifest.swift
//  Rippple
//
//  Created by Kevin Cador on 06/11/2026.
//  Copyright © Trakt. All rights reserved.
//

import CoreGraphics
import Foundation

/// A v1 living poster bundle (`living-poster/1`). Unknown fields are ignored, and an overlay the app can't show decodes
/// as `.unsupported` so it's skipped instead of failing the whole bundle.
struct LivingPosterManifest: Decodable {
    enum ValidationError: Error {
        case unsupportedSchema(String)
        case unsupportedRequirement(String)
        case layerCount(Int)
        case missingBaseImage
        case overlayCount(Int)
        case loopTooLong(Double)
        case tooManyPixels
        case tooManyBytes(Int)
        case imageDoesNotCoverPoster(String)
        case posterMismatch
    }

    private enum Limit {
        static let layers = 8
        static let overlays = 3
        static let pixelsPerSide: Double = 2048
        static let bytes = 3 * 1048576
        static let loopDuration: Double = 30
        static let aspectTolerance = 0.005
        static let coverTolerance: CGFloat = 0.001
    }

    struct Poster: Decodable {
        let width: Double
        let height: Double
        let ref: String?
    }

    struct Tilt: Decodable {
        let maxDegrees: Double?
        let liftScale: Double?

        private enum CodingKeys: String, CodingKey {
            case maxDegrees = "max_deg"
            case liftScale = "lift_scale"
        }
    }

    /// `[x, y, w, h]` as fractions of the poster view.
    struct Rect: Decodable {
        let value: CGRect

        init(from decoder: Decoder) throws {
            let values = try decoder.singleValueContainer().decode([Double].self)
            guard values.count == 4, values.allSatisfy(\.isFinite) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "A rect is [x, y, w, h]"))
            }
            value = CGRect(x: values[0], y: values[1], width: values[2], height: values[3])
        }
    }

    struct Image: Decodable {
        let url: String
        let rect: Rect
    }

    enum Overlay: Decodable {
        case frames(url: String, rect: Rect)
        case reveal(url: String, maskURL: String, rect: Rect)
        case unsupported(kind: String)

        private enum CodingKeys: String, CodingKey {
            case kind
            case url
            case maskURL = "mask_url"
            case rect
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let kind = (try? container.decode(String.self, forKey: .kind)) ?? ""
            let url = try? container.decode(String.self, forKey: .url)
            let rect = try? container.decode(Rect.self, forKey: .rect)

            switch kind {
            case "frames":
                guard let url = url, let rect = rect else { self = .unsupported(kind: kind); return }
                self = .frames(url: url, rect: rect)
            case "reveal":
                guard let url = url, let rect = rect, let maskURL = try? container.decode(String.self, forKey: .maskURL) else {
                    self = .unsupported(kind: kind)
                    return
                }
                self = .reveal(url: url, maskURL: maskURL, rect: rect)
            default:
                self = .unsupported(kind: kind)
            }
        }
    }

    struct Layer: Decodable {
        /// Movement at full tilt, as a fraction of the poster view's width, on both axes.
        let shift: Double
        let image: Image?
        let overlay: Overlay?
    }

    let schema: String
    let requires: [String]
    let poster: Poster
    let size: [Double]?
    let loopDuration: Double?
    let tilt: Tilt?
    let bytes: Int?
    let layers: [Layer]

    private enum CodingKeys: String, CodingKey {
        case schema
        case requires
        case poster
        case size
        case loopDuration = "loop_s"
        case tilt
        case bytes
        case layers
    }

    /// Throws for every case where the spec asks for the plain poster. `posterSize` is the size of the poster the app
    /// shows, or nil when the bundle is fitted to its own shape, and `posterRef` its file name when known.
    func validate(posterSize: CGSize?, posterRef: String?) throws {
        guard schema == "living-poster/1" else { throw ValidationError.unsupportedSchema(schema) }
        if let requirement = requires.first(where: { $0 != "layers" }) {
            throw ValidationError.unsupportedRequirement(requirement)
        }
        guard (1...Limit.layers).contains(layers.count) else { throw ValidationError.layerCount(layers.count) }
        guard layers[0].image != nil else { throw ValidationError.missingBaseImage }

        let overlayCount = layers.filter { $0.overlay != nil }.count
        guard overlayCount <= Limit.overlays else { throw ValidationError.overlayCount(overlayCount) }
        if let loopDuration = loopDuration, loopDuration > Limit.loopDuration {
            throw ValidationError.loopTooLong(loopDuration)
        }
        if let size = size, size.contains(where: { $0 > Limit.pixelsPerSide }) {
            throw ValidationError.tooManyPixels
        }
        if let bytes = bytes, bytes > Limit.bytes {
            throw ValidationError.tooManyBytes(bytes)
        }

        for image in layers.compactMap(\.image) {
            let rect = image.rect.value
            guard rect.minX <= Limit.coverTolerance, rect.minY <= Limit.coverTolerance,
                  rect.maxX >= 1 - Limit.coverTolerance, rect.maxY >= 1 - Limit.coverTolerance else {
                throw ValidationError.imageDoesNotCoverPoster(image.url)
            }
        }

        guard poster.width > 0, poster.height > 0 else { throw ValidationError.posterMismatch }
        if let posterSize = posterSize {
            guard posterSize.width > 0, posterSize.height > 0 else { throw ValidationError.posterMismatch }
            let bundleAspect = poster.width / poster.height
            let posterAspect = Double(posterSize.width / posterSize.height)
            guard abs(bundleAspect - posterAspect) <= Limit.aspectTolerance * posterAspect else {
                throw ValidationError.posterMismatch
            }
        }
        if let ref = poster.ref, let posterRef = posterRef,
           (ref as NSString).lastPathComponent != (posterRef as NSString).lastPathComponent {
            throw ValidationError.posterMismatch
        }
    }
}

/// Every published living poster (`living-poster-index/1`), keyed `movie:<trakt id>` or `show:<trakt id>`. A title
/// missing from it has no living poster, so the app never asks the server for one.
struct LivingPosterIndex: Codable {
    /// The prefix of an item's key.
    enum MediaType: String {
        case movie
        case show
    }

    struct Entry: Codable, Equatable {
        /// The manifest's path from the base URL; its folder holds the bundle's assets.
        let manifest: String
        let tmdbId: Int64
        /// The TMDb poster the bundle was built from, shown as the title's plain poster everywhere.
        let tmdbPoster: String
        /// Animated WebP renditions of the living poster at rest, by TMDb poster size name (`w185`, `w342`, `w500`), as
        /// paths from the base URL. Missing from entries published before previews existed.
        let preview: [String: String]?
        /// The same living poster at half size, for small places, and its width in pixels. Missing from entries
        /// published before it existed.
        let manifestSmall: String?
        let smallWidth: Int?

        enum CodingKeys: String, CodingKey {
            case manifest
            case tmdbId = "tmdb_id"
            case tmdbPoster = "tmdb_poster"
            case preview
            case manifestSmall = "manifest_small"
            case smallWidth = "small_width"
        }

        /// How far past its width the small bundle still passes for sharp. A third of the download is worth more than
        /// the last few pixels: a poster 100 points wide on a 3x screen is just over it.
        private static let smallBundleStretch: CGFloat = 1.2

        /// The bundle a poster `width` pixels wide shows: the small one when it's sharp enough there, or the full one.
        func manifest(forWidth width: CGFloat) -> String {
            guard let manifestSmall = manifestSmall, let smallWidth = smallWidth,
                  width <= CGFloat(smallWidth) * Entry.smallBundleStretch else { return manifest }
            return manifestSmall
        }
    }

    let schema: String
    let items: [String: Entry]
}
