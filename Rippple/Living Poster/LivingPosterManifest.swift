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

    /// The particles of a `frames` overlay as data: where each one starts and how it drifts, wiggles and flickers.
    /// The app draws them from it and leaves the frames on the server. A description it doesn't know decodes as
    /// nil, which means the frames.
    struct Particles: Decodable {
        struct System: Decodable {
            /// Red, green and blue, from 0 to 1.
            let color: [Double]
            let opacity: Double
            let flicker: Double
            let glow: Double
            /// Lengths are fractions of the poster's width.
            let size: Double
            let wiggle: Double
            /// 0 for particles that hover in place.
            let speed: Int
            let direction: [Double]
            /// The origin and the size of the area particles travel in, along and across `direction`.
            let field: [Double]
            /// One row for each particle: its depth, where it starts in the field, how many times it crosses it in a
            /// loop, the cycles of its two wiggles, their phases, then the cycles and the phase of its flicker.
            let particles: [[Double]]
            /// A still whose alpha says where the particles show. Without one they show everywhere.
            let maskURL: String?
            /// Rain: each particle is a line this long behind it, times its depth, and `line` is the finest line
            /// there is, which a thin streak is as wide as. Dots have neither.
            let streak: Double?
            let line: Double?

            private enum CodingKeys: String, CodingKey {
                case color
                case opacity
                case flicker
                case glow
                case size
                case wiggle
                case speed
                case direction = "dir"
                case field
                case particles = "p"
                case maskURL = "mask_url"
                case streak
                case line
            }

            fileprivate var isValid: Bool {
                return color.count == 3 && direction.count == 2 && field.count == 4 && field[2] > 0
                    && particles.isEmpty == false && particles.allSatisfy { $0.count == Particles.rowLength }
                    && hasValidStreak
            }

            private var hasValidStreak: Bool {
                guard let streak = streak else { return true }
                guard let line = line else { return false }
                return streak >= 0 && streak <= Particles.maximumStreak && line > 0 && line <= 1
            }
        }

        static let rowLength = 10
        static let framesPerSecond: Double = 30
        /// As many frames as an animation may have.
        static let maximumFrameCount = 300
        /// 1 is dots; 2 may hold systems with streaks.
        private static let supportedVersions = 1...2
        private static let maximumCount = 1200
        private static let maximumStreak: Double = 2

        let version: Int
        let loopDuration: Double
        let systems: [System]

        private enum CodingKeys: String, CodingKey {
            case version = "v"
            case loopDuration = "loop_s"
            case systems
        }

        /// The frames the app draws for a loop, or nil for a loop it can't draw: the bundle's own frames play then.
        var frameCount: Int? {
            let count = (loopDuration * Particles.framesPerSecond).rounded()
            guard count.isFinite, count >= 1, count <= Double(Particles.maximumFrameCount) else { return nil }
            return Int(count)
        }

        fileprivate var isSupported: Bool {
            // Version 1 is dots: one that asks for streaks isn't a description the app knows, and its frames play.
            return Particles.supportedVersions.contains(version) && (version > 1 || systems.allSatisfy { $0.streak == nil })
                && frameCount != nil && systems.isEmpty == false
                && systems.allSatisfy(\.isValid) && systems.reduce(0) { $0 + $1.particles.count } <= Particles.maximumCount
        }
    }

    /// A light as data: the mask its lit still shows through, at each moment of the loop, is the sum of its sources,
    /// each a curve times a gain, kept between none and all. An app that makes the mask doesn't download the bundle's.
    /// Version 1 holds a few lights that only brighten; version 2 holds more sources, whose curves may dip below 0,
    /// which is how the patches of a flicker come and go.
    struct Light: Decodable {
        struct Source: Decodable {
            /// How bright the source is at each frame of the loop: from 0 to 1, or from -1 in version 2.
            let curve: [Double]
            /// The lowest and the highest gain a pixel has.
            let gain: [Double]
            /// A still whose alpha is the gain of each pixel. Without one they all have the highest.
            let gainURL: String?

            private enum CodingKeys: String, CodingKey {
                case curve
                case gain
                case gainURL = "gain_url"
            }

            fileprivate func isValid(lowestLevel: Double) -> Bool {
                return curve.allSatisfy { $0 >= lowestLevel && $0 <= 1 } && gain.count == 2 && gain[0] > 0 && gain[0] <= gain[1]
                    && gain[1] <= Light.maximumGain
            }
        }

        /// What each version the app knows may hold.
        private static let limits: [Int: (sourceCount: Int, lowestLevel: Double)] = [1: (4, 0), 2: (24, -1)]
        private static let maximumGain: Double = 1000

        let version: Int
        let loopDuration: Double
        let sources: [Source]

        private enum CodingKeys: String, CodingKey {
            case version = "v"
            case loopDuration = "loop_s"
            case sources
        }

        /// The frames of a loop: every curve has one value for each.
        var frameCount: Int {
            return sources.first?.curve.count ?? 0
        }

        fileprivate var isSupported: Bool {
            guard let limit = Light.limits[version] else { return false }
            return loopDuration.isFinite && loopDuration > 0
                && sources.isEmpty == false && sources.count <= limit.sourceCount
                && frameCount >= 2 && frameCount <= Particles.maximumFrameCount
                && sources.allSatisfy { $0.isValid(lowestLevel: limit.lowestLevel) && $0.curve.count == frameCount }
        }
    }

    enum Overlay: Decodable {
        case frames(url: String, rect: Rect, particles: Particles?)
        case reveal(url: String, maskURL: String, rect: Rect, light: Light?)
        case unsupported(kind: String)

        private enum CodingKeys: String, CodingKey {
            case kind
            case url
            case maskURL = "mask_url"
            case rect
            case particles
            case light
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let kind = (try? container.decode(String.self, forKey: .kind)) ?? ""
            let url = try? container.decode(String.self, forKey: .url)
            let rect = try? container.decode(Rect.self, forKey: .rect)

            switch kind {
            case "frames":
                guard let url = url, let rect = rect else { self = .unsupported(kind: kind); return }
                let particles = (try? container.decode(Particles.self, forKey: .particles)).flatMap { $0.isSupported ? $0 : nil }
                self = .frames(url: url, rect: rect, particles: particles)
            case "reveal":
                guard let url = url, let rect = rect, let maskURL = try? container.decode(String.self, forKey: .maskURL) else {
                    self = .unsupported(kind: kind)
                    return
                }
                let light = (try? container.decode(Light.self, forKey: .light)).flatMap { $0.isSupported ? $0 : nil }
                self = .reveal(url: url, maskURL: maskURL, rect: rect, light: light)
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

    /// The size the bundle was made at, in pixels: its own when it says, or the poster's.
    var bundleSize: CGSize {
        guard let size = size, size.count == 2, size[0] > 0, size[1] > 0 else {
            return CGSize(width: poster.width, height: poster.height)
        }
        return CGSize(width: size[0], height: size[1])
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
