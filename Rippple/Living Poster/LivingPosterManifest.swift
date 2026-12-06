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
        /// A layer with no still of its own shows a swap the app can't draw: the poster would have a hole there.
        case missingPartOfPoster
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
            /// "fade": a streak glows at its head and fades to nothing at its end, a comet's tail. Without one, it's
            /// as bright all along.
            let tail: String?
            /// Stones down a slope (version 3): each particle hops `hops` times as it crosses the field, in arcs up
            /// the screen `height` high at full depth, landing where its straight path is.
            let bounce: Bounce?
            /// "rock" (version 3): each particle a hard-edged stone of 5 to 7 corners, lit from above, turning once a
            /// hop. Without one, a soft dot.
            let shape: String?
            /// Sparks or speed lines (version 3): every particle is born at `origin` and flies out along its own ray
            /// for `life` seconds. Its row is its depth, its ray's share of `spread`, its speed's factor, how many
            /// times it's born in a loop, three zeros, the phase of its birth and its flicker. `direction` and `field`
            /// aren't used.
            let emit: Emit?
            /// Version 4: each particle is a picture, cell `row[10]` of a row of square cells at `url`, a square twice
            /// `size` times its depth across where its dot would be, turned its flicker phase plus `row[11]` whole turns
            /// a loop, clockwise, tinted by `color` and laid over what's drawn. When it `flip`s it tumbles: squeezed
            /// across to cos(`row[5]` 2π t / loop + `row[7]`) of its width.
            let sprite: Sprite?

            struct Sprite: Decodable {
                let url: String
                let cells: Int
                let flip: Bool?
            }

            struct Bounce: Decodable {
                let hops: Int
                let height: Double
            }

            struct Emit: Decodable {
                /// Where they're born, from the poster's top left, as fractions of its width.
                let origin: [Double]
                /// The angles they fly at, in degrees: 0 is right and 90 is down.
                let spread: [Double]
                /// Seconds each one lives.
                let life: Double
                /// Widths a second.
                let speed: Double
                /// Widths a second per second, down.
                let gravity: Double
                /// How far from `origin` they start.
                let minimumRadius: Double
                /// They rush toward `origin` instead, arriving at `minimumRadius` as they die.
                let inward: Bool
                /// Version 4: each is born at its own place in a box this wide and tall round `origin`, fractions of
                /// the width: the last two numbers of its row, from -0.5 to 0.5, say where.
                let extent: [Double]?
                /// Version 4: it grows to 1 + `grow` times its size over its life.
                let grow: Double?
                /// Version 4: widths a second per second, to the right.
                let wind: Double?

                private enum CodingKeys: String, CodingKey {
                    case origin
                    case spread
                    case life
                    case speed
                    case gravity
                    case minimumRadius = "min_radius"
                    case inward
                    case extent
                    case grow
                    case wind
                }

                fileprivate var usesVersion4: Bool {
                    return extent != nil || grow != nil || wind != nil || gravity < 0
                }
            }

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
                case tail
                case bounce
                case shape
                case emit
                case sprite
            }

            fileprivate var usesVersion4: Bool {
                return sprite != nil || emit?.usesVersion4 == true
            }

            fileprivate var isValid: Bool {
                return color.count == 3 && direction.count == 2 && field.count == 4 && field[2] > 0
                    && particles.isEmpty == false
                    && hasValidStreak && hasValidSprite && hasValidBounce && (shape == nil || (shape == "rock" && streak == nil && speed > 0))
                    && hasValidEmit && (tail == nil || (tail == "fade" && streak != nil))
            }

            /// Within a loop of `loopDuration`, every particle's lives fit one after the other.
            func fitsLoop(of loopDuration: Double) -> Bool {
                guard let emit = emit else { return true }
                return emit.life <= loopDuration && particles.allSatisfy { $0[3] >= 1 && $0[3] * emit.life <= loopDuration * 1.001 }
            }

            private var hasValidEmit: Bool {
                guard let emit = emit else { return true }
                let extent = emit.extent ?? [0, 0]
                return bounce == nil && shape == nil && emit.origin.count == 2 && emit.spread.count == 2 && emit.life > 0
                    && emit.speed >= 0 && emit.minimumRadius >= 0 && extent.count == 2 && extent.allSatisfy { $0 >= 0 }
                    && (emit.grow ?? 0) >= 0
                    && (emit.origin + emit.spread + extent + [emit.speed, emit.gravity, emit.minimumRadius, emit.grow ?? 0, emit.wind ?? 0])
                    .allSatisfy { $0.isFinite && abs($0) <= 1000 }
            }

            private var hasValidSprite: Bool {
                guard let sprite = sprite else { return true }
                return streak == nil && shape == nil && (1...Particles.maximumSpriteCells).contains(sprite.cells)
                    && particles.allSatisfy { $0.count < 12 || ($0[10] >= 0 && $0[10] < Double(sprite.cells) && abs($0[11]) <= 8) }
            }

            private var hasValidBounce: Bool {
                guard let bounce = bounce else { return true }
                return streak == nil && speed > 0 && (1...Particles.maximumHops).contains(bounce.hops)
                    && bounce.height > 0 && bounce.height <= Particles.maximumHopHeight
            }

            private var hasValidStreak: Bool {
                guard let streak = streak else { return true }
                guard let line = line else { return false }
                return streak >= 0 && streak <= Particles.maximumStreak && line > 0 && line <= 1
            }
        }

        /// The numbers in a row: version 4 adds a sprite's cell, its turns and where in an emitter's area it's born.
        static func rowLength(version: Int) -> Int {
            return version >= 4 ? 14 : 10
        }

        static let framesPerSecond: Double = 30
        /// As many frames as an animation may have.
        static let maximumFrameCount = 300
        /// 1 is dots; 2 may hold systems with streaks; 3 may hold systems that bounce, are rocks or are emitted; 4 may
        /// hold sprites and emitters that are born over an area, grow, rise or are blown.
        private static let supportedVersions = 1...4
        private static let maximumSpriteCells = 16
        private static let maximumHops = 8
        private static let maximumHopHeight: Double = 0.2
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
                && (version > 2 || systems.allSatisfy { $0.bounce == nil && $0.shape == nil && $0.emit == nil })
                && (version > 3 || systems.allSatisfy { $0.usesVersion4 == false })
                && systems.allSatisfy { $0.particles.allSatisfy { $0.count == Particles.rowLength(version: version) } }
                && systems.allSatisfy { $0.fitsLoop(of: loopDuration) }
                && frameCount != nil && systems.isEmpty == false
                && systems.allSatisfy(\.isValid) && systems.reduce(0) { $0 + $1.particles.count } <= Particles.maximumCount
        }
    }

    /// A glitch as data: two pictures of the same size, and which of them shows at each frame of the loop. Outside a
    /// tear a frame is picture A or picture B as it is; in one, the bands of the pictures `states[state]` names are
    /// moved sideways and the frame's red and blue are pulled apart. The app draws it and the pictures are the only
    /// download. A description it doesn't know decodes as nil, which means the frames.
    struct Swap: Decodable {
        struct State: Decodable {
            /// For each band, 1 to take its rows from picture B, or 0 from picture A.
            let b: [Int]
            /// For each band, how far its rows move, as a fraction of the picture's width: positive is to the right.
            let shift: [Double]
        }

        private static let supportedVersion = 1
        private static let maximumBandCount = 64
        private static let maximumStateCount = 64
        private static let maximumTearCount = 64
        private static let maximumPictureStretchCount = 128
        private static let maximumSplit = 0.1

        let version: Int
        let loopDuration: Double
        let frameCount: Int
        let pictureAURL: String
        let pictureBURL: String
        /// How far the red and the blue move apart, as a fraction of the picture's width.
        let split: Double
        /// Where each band starts and ends, as fractions of the picture's height.
        let bands: [[Double]]
        let states: [State]
        /// Rows of the first frame, the one after the last, and the state of the tear they hold.
        let tears: [[Int]]
        /// Pairs of the first frame and the one after the last of each stretch that shows picture B, outside the tears.
        let pictureBFrames: [Int]

        private enum CodingKeys: String, CodingKey {
            case version = "v"
            case loopDuration = "loop_s"
            case frameCount = "frames"
            case pictureAURL = "a_url"
            case pictureBURL = "b_url"
            case split
            case bands
            case states
            case tears
            case pictureBFrames = "b"
        }

        fileprivate var isSupported: Bool {
            return version == Swap.supportedVersion && loopDuration.isFinite && loopDuration > 0
                && frameCount >= 2 && frameCount <= Particles.maximumFrameCount
                && bands.isEmpty == false && bands.count <= Swap.maximumBandCount
                && bands.allSatisfy { $0.count == 2 && $0[0] >= 0 && $0[0] < $0[1] && $0[1] <= 1 }
                && states.isEmpty == false && states.count <= Swap.maximumStateCount
                && states.allSatisfy { $0.b.count == bands.count && $0.shift.count == bands.count && $0.shift.allSatisfy { $0.isFinite && abs($0) <= 1 } }
                && split.isFinite && split >= 0 && split <= Swap.maximumSplit
                && tears.count <= Swap.maximumTearCount
                && tears.allSatisfy { $0.count == 3 && $0[0] >= 0 && $0[0] < $0[1] && $0[1] <= frameCount && $0[2] >= 0 && $0[2] < states.count }
                && pictureBFrames.count % 2 == 0 && pictureBFrames.count <= Swap.maximumPictureStretchCount
                && pictureBFrames.allSatisfy { $0 >= 0 && $0 <= frameCount }
        }
    }

    /// A light as data: the mask its lit still shows through, at each moment of the loop, is the sum of its sources,
    /// kept between none and all. A source is a curve times a gain: version 1 holds a few that only brighten, version 2
    /// more, whose curves may dip below 0, which is how the patches of a flicker come and go. Version 3 adds kinds that
    /// aren't a curve: points that twinkle, light falling down columns, and a band sweeping across. Version 4 adds bands
    /// that switch on and off, as a glitch does.
    struct Light: Decodable {
        struct Source: Decodable {
            /// Nil for a curve times a gain, or what else the source is.
            let kind: String?
            /// How bright the source is at each frame of the loop: from 0 to 1, or from -1 from version 2 on.
            let curve: [Double]?
            /// The lowest and the highest gain a pixel has.
            let gain: [Double]?
            /// A still whose alpha is the gain of each pixel. Without one they all have the highest.
            let gainURL: String?
            /// Points: how far each one reaches, as a fraction of the mask's width, and how sharply it comes and goes.
            let radius: Double?
            let sharpness: Double?
            /// One row for each point: where it is in the mask, as fractions of it, the cycles of its rhythm in a
            /// loop, and where in a cycle it starts.
            let points: [[Double]]?
            /// Columns, in fractions of the mask's height: where the fall starts, how far a head travels before it
            /// starts again, how long the light lasts behind it, the jumps it falls by (0 for none), how much
            /// brighter the head is than its tail, and how tall.
            let top: Double?
            let length: Double?
            let tail: Double?
            let step: Double?
            let head: Double?
            let headWidth: Double?
            /// One row for each column: its centre and half its width, as fractions of the mask's width, where in
            /// its fall it starts, how many times it falls in a loop, and how bright it is.
            let columns: [[Double]]?
            /// A sweep: how far along the band's way a place in the mask is, `axis` times its place as fractions of
            /// the mask plus `offset`; the band is `width` across and goes from `sweepStart` to `sweepEnd`, `cycles`
            /// times a loop, starting `start` of the way into each and moving for `travel` of it.
            let axis: [Double]?
            let offset: Double?
            let width: Double?
            let sweepStart: Double?
            let sweepEnd: Double?
            let cycles: Double?
            let start: Double?
            let travel: Double?
            /// Bands across the mask: where each starts and ends, as fractions of the mask's height.
            let bands: [[Double]]?
            /// For each band, the frames it is on for: pairs of the first frame and the one after the last.
            let on: [[Int]]?

            private enum CodingKeys: String, CodingKey {
                case kind
                case curve
                case gain
                case gainURL = "gain_url"
                case radius
                case sharpness
                case points
                case top
                case length
                case tail
                case step
                case head
                case headWidth = "head_width"
                case columns
                case axis
                case offset
                case width
                case sweepStart = "from"
                case sweepEnd = "to"
                case cycles
                case start
                case travel
                case bands
                case on
            }

            fileprivate func isValid(in light: Light, limit: Limit) -> Bool {
                switch kind {
                case nil:
                    guard let curve = curve else { return false }
                    return curve.count == light.frameCount && curve.allSatisfy { $0 >= limit.lowestLevel && $0 <= 1 } && hasValidGain
                case Light.pointsKind where limit.holdsShapes:
                    guard let radius = radius, let sharpness = sharpness, let points = points else { return false }
                    return radius > 0 && radius <= 1 && sharpness >= Light.sharpnessRange.lowerBound && sharpness <= Light.sharpnessRange.upperBound
                        && points.isEmpty == false && points.count <= Light.maximumPointCount
                        && points.allSatisfy { $0.count == Light.pointRowLength && $0.allSatisfy(Light.isSmall) }
                case Light.columnsKind where limit.holdsShapes:
                    guard let top = top, let length = length, let tail = tail, let step = step, let head = head, let headWidth = headWidth,
                          let columns = columns else { return false }
                    return hasValidGain && [top, length, tail, step, head, headWidth].allSatisfy(Light.isSmall)
                        && length > 0 && tail > 0 && step >= 0 && head >= 0 && headWidth > 0
                        && columns.isEmpty == false && columns.count <= Light.maximumColumnCount
                        && columns.allSatisfy { $0.count == Light.columnRowLength && $0.allSatisfy(Light.isSmall) }
                case Light.sweepKind where limit.holdsShapes:
                    guard let axis = axis, let offset = offset, let width = width, let sweepStart = sweepStart, let sweepEnd = sweepEnd,
                          let cycles = cycles, let start = start, let travel = travel else { return false }
                    return hasValidGain && axis.count == 2 && (axis + [offset, width, sweepStart, sweepEnd, cycles, start, travel]).allSatisfy(Light.isSmall)
                        && width > 0 && cycles >= 0 && travel > 0 && travel <= 1
                case Light.bandsKind where limit.holdsBands:
                    guard let bands = bands, let on = on else { return false }
                    return hasValidGain && bands.isEmpty == false && bands.count <= Light.maximumBandCount && on.count == bands.count
                        && bands.allSatisfy { $0.count == 2 && $0[0] >= 0 && $0[0] < $0[1] && $0[1] <= 1 }
                        && on.allSatisfy { stretches in
                            stretches.count % 2 == 0 && stretches.count <= Light.maximumBandStretchCount
                                && stretches.allSatisfy { $0 >= 0 && $0 <= light.frameCount }
                        }
                default:
                    return false
                }
            }

            /// The still the source is drawn from. Points have none: a still one of them names isn't fetched.
            var stillURL: String? {
                return kind == Light.pointsKind ? nil : gainURL
            }

            private var hasValidGain: Bool {
                guard let gain = gain else { return false }
                return gain.count == 2 && gain[0] > 0 && gain[0] <= gain[1] && gain[1] <= Light.maximumGain
            }
        }

        fileprivate struct Limit {
            let sourceCount: Int
            let lowestLevel: Double
            let holdsShapes: Bool
            let holdsBands: Bool
        }

        static let pointsKind = "points"
        static let columnsKind = "columns"
        static let sweepKind = "sweep"
        static let bandsKind = "bands"
        static let pointRowLength = 4
        static let columnRowLength = 5
        /// What each version the app knows may hold.
        private static let limits = [1: Limit(sourceCount: 4, lowestLevel: 0, holdsShapes: false, holdsBands: false),
                                     2: Limit(sourceCount: 24, lowestLevel: -1, holdsShapes: false, holdsBands: false),
                                     3: Limit(sourceCount: 24, lowestLevel: -1, holdsShapes: true, holdsBands: false),
                                     4: Limit(sourceCount: 24, lowestLevel: -1, holdsShapes: true, holdsBands: true)]
        private static let maximumGain: Double = 1000
        private static let maximumPointCount = 64
        private static let maximumColumnCount = 256
        private static let maximumBandCount = 64
        private static let maximumBandStretchCount = 128
        private static let maximumMaskSide = 1024
        private static let sharpnessRange = 0.1...16.0

        let version: Int
        let loopDuration: Double
        /// How many frames a loop has, when no curve says it.
        let frames: Int?
        /// The mask's size in pixels, when no still says it.
        let size: [Int]?
        let sources: [Source]

        private enum CodingKeys: String, CodingKey {
            case version = "v"
            case loopDuration = "loop_s"
            case frames
            case size
            case sources
        }

        /// The frames of a loop: every curve has one value for each.
        var frameCount: Int {
            return frames ?? sources.first { $0.curve != nil }?.curve?.count ?? 0
        }

        fileprivate var isSupported: Bool {
            guard let limit = Light.limits[version] else { return false }
            return loopDuration.isFinite && loopDuration > 0
                && sources.isEmpty == false && sources.count <= limit.sourceCount
                && frameCount >= 2 && frameCount <= Particles.maximumFrameCount
                && (size.map { $0.count == 2 && $0.allSatisfy { $0 >= 1 && $0 <= Light.maximumMaskSide } } ?? true)
                && sources.allSatisfy { $0.isValid(in: self, limit: limit) }
        }

        /// A number a mask can be made from: not one a hostile bundle picked to overflow the sums.
        private static func isSmall(_ value: Double) -> Bool {
            return value.isFinite && abs(value) <= 1000
        }
    }

    /// What plays over a layer's still. A bundle describes each animation and the app draws it. One it can't draw
    /// decodes as `.unsupported`.
    enum Overlay: Decodable {
        /// Particles the app draws.
        case particles(Particles, rect: Rect)
        /// A glitch the app draws between two stills.
        case swap(Swap, rect: Rect)
        /// The still at `url`, the layer fully lit, shown through a mask the app makes from `light`.
        case light(url: String, light: Light, rect: Rect)
        /// A part of the layer below drifting on, drawn from a still of it.
        case drift(Drift, rect: Rect)
        /// One the app can't draw, skipped. `isPartOfPoster` when it stands for pixels of the poster, as a swap does,
        /// where particles, lights and drifts only add to it.
        case unsupported(kind: String, isPartOfPoster: Bool = false)

        /// Where the overlay goes, as fractions of the poster view.
        var rect: Rect? {
            switch self {
            case .particles(_, let rect), .swap(_, let rect), .light(_, _, let rect), .drift(_, let rect):
                return rect
            case .unsupported:
                return nil
            }
        }

        private enum CodingKeys: String, CodingKey {
            case kind
            case url
            case rect
            case particles
            case swap
            case light
            case maskURL = "mask_url"
            case textureRect = "texture_rect"
            case dir
            case distance
            case cycles
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let kind = (try? container.decode(String.self, forKey: .kind)) ?? ""
            let url = try? container.decode(String.self, forKey: .url)
            guard let rect = try? container.decode(Rect.self, forKey: .rect) else {
                self = .unsupported(kind: kind, isPartOfPoster: kind == "frames" && container.contains(.swap))
                return
            }

            switch kind {
            case "frames":
                if let particles = try? container.decode(Particles.self, forKey: .particles), particles.isSupported {
                    self = .particles(particles, rect: rect)
                } else if let swap = try? container.decode(Swap.self, forKey: .swap), swap.isSupported {
                    self = .swap(swap, rect: rect)
                } else {
                    self = .unsupported(kind: kind, isPartOfPoster: container.contains(.swap))
                }
            case "reveal":
                guard let url = url else {
                    self = .unsupported(kind: kind)
                    return
                }
                if let light = try? container.decode(Light.self, forKey: .light), light.isSupported {
                    self = .light(url: url, light: light, rect: rect)
                } else {
                    self = .unsupported(kind: kind)
                }
            case "drift":
                guard let url = url, let maskURL = try? container.decode(String.self, forKey: .maskURL),
                      let textureRect = try? container.decode(Rect.self, forKey: .textureRect),
                      let dir = try? container.decode([Double].self, forKey: .dir),
                      let distance = try? container.decode(Double.self, forKey: .distance),
                      let cycles = try? container.decode(Int.self, forKey: .cycles) else {
                    self = .unsupported(kind: kind)
                    return
                }
                let drift = Drift(textureURL: url, maskURL: maskURL, textureRect: textureRect, dir: dir, distance: distance, cycles: cycles)
                self = drift.isSupported(in: rect) ? .drift(drift, rect: rect) : .unsupported(kind: kind)
            default:
                self = .unsupported(kind: kind)
            }
        }
    }

    /// Two copies of `textureURL`, a still of the layer below and a margin round the rect, seen through `maskURL`.
    /// At `t`, with q = cycles t / loop, the lower copy is drawn whole slid by (((q + 0.5) mod 1) − 0.5) `distance`
    /// along `dir`, and the upper one over it slid by ((q mod 1) − 0.5) `distance` at an opacity of 1 − |2 ((q + 0.5)
    /// mod 1) − 1|: each copy jumps back while the other one covers it. `dir` is a unit vector in the poster, y down;
    /// `distance` is a fraction of the poster's width. At rest the drift is the layer below as it is.
    struct Drift {
        static let maximumDistance = 0.3

        let textureURL: String
        let maskURL: String
        let textureRect: Rect
        let dir: [Double]
        let distance: Double
        let cycles: Int

        /// Where the lower and the upper copy are slid to, as fractions of `distance`, and the upper one's opacity.
        static func copies(at time: Double, loop: Double, cycles: Int) -> (lower: Double, upper: Double, upperOpacity: Double) {
            let q = Double(cycles) * time / loop
            let p1 = (q + 0.5 - (q + 0.5).rounded(.down))
            let p2 = q - q.rounded(.down)
            return (p1 - 0.5, p2 - 0.5, abs(2 * p1 - 1))
        }

        fileprivate func isSupported(in rect: Rect) -> Bool {
            let r = rect.value, t = textureRect.value.insetBy(dx: -1e-3, dy: -1e-3)
            return dir.count == 2 && abs(hypot(dir[0], dir[1]) - 1) < 1e-3 && distance > 0 && distance <= Drift.maximumDistance
                && (1...8).contains(cycles) && t.contains(r)
        }
    }

    struct Layer: Decodable {
        /// Movement at full tilt, as a fraction of the poster view's width: sideways, and up and down unless `shiftY` says.
        let shift: Double
        /// Up and down movement at full tilt, when it differs from `shift`: a figure standing on the ground moves with it.
        let shiftY: Double?
        let image: Image?
        let overlay: Overlay?
        /// What the layer is, and its nearness from 0 (back) to 1 (front). Not drawn: they're for tools that show the
        /// layers apart.
        let name: String?
        let depth: Double?
        /// The whole layer moves, scales, turns or fades over the loop and comes back. Use `validMotion`: one the app
        /// can't follow is left out, and the layer stays still.
        let motion: Motion?

        /// Tracks sampled evenly over the loop, read linearly and round the loop's end. At `t` the layer's point `p`, in
        /// the poster's pixels from its top left, is drawn at o + (x W, y H) + R(rotation) diag(sx, sy) (p − o), where
        /// `o` is `origin` (a fraction of the poster, its middle when it doesn't say) and the rotation is in degrees,
        /// clockwise, plus 360 `turns` over the loop. A track it doesn't have stays at rest: 0, or 1 for the scales and
        /// the opacity. Its first sample is the poster at rest.
        struct Motion: Decodable {
            static let maximumSamples = 120
            static let maximumTurns = 8

            struct Values: Equatable {
                var x = 0.0
                var y = 0.0
                var scaleX = 1.0
                var scaleY = 1.0
                var rotation = 0.0
                var opacity = 1.0
            }

            let origin: [Double]?
            let tracks: [String: [Double]]
            let turns: Int?

            func values(at time: Double, loop: Double) -> Values {
                let u = (time.truncatingRemainder(dividingBy: loop) + loop).truncatingRemainder(dividingBy: loop) / loop
                func read(_ key: String, _ rest: Double) -> Double {
                    guard let samples = tracks[key], samples.isEmpty == false else { return rest }
                    let f = u * Double(samples.count)
                    let i = Int(f) % samples.count
                    let next = samples[(i + 1) % samples.count]
                    return samples[i] + (next - samples[i]) * (f - f.rounded(.down))
                }
                return Values(x: read("x", 0), y: read("y", 0), scaleX: read("sx", 1), scaleY: read("sy", 1),
                              rotation: read("rotation", 0) + 360 * Double(turns ?? 0) * u, opacity: read("opacity", 1))
            }

            /// The point it turns and grows round, as a fraction of the poster from its top left.
            var center: CGPoint {
                guard let origin = origin, origin.count == 2 else { return CGPoint(x: 0.5, y: 0.5) }
                return CGPoint(x: origin[0], y: origin[1])
            }

            /// The most samples any track has, so a player can step through every one of them.
            var sampleCount: Int {
                return tracks.values.map(\.count).max() ?? 0
            }

            fileprivate var isValid: Bool {
                let limits: [String: ClosedRange<Double>] = ["x": -0.25...0.25, "y": -0.25...0.25, "sx": 0.5...2, "sy": 0.5...2,
                                                             "rotation": -180...180, "opacity": 0...1]
                let tracksFit = tracks.allSatisfy { key, samples in
                    guard let range = limits[key] else { return false }
                    return (2...Motion.maximumSamples).contains(samples.count) && samples.allSatisfy { $0.isFinite && range.contains($0) }
                }
                let originFits = origin == nil || (origin?.count == 2 && origin?.allSatisfy { $0.isFinite && abs($0) <= 10 } == true)
                return tracksFit && originFits && (-Motion.maximumTurns...Motion.maximumTurns).contains(turns ?? 0) && (tracks.isEmpty == false || (turns ?? 0) != 0)
            }
        }

        private enum CodingKeys: String, CodingKey {
            case shift
            case shiftY = "shift_y"
            case image
            case overlay
            case name
            case depth
            case motion
        }

        var validMotion: Motion? {
            guard let motion = motion, motion.isValid else { return nil }
            return motion
        }

        /// The layer's still and where it goes. A layer that shows a swap instead has none of its own: the swap's
        /// first picture is the poster at rest. Particles and lights only add to the poster, so a layer that is only
        /// one of those has no still.
        var still: (url: String, rect: Rect)? {
            if let image = image {
                return (image.url, image.rect)
            }
            guard case .swap(let swap, let rect)? = overlay else { return nil }
            return (swap.pictureAURL, rect)
        }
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
        for layer in layers where layer.image == nil {
            if case .unsupported(_, isPartOfPoster: true)? = layer.overlay {
                throw ValidationError.missingPartOfPoster
            }
        }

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
        /// The same living poster at half size, for small places, and its width in pixels. Missing from entries
        /// published before it existed.
        let manifestSmall: String?
        let smallWidth: Int?

        enum CodingKeys: String, CodingKey {
            case manifest
            case tmdbId = "tmdb_id"
            case tmdbPoster = "tmdb_poster"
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

    private enum CodingKeys: String, CodingKey {
        case schema
        case items
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schema = try container.decode(String.self, forKey: .schema)
        // An entry the app can't read is left out, not the whole index: every other title keeps its living poster.
        items = try container.decode([String: LenientEntry].self, forKey: .items).compactMapValues(\.entry)
    }

    private struct LenientEntry: Decodable {
        let entry: Entry?

        init(from decoder: Decoder) throws {
            entry = try? Entry(from: decoder)
        }
    }
}
