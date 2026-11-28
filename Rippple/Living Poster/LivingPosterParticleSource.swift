//
//  LivingPosterParticleSource.swift
//  Rippple
//
//  Created by Kevin Cador on 23/11/2026.
//  Copyright © Trakt. All rights reserved.
//

import CoreGraphics
import Foundation

/// Draws a bundle's particles from their description, with the sums the bundle's own frames were made with, so the
/// app shows the same animation without downloading it. A frame is a transparent bitmap with a soft dot for each
/// particle, or a streak for rain, and any frame can be drawn without the ones before it. The loops that go over
/// pixels count with `while` and compare by hand: in a build that isn't optimized, a range and `min` cost several times
/// more each time round, and a screen of posters goes round them millions of times a second.
final class LivingPosterParticleSource: LivingPosterFrameSource {
    private enum Constant {
        /// Dots this soft gain nothing from more pixels, and a frame stays light to hand to the screen.
        static let maximumPosterWidth: CGFloat = 384
        /// The bundle's frames were drawn large and scaled down, which spreads a dot by this much, in squared pixels.
        static let scalingSpread: Float = 1.0 / 12
        /// A glow is a second, wider dot this strong.
        static let glowStrength: Float = 0.22
        /// A dot is drawn this many times its spread from its centre.
        static let reach: Float = 3
        static let faintestAlpha: Float = 1.0 / 255
        static let maximumDotSize = 96
        /// Scaling a thin line down softens it by this much across, in squared pixels.
        static let streakSpread: Float = 0.15
        /// A line more than one line wide comes out this much wider than it says.
        static let wideLineGain: Float = 0.7
        /// A streak is drawn a stretch of this many pixels at a time, so a long one costs its length, not the frame.
        static let streakSection: Float = 64
        static let maximumStreakSections = 64
        /// No poster is this tall for its width; a bundle that says so doesn't get a frame that size.
        static let maximumHeightRatio: CGFloat = 4
        static let bytesPerPixel = 4
    }

    /// A row of `LivingPosterManifest.Particles.System.particles`.
    private enum Column {
        static let depth = 0
        static let along = 1
        static let across = 2
        static let crossings = 3
        static let wiggleCycles = 4
        static let secondWiggleCycles = 5
        static let wigglePhase = 6
        static let secondWigglePhase = 7
        static let flickerCycles = 8
        static let flickerPhase = 9
    }

    /// The pixels a frame covers: the part of an overlay that's on the poster, out to whole pixels. The frames are
    /// drawn for it and the view that shows them is placed on it, so a dot lands where the description says.
    struct Frame {
        let posterWidth: Int
        let posterHeight: Int
        let x: Int
        let y: Int
        let width: Int
        let height: Int

        /// The frame's place in the poster, as fractions of it.
        var rect: CGRect {
            return CGRect(x: CGFloat(x) / CGFloat(posterWidth), y: CGFloat(y) / CGFloat(posterHeight),
                          width: CGFloat(width) / CGFloat(posterWidth), height: CGFloat(height) / CGFloat(posterHeight))
        }

        /// `rect` is the overlay's place in the poster, as fractions of it, and `bundleSize` the size the bundle was
        /// made at. Nil for an overlay with no part on the poster, which has nothing to draw.
        init?(rect: CGRect, bundleSize: CGSize) {
            let rect = rect.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            guard rect.isNull == false, rect.width > 0, rect.height > 0 else { return nil }
            let posterWidth = max(1, min(bundleSize.width, Constant.maximumPosterWidth).rounded())
            let ratio = min(max(bundleSize.height / max(bundleSize.width, 1), 0), Constant.maximumHeightRatio)
            let posterHeight = max(1, (posterWidth * ratio).rounded())
            self.posterWidth = Int(posterWidth)
            self.posterHeight = Int(posterHeight)
            x = min(Int((rect.minX * posterWidth).rounded(.down)), self.posterWidth - 1)
            y = min(Int((rect.minY * posterHeight).rounded(.down)), self.posterHeight - 1)
            width = max(1, min(Int((rect.maxX * posterWidth).rounded(.up)), self.posterWidth) - x)
            height = max(1, min(Int((rect.maxY * posterHeight).rounded(.up)), self.posterHeight) - y)
        }
    }

    private struct System {
        let model: LivingPosterManifest.Particles.System
        /// Every row of `model.particles`, one after the other.
        let rows: [Float]
        /// Blue, green and red, from 0 to 255: the order of a pixel's bytes.
        let color: (Float, Float, Float)
        /// How much shows at each pixel of the frame, from 0 to 255; nil when the particles show everywhere.
        let mask: [UInt8]?
    }

    private let loopDuration: Double
    private let frameCount: Int
    private let framesPerSecond: Double
    /// The poster's width in the frame's pixels. Every length of the description is a fraction of it.
    private let posterWidth: Float
    /// The frame's place in the poster, in pixels.
    private let originX: Int
    private let originY: Int
    private let width: Int
    private let height: Int
    private let posterHeight: Int
    private let particles: LivingPosterManifest.Particles
    /// The still of each system that has one, until `open` has read them.
    private var masks: [CGImage?]
    /// Made by `open`: reading the masks pixel by pixel is work for the decoder's queue, not for the thread that
    /// asks for the animation.
    private var systems = [System]()
    /// The four curves of the dot being drawn: across and down, for the dot and for its glow.
    private let curves = UnsafeMutablePointer<Float>.allocate(capacity: 4 * Constant.maximumDotSize)

    /// `masks` holds the still of each system that has one.
    init(particles: LivingPosterManifest.Particles, frame: Frame, masks: [CGImage?], subdivisions: Int = 1) {
        loopDuration = particles.loopDuration
        frameCount = (particles.frameCount ?? 0) * max(subdivisions, 1)
        framesPerSecond = LivingPosterManifest.Particles.framesPerSecond * Double(max(subdivisions, 1))
        posterWidth = Float(frame.posterWidth)
        originX = frame.x
        originY = frame.y
        width = frame.width
        height = frame.height
        posterHeight = frame.posterHeight
        self.particles = particles
        self.masks = masks
    }

    deinit {
        curves.deallocate()
    }

    func open() -> [CFTimeInterval] {
        if systems.isEmpty {
            let masks = masks
            let posterSize = CGSize(width: CGFloat(posterWidth), height: CGFloat(posterHeight))
            let pixels = CGRect(x: originX, y: originY, width: width, height: height)
            systems = particles.systems.enumerated().map { index, model in
                let color = model.color.map { Float(min(max($0, 0), 1)) * 255 }
                return System(model: model,
                              rows: model.particles.flatMap { $0.map { Float($0) } },
                              color: (color[2], color[1], color[0]),
                              mask: index < masks.count ? masks[index].flatMap { LivingPosterParticleSource.alpha(of: $0, posterSize: posterSize, frame: pixels) } : nil)
            }
            // Drawing only reads the alpha kept from each mask: the images go back to the cache that holds them.
            self.masks = []
        }
        return Array(repeating: 1 / framesPerSecond, count: frameCount)
    }

    func frame(at index: Int) -> CGImage? {
        let bytesPerRow = width * Constant.bytesPerPixel
        guard let memory = calloc(height, bytesPerRow) else { return nil }
        let pixels = memory.assumingMemoryBound(to: UInt8.self)
        let time = Float(Double(index) / framesPerSecond)
        for system in systems {
            system.rows.withUnsafeBufferPointer { rows in
                if let mask = system.mask {
                    mask.withUnsafeBufferPointer { draw(system, rows: rows, mask: $0.baseAddress, at: time, into: pixels) }
                } else {
                    draw(system, rows: rows, mask: nil, at: time, into: pixels)
                }
            }
        }

        let release: CGDataProviderReleaseDataCallback = { _, data, _ in
            free(UnsafeMutableRawPointer(mutating: data))
        }
        guard let provider = CGDataProvider(dataInfo: nil, data: memory, size: height * bytesPerRow, releaseData: release) else {
            free(memory)
            return nil
        }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8 * Constant.bytesPerPixel, bytesPerRow: bytesPerRow,
                       space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Where each particle is at `time`, how bright, and its dot over what's already drawn.
    private func draw(_ system: System, rows: UnsafeBufferPointer<Float>, mask: UnsafePointer<UInt8>?, at time: Float,
                      into pixels: UnsafeMutablePointer<UInt8>) {
        let model = system.model
        let turn = 2 * Float.pi / Float(loopDuration)
        let progress = time / Float(loopDuration)
        let alongX = Float(model.direction[0])
        let alongY = Float(model.direction[1])
        let fieldAlong = Float(model.field[0]) * posterWidth
        let fieldAcross = Float(model.field[1]) * posterWidth
        let fieldLength = Float(model.field[2]) * posterWidth
        let wiggle = Float(model.wiggle) * posterWidth
        let size = Float(model.size) * posterWidth
        let opacity = Float(model.opacity)
        let flicker = Float(model.flicker)
        let glow = Float(model.glow)
        let streak = Float(model.streak ?? 0) * posterWidth
        let line = max(Float(model.line ?? 0) * posterWidth, 1e-3)
        // Where the streaks of a system cross, the strongest shows, as in the frames the bundle was made from: they're
        // gathered here, then put over what's already drawn.
        let streaks: UnsafeMutablePointer<Float>? = streak > 0 ? .allocate(capacity: width * height) : nil
        streaks?.initialize(repeating: 0, count: width * height)
        defer {
            if let streaks = streaks {
                blend(streaks, color: system.color, into: pixels)
                streaks.deallocate()
            }
        }
        let (blue, green, red) = system.color
        let bytesPerPixel = Constant.bytesPerPixel
        let bytesPerRow = width * bytesPerPixel
        let faintestAlpha = Constant.faintestAlpha
        let dotCurve = curves
        let dotRowCurve = curves + Constant.maximumDotSize
        let glowCurve = curves + 2 * Constant.maximumDotSize
        let glowRowCurve = curves + 3 * Constant.maximumDotSize

        var row = 0
        while row + LivingPosterManifest.Particles.rowLength <= rows.count {
            defer { row += LivingPosterManifest.Particles.rowLength }
            let depth = rows[row + Column.depth]
            var along = rows[row + Column.along] * posterWidth
            var across = rows[row + Column.across] * posterWidth
            let wave = sin(rows[row + Column.wiggleCycles] * turn * time + rows[row + Column.wigglePhase])
            if model.speed > 0 {
                along = (along + rows[row + Column.crossings] * fieldLength * progress).truncatingRemainder(dividingBy: fieldLength)
                across += wiggle * depth * wave
            } else {
                along += wiggle * wave
                across += wiggle * 0.8 * sin(rows[row + Column.secondWiggleCycles] * turn * time + rows[row + Column.secondWigglePhase])
            }
            // A pixel's centre is half a pixel into it.
            let x = alongX * (fieldAlong + along) - alongY * (fieldAcross + across) - 0.5 - Float(originX)
            let y = alongY * (fieldAlong + along) + alongX * (fieldAcross + across) - 0.5 - Float(originY)

            var alpha = opacity * (0.45 + 0.55 * depth)
            if flicker > 0 {
                alpha *= 1 - flicker * 0.5 * (1 - cos(rows[row + Column.flickerCycles] * turn * time + rows[row + Column.flickerPhase]))
            }

            if let streaks = streaks {
                let lines = max(1, (size * depth * 0.6 / line).rounded())
                drawStreak(headX: x, headY: y, alongX: alongX, alongY: alongY, length: streak * depth,
                           wide: (lines == 1 ? lines : lines + Constant.wideLineGain) * line, alpha: alpha, mask: mask, into: streaks)
                continue
            }

            // Scaling down spreads a dot and dims it by as much, so its light adds up to the same.
            let spread = size * depth * 0.6
            let dotSpread = spread * spread + Constant.scalingSpread
            let dotAlpha = alpha * spread * spread / dotSpread
            let glowSpread = spread * glow * spread * glow + Constant.scalingSpread
            let glowAlpha = glow > 0 ? alpha * Constant.glowStrength * (glowSpread - Constant.scalingSpread) / glowSpread : 0
            let reach = (Constant.reach * max(dotSpread, glow > 0 ? glowSpread : 0).squareRoot()).rounded(.up)
            guard x.isFinite, y.isFinite, abs(x) < 1e6, abs(y) < 1e6, reach.isFinite, reach < Float(Constant.maximumDotSize) else { continue }
            let radius = Int(reach)
            let left = max(0, Int(x) - radius)
            let right = min(width - 1, Int(x) + radius)
            let top = max(0, Int(y) - radius)
            let bottom = min(height - 1, Int(y) + radius)
            guard left <= right, top <= bottom, right - left < Constant.maximumDotSize, bottom - top < Constant.maximumDotSize else { continue }

            var column = left
            while column <= right {
                let distance = Float(column) - x
                dotCurve[column - left] = exp(-distance * distance / (2 * dotSpread))
                glowCurve[column - left] = glowAlpha > 0 ? exp(-distance * distance / (2 * glowSpread)) : 0
                column += 1
            }
            var line = top
            while line <= bottom {
                let distance = Float(line) - y
                dotRowCurve[line - top] = dotAlpha * exp(-distance * distance / (2 * dotSpread))
                glowRowCurve[line - top] = glowAlpha > 0 ? glowAlpha * exp(-distance * distance / (2 * glowSpread)) : 0
                line += 1
            }

            line = top
            while line <= bottom {
                let dotRow = dotRowCurve[line - top]
                let glowRow = glowRowCurve[line - top]
                var offset = line * bytesPerRow + left * bytesPerPixel
                var maskOffset = line * width + left
                column = left
                while column <= right {
                    let sum = dotRow * dotCurve[column - left] + glowRow * glowCurve[column - left]
                    var coverage = sum < 1 ? sum : 1
                    if let mask = mask {
                        coverage *= Float(mask[maskOffset]) / 255
                    }
                    if coverage > faintestAlpha {
                        if pixels[offset + 3] == 0 {
                            pixels[offset] = UInt8(blue * coverage)
                            pixels[offset + 1] = UInt8(green * coverage)
                            pixels[offset + 2] = UInt8(red * coverage)
                            pixels[offset + 3] = UInt8(255 * coverage)
                        } else {
                            let rest = 1 - coverage
                            let newBlue = Float(pixels[offset]) * rest + blue * coverage
                            let newGreen = Float(pixels[offset + 1]) * rest + green * coverage
                            let newRed = Float(pixels[offset + 2]) * rest + red * coverage
                            let newAlpha = Float(pixels[offset + 3]) * rest + 255 * coverage
                            pixels[offset] = UInt8(newBlue < 255 ? newBlue : 255)
                            pixels[offset + 1] = UInt8(newGreen < 255 ? newGreen : 255)
                            pixels[offset + 2] = UInt8(newRed < 255 ? newRed : 255)
                            pixels[offset + 3] = UInt8(newAlpha < 255 ? newAlpha : 255)
                        }
                    }
                    offset += bytesPerPixel
                    maskOffset += 1
                    column += 1
                }
                line += 1
            }
        }
    }

    /// A streak, rain's: a line from the particle back along its way, `length` long and `wide` across before the
    /// scaling softens it. It's kept in `streaks` wherever it's the strongest there so far.
    private func drawStreak(headX: Float, headY: Float, alongX: Float, alongY: Float, length: Float, wide: Float, alpha: Float,
                            mask: UnsafePointer<UInt8>?, into streaks: UnsafeMutablePointer<Float>) {
        let spread = wide * wide / 12 + Constant.streakSpread
        // As much light as the line holds, across: a line thinner than a pixel is that much fainter.
        let peak = min(alpha, alpha * wide / (2 * Float.pi * spread).squareRoot(), 1)
        let reach = (Constant.reach * spread.squareRoot()).rounded(.up)
        guard headX.isFinite, headY.isFinite, alongX.isFinite, alongY.isFinite, length.isFinite, length >= 0, peak.isFinite, peak > 0,
              abs(headX) < 1e6, abs(headY) < 1e6, reach.isFinite, reach < Float(Constant.maximumDotSize) else { return }

        // The stretch of the line that comes within reach of the frame: the rest of a long streak isn't gone over.
        var near: Float = 0
        var far = min(length, 1e6)
        for (head, along, limit) in [(headX, alongX, Float(width - 1)), (headY, alongY, Float(height - 1))] {
            if along == 0 {
                guard head >= -reach, head <= limit + reach else { return }
            } else {
                let first = (head + reach) / along
                let second = (head - limit - reach) / along
                near = max(near, min(first, second))
                far = min(far, max(first, second))
            }
        }
        let visible = (far - near) * (alongX * alongX + alongY * alongY).squareRoot()
        guard near <= far, visible.isFinite else { return }
        let sections = min(max(1, Int((visible / Constant.streakSection).rounded(.up))), Constant.maximumStreakSections)

        for section in 0..<sections {
            let start = near + (far - near) * Float(section) / Float(sections)
            let end = near + (far - near) * Float(section + 1) / Float(sections)
            let startX = headX - alongX * start
            let startY = headY - alongY * start
            let endX = headX - alongX * end
            let endY = headY - alongY * end
            let left = max(0, Int((min(startX, endX) - reach).rounded(.down)))
            let right = min(width - 1, Int((max(startX, endX) + reach).rounded(.up)))
            let top = max(0, Int((min(startY, endY) - reach).rounded(.down)))
            let bottom = min(height - 1, Int((max(startY, endY) + reach).rounded(.up)))
            guard left <= right, top <= bottom else { continue }
            var row = top
            while row <= bottom {
                let fromHeadY = Float(row) - headY
                var pixel = row * width + left
                var column = left
                while column <= right {
                    let fromHeadX = Float(column) - headX
                    // The nearest point of the whole line, and how far the pixel is from it.
                    let along = -(fromHeadX * alongX + fromHeadY * alongY)
                    let ahead: Float = along <= 0 ? 0 : along
                    let back = length < ahead ? length : ahead
                    let offX = fromHeadX + alongX * back
                    let offY = fromHeadY + alongY * back
                    var coverage = peak * exp(-(offX * offX + offY * offY) / (2 * spread))
                    if let mask = mask {
                        coverage *= Float(mask[pixel]) / 255
                    }
                    if coverage > streaks[pixel] {
                        streaks[pixel] = coverage
                    }
                    pixel += 1
                    column += 1
                }
                row += 1
            }
        }
    }

    /// A system's streaks, in its colour, over what's already drawn.
    private func blend(_ streaks: UnsafeMutablePointer<Float>, color: (Float, Float, Float), into pixels: UnsafeMutablePointer<UInt8>) {
        let (blue, green, red) = color
        let faintestAlpha = Constant.faintestAlpha
        let bytesPerPixel = Constant.bytesPerPixel
        let count = width * height
        var pixel = 0
        var offset = 0
        while pixel < count {
            let strength = streaks[pixel]
            let coverage: Float = strength > 1 ? 1 : strength
            if coverage > faintestAlpha {
                if pixels[offset + 3] == 0 {
                    pixels[offset] = UInt8(blue * coverage)
                    pixels[offset + 1] = UInt8(green * coverage)
                    pixels[offset + 2] = UInt8(red * coverage)
                    pixels[offset + 3] = UInt8(255 * coverage)
                } else {
                    let rest = 1 - coverage
                    let newBlue = Float(pixels[offset]) * rest + blue * coverage
                    let newGreen = Float(pixels[offset + 1]) * rest + green * coverage
                    let newRed = Float(pixels[offset + 2]) * rest + red * coverage
                    let newAlpha = Float(pixels[offset + 3]) * rest + 255 * coverage
                    pixels[offset] = UInt8(newBlue < 255 ? newBlue : 255)
                    pixels[offset + 1] = UInt8(newGreen < 255 ? newGreen : 255)
                    pixels[offset + 2] = UInt8(newRed < 255 ? newRed : 255)
                    pixels[offset + 3] = UInt8(newAlpha < 255 ? newAlpha : 255)
                }
            }
            pixel += 1
            offset += bytesPerPixel
        }
    }

    /// The alpha of `image`, which covers the whole poster, at each pixel of the frame.
    private static func alpha(of image: CGImage, posterSize: CGSize, frame: CGRect) -> [UInt8]? {
        let width = Int(frame.width)
        let height = Int(frame.height)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * Constant.bytesPerPixel,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // Core Graphics counts rows from the bottom, the frame from the top.
        context.draw(image, in: CGRect(x: -frame.minX, y: frame.maxY - posterSize.height, width: posterSize.width, height: posterSize.height))
        guard let data = context.data else { return nil }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        return (0..<width * height).map { bytes[$0 * Constant.bytesPerPixel + 3] }
    }
}
