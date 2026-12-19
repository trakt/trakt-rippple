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
        /// A rock is this much lighter at its top and darker at its bottom, as a share of its colour.
        static let rockShade: Float = 0.35
        static let maximumRockCorners = 7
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
        static let spriteCell = 10
        static let turns = 11
        static let bornAlong = 12
        static let bornAcross = 13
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
        let rowLength: Int
        let sprite: Sprite?
    }

    /// A sprite's cells side by side, premultiplied blue, green, red and alpha from 0 to 255.
    private struct Sprite {
        let pixels: [Float]
        let cellWidth: Int
        let cellHeight: Int
        let cells: Int
        let flips: Bool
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
    /// The sprite of each system that has one, until `open` has read them.
    private var sprites: [CGImage?]
    /// Made by `open`: reading the masks pixel by pixel is work for the decoder's queue, not for the thread that
    /// asks for the animation.
    private var systems = [System]()
    /// The four curves of the dot being drawn: across and down, for the dot and for its glow.
    private let curves = UnsafeMutablePointer<Float>.allocate(capacity: 4 * Constant.maximumDotSize)

    /// `masks` holds the still of each system that has one, and `sprites` its sprite.
    init(particles: LivingPosterManifest.Particles, frame: Frame, masks: [CGImage?], sprites: [CGImage?] = [], subdivisions: Int = 1) {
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
        self.sprites = sprites
    }

    deinit {
        curves.deallocate()
    }

    func open() -> [CFTimeInterval] {
        if systems.isEmpty {
            let masks = masks
            let sprites = sprites
            let rowLength = LivingPosterManifest.Particles.rowLength(version: particles.version)
            let posterSize = CGSize(width: CGFloat(posterWidth), height: CGFloat(posterHeight))
            let pixels = CGRect(x: originX, y: originY, width: width, height: height)
            systems = particles.systems.enumerated().map { index, model in
                let color = model.color.map { Float(min(max($0, 0), 1)) * 255 }
                let sprite = model.sprite.flatMap { sprite in
                    index < sprites.count ? sprites[index].flatMap { LivingPosterParticleSource.cells(of: $0, count: sprite.cells, flips: sprite.flip ?? false) } : nil
                }
                return System(model: model,
                              rows: model.particles.flatMap { $0.map { Float($0) } },
                              color: (color[2], color[1], color[0]),
                              mask: index < masks.count ? masks[index].flatMap { LivingPosterParticleSource.alpha(of: $0, posterSize: posterSize, frame: pixels) } : nil,
                              rowLength: rowLength, sprite: sprite)
            }
            // Drawing only reads what was kept from each mask and sprite: the images go back to the cache that holds them.
            self.masks = []
            self.sprites = []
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
        let fades = model.tail == "fade"
        let hops = Float(model.bounce?.hops ?? 0)
        let hop = Float(model.bounce?.height ?? 0) * posterWidth
        let isRock = model.shape == "rock" && streak == 0 && model.speed > 0 && system.sprite == nil
        let emit = model.emit
        let life = Float(emit?.life ?? 1)
        let emitX = Float(emit?.origin[0] ?? 0) * posterWidth
        let emitY = Float(emit?.origin[1] ?? 0) * posterWidth
        let firstAngle = Float(emit?.spread[0] ?? 0) * Float.pi / 180
        let angleRange = Float((emit?.spread[1] ?? 0) - (emit?.spread[0] ?? 0)) * Float.pi / 180
        let emitSpeed = Float(emit?.speed ?? 0) * posterWidth
        let gravity = Float(emit?.gravity ?? 0) * posterWidth
        let minimumRadius = Float(emit?.minimumRadius ?? 0) * posterWidth
        let inward = emit?.inward ?? false
        let extentX = Float(emit?.extent?.first ?? 0) * posterWidth
        let extentY = Float(emit?.extent?.last ?? 0) * posterWidth
        let grow = Float(emit?.grow ?? 0)
        let wind = Float(emit?.wind ?? 0) * posterWidth
        let rowLength = system.rowLength
        let sprite = system.sprite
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

        var row = 0
        while row + rowLength <= rows.count {
            defer { row += rowLength }
            let depth = rows[row + Column.depth]
            if emit != nil {
                // An emitted particle: how old it is in its current life, then where its ray and gravity have taken it.
                let births = rows[row + Column.crossings]
                guard births >= 1 else { continue }
                let period = Float(loopDuration) / births
                var share = (time / period + rows[row + Column.secondWigglePhase] / (2 * Float.pi)).truncatingRemainder(dividingBy: 1)
                if share < 0 {
                    share += 1
                }
                let age = share * period
                guard age < life else { continue }
                let angle = firstAngle + angleRange * rows[row + Column.along]
                let speed = emitSpeed * rows[row + Column.across]
                let distance = minimumRadius + speed * (inward ? life - age : age)
                var bornX: Float = 0
                var bornY: Float = 0
                if rowLength > Column.bornAcross {
                    bornX = rows[row + Column.bornAlong] * extentX
                    bornY = rows[row + Column.bornAcross] * extentY
                }
                let x = emitX + bornX + distance * cos(angle) + 0.5 * wind * age * age - 0.5 - Float(originX)
                let y = emitY + bornY + distance * sin(angle) + 0.5 * gravity * age * age - 0.5 - Float(originY)
                let wayX = (inward ? -speed : speed) * cos(angle) + wind * age
                let wayY = (inward ? -speed : speed) * sin(angle) + gravity * age
                let way = max((wayX * wayX + wayY * wayY).squareRoot(), 1e-6)
                var alpha = opacity * (0.45 + 0.55 * depth) * (1 - age / life)
                if flicker > 0 {
                    alpha *= 1 - flicker * 0.5 * (1 - cos(rows[row + Column.flickerCycles] * turn * time + rows[row + Column.flickerPhase]))
                }
                let growth = 1 + grow * age / life
                if let sprite = sprite {
                    drawSprite(sprite, row: row, rows: rows, x: x, y: y, half: size * depth * growth, time: time, alpha: alpha,
                               color: system.color, mask: mask, into: pixels)
                    continue
                }
                if let streaks = streaks {
                    let lines = max(1, (size * depth * 0.6 / line).rounded())
                    // A line grows out of the clear ring round the point, never back through it.
                    let flown = inward ? streak * depth : distance - minimumRadius
                    drawStreak(headX: x, headY: y, alongX: wayX / way, alongY: wayY / way, length: min(streak * depth, flown),
                               wide: (lines == 1 ? lines : lines + Constant.wideLineGain) * line, alpha: alpha, fades: fades, mask: mask,
                               into: streaks)
                    if fades {
                        drawDot(x: x, y: y, spread: size * depth * 0.6 * growth, glow: glow, alpha: alpha, color: system.color, mask: mask,
                                into: pixels)
                    }
                } else {
                    drawDot(x: x, y: y, spread: size * depth * 0.6 * growth, glow: glow, alpha: alpha, color: system.color, mask: mask, into: pixels)
                }
                continue
            }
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
            var y = alongY * (fieldAlong + along) + alongX * (fieldAcross + across) - 0.5 - Float(originY)
            if hops > 0, model.speed > 0 {
                // A hop is an arc up the screen that lands on the straight path: where in its hop the particle is,
                // from 0 to 1, is its share of the field times the hops, moved on by its second phase.
                var inHop = (hops * along / fieldLength + rows[row + Column.secondWigglePhase] / (2 * Float.pi)).truncatingRemainder(dividingBy: 1)
                if inHop < 0 {
                    inHop += 1
                }
                y -= hop * depth * 4 * inHop * (1 - inHop)
            }

            if isRock {
                var turn = rows[row + Column.wigglePhase]
                if hops > 0 {
                    turn += 2 * Float.pi * hops * along / fieldLength
                }
                let cycles = rows[row + Column.flickerCycles]
                drawRock(centerX: x, centerY: y, radius: size * depth, corners: 5 + (abs(cycles) < 1e6 ? Int(cycles) % 3 : 0),
                         phase: rows[row + Column.flickerPhase], turn: turn, alpha: opacity * (0.45 + 0.55 * depth),
                         color: system.color, mask: mask, into: pixels)
                continue
            }

            var alpha = opacity * (0.45 + 0.55 * depth)
            if flicker > 0 {
                alpha *= 1 - flicker * 0.5 * (1 - cos(rows[row + Column.flickerCycles] * turn * time + rows[row + Column.flickerPhase]))
            }

            if let sprite = sprite {
                drawSprite(sprite, row: row, rows: rows, x: x, y: y, half: size * depth, time: time, alpha: alpha,
                           color: system.color, mask: mask, into: pixels)
                continue
            }

            if let streaks = streaks {
                let lines = max(1, (size * depth * 0.6 / line).rounded())
                drawStreak(headX: x, headY: y, alongX: alongX, alongY: alongY, length: streak * depth,
                           wide: (lines == 1 ? lines : lines + Constant.wideLineGain) * line, alpha: alpha, fades: fades, mask: mask,
                           into: streaks)
                if fades {
                    drawDot(x: x, y: y, spread: size * depth * 0.6, glow: glow, alpha: alpha, color: system.color, mask: mask, into: pixels)
                }
                continue
            }

            drawDot(x: x, y: y, spread: size * depth * 0.6, glow: glow, alpha: alpha, color: system.color, mask: mask, into: pixels)
        }
    }

    /// A particle's sprite: its cell, `half` its half side, turned and tumbling as its row says, tinted and laid over
    /// what's already drawn. Each pixel reads the cell where the turn and the tumble take it back to, between its
    /// four nearest texels.
    private func drawSprite(_ sprite: Sprite, row: Int, rows: UnsafeBufferPointer<Float>, x: Float, y: Float, half: Float, time: Float,
                            alpha: Float, color: (Float, Float, Float), mask: UnsafePointer<UInt8>?, into pixels: UnsafeMutablePointer<UInt8>) {
        let turn = 2 * Float.pi / Float(loopDuration)
        let angle = rows[row + Column.flickerPhase] + rows[row + Column.turns] * turn * time
        let squeeze = sprite.flips ? cos(rows[row + Column.secondWiggleCycles] * turn * time + rows[row + Column.secondWigglePhase]) : 1
        let cell = Int(rows[row + Column.spriteCell])
        guard abs(squeeze) >= 0.05, half > 0.2, alpha > 0, cell >= 0, cell < sprite.cells, x.isFinite, y.isFinite, abs(x) < 1e6, abs(y) < 1e6,
              half < Float(Constant.maximumDotSize) else { return }
        let reach = half * 1.415 + 2
        let left = max(0, Int((x - reach).rounded(.down)))
        let right = min(width - 1, Int((x + reach).rounded(.up)))
        let top = max(0, Int((y - reach).rounded(.down)))
        let bottom = min(height - 1, Int((y + reach).rounded(.up)))
        guard left <= right, top <= bottom else { return }
        let c = cos(angle)
        let s = sin(angle)
        let scaleX = Float(sprite.cellWidth) / (2 * half)
        let scaleY = Float(sprite.cellHeight) / (2 * half)
        let (blue, green, red) = (color.0 / 255, color.1 / 255, color.2 / 255)
        let rowWidth = sprite.cellWidth * sprite.cells
        let cellLeft = cell * sprite.cellWidth
        let bytesPerPixel = Constant.bytesPerPixel
        let bytesPerRow = width * bytesPerPixel
        sprite.pixels.withUnsafeBufferPointer { texels in
            // Where a texel of the cell starts, or -1 past its edges.
            func start(_ u: Int, _ v: Int) -> Int {
                return u >= 0 && v >= 0 && u < sprite.cellWidth && v < sprite.cellHeight ? ((v * rowWidth) + cellLeft + u) * bytesPerPixel : -1
            }
            var line = top
            while line <= bottom {
                let dy = Float(line) - y
                var column = left
                while column <= right {
                    defer { column += 1 }
                    let dx = Float(column) - x
                    let u = ((c * dx + s * dy) / squeeze + half) * scaleX - 0.5
                    let v = (-s * dx + c * dy + half) * scaleY - 0.5
                    if u <= -1 || v <= -1 || u >= Float(sprite.cellWidth) || v >= Float(sprite.cellHeight) {
                        continue
                    }
                    let u0 = Int(u.rounded(.down))
                    let v0 = Int(v.rounded(.down))
                    let fu = u - Float(u0)
                    let fv = v - Float(v0)
                    let corners = (start(u0, v0), start(u0 + 1, v0), start(u0, v0 + 1), start(u0 + 1, v0 + 1))
                    let weights = ((1 - fu) * (1 - fv), fu * (1 - fv), (1 - fu) * fv, fu * fv)
                    func read(_ channel: Int) -> Float {
                        var sum: Float = 0
                        if corners.0 >= 0 { sum += texels[corners.0 + channel] * weights.0 }
                        if corners.1 >= 0 { sum += texels[corners.1 + channel] * weights.1 }
                        if corners.2 >= 0 { sum += texels[corners.2 + channel] * weights.2 }
                        if corners.3 >= 0 { sum += texels[corners.3 + channel] * weights.3 }
                        return sum
                    }
                    let sample = (read(0), read(1), read(2), read(3))
                    var strength = alpha
                    if let mask = mask {
                        strength *= Float(mask[line * width + column]) / 255
                    }
                    let coverage = sample.3 / 255 * strength
                    if coverage <= Constant.faintestAlpha {
                        continue
                    }
                    let offset = line * bytesPerRow + column * bytesPerPixel
                    let rest = 1 - coverage
                    let newBlue = Float(pixels[offset]) * rest + sample.0 * blue * strength
                    let newGreen = Float(pixels[offset + 1]) * rest + sample.1 * green * strength
                    let newRed = Float(pixels[offset + 2]) * rest + sample.2 * red * strength
                    let newAlpha = Float(pixels[offset + 3]) * rest + 255 * coverage
                    pixels[offset] = UInt8(newBlue < 255 ? newBlue : 255)
                    pixels[offset + 1] = UInt8(newGreen < 255 ? newGreen : 255)
                    pixels[offset + 2] = UInt8(newRed < 255 ? newRed : 255)
                    pixels[offset + 3] = UInt8(newAlpha < 255 ? newAlpha : 255)
                }
                line += 1
            }
        }
    }

    /// A soft dot, and its glow when it has one, over what's already drawn.
    private func drawDot(x: Float, y: Float, spread: Float, glow: Float, alpha: Float, color: (Float, Float, Float),
                         mask: UnsafePointer<UInt8>?, into pixels: UnsafeMutablePointer<UInt8>) {
        let (blue, green, red) = color
        let bytesPerPixel = Constant.bytesPerPixel
        let bytesPerRow = width * bytesPerPixel
        let faintestAlpha = Constant.faintestAlpha
        let dotCurve = curves
        let dotRowCurve = curves + Constant.maximumDotSize
        let glowCurve = curves + 2 * Constant.maximumDotSize
        let glowRowCurve = curves + 3 * Constant.maximumDotSize
        // Scaling down spreads a dot and dims it by as much, so its light adds up to the same.
        let dotSpread = spread * spread + Constant.scalingSpread
        let dotAlpha = alpha * spread * spread / dotSpread
        let glowSpread = spread * glow * spread * glow + Constant.scalingSpread
        let glowAlpha = glow > 0 ? alpha * Constant.glowStrength * (glowSpread - Constant.scalingSpread) / glowSpread : 0
        let reach = (Constant.reach * max(dotSpread, glow > 0 ? glowSpread : 0).squareRoot()).rounded(.up)
        guard x.isFinite, y.isFinite, abs(x) < 1e6, abs(y) < 1e6, reach.isFinite, reach < Float(Constant.maximumDotSize) else { return }
        let radius = Int(reach)
        let left = max(0, Int(x) - radius)
        let right = min(width - 1, Int(x) + radius)
        let top = max(0, Int(y) - radius)
        let bottom = min(height - 1, Int(y) + radius)
        guard left <= right, top <= bottom, right - left < Constant.maximumDotSize, bottom - top < Constant.maximumDotSize else { return }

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

    /// A rock: a polygon whose corner j points at `turn` + 2πj/`corners`, `radius` times 0.78 + 0.22 sin(2.39996 j +
    /// 3 `phase`) from its centre, with an edge one pixel soft, lit lighter at its top and darker at its bottom, over
    /// what's already drawn.
    private func drawRock(centerX: Float, centerY: Float, radius: Float, corners: Int, phase: Float, turn: Float, alpha: Float,
                          color: (Float, Float, Float), mask: UnsafePointer<UInt8>?, into pixels: UnsafeMutablePointer<UInt8>) {
        guard centerX.isFinite, centerY.isFinite, abs(centerX) < 1e6, abs(centerY) < 1e6, radius > 0, radius < Float(Constant.maximumDotSize),
              corners >= 3, corners <= Constant.maximumRockCorners else { return }
        let step = 2 * Float.pi / Float(corners)
        var cornerX = [Float](repeating: 0, count: corners + 1)
        var cornerY = [Float](repeating: 0, count: corners + 1)
        var index = 0
        while index <= corners {
            let j = index % corners
            let reach = radius * (0.78 + 0.22 * sin(2.39996 * Float(j) + 3 * phase))
            cornerX[index] = reach * cos(turn + Float(index) * step)
            cornerY[index] = reach * sin(turn + Float(index) * step)
            index += 1
        }
        let (blue, green, red) = color
        let shade = Constant.rockShade
        let bytesPerRow = width * Constant.bytesPerPixel
        let left = max(0, Int(centerX - radius) - 2)
        let right = min(width - 1, Int(centerX + radius) + 2)
        let top = max(0, Int(centerY - radius) - 2)
        let bottom = min(height - 1, Int(centerY + radius) + 2)
        guard left <= right, top <= bottom else { return }
        var line = top
        while line <= bottom {
            let dy = Float(line) - centerY
            var light = 1 - shade * dy / radius
            light = light < 1 - shade ? 1 - shade : (light > 1 + shade ? 1 + shade : light)
            var column = left
            while column <= right {
                let dx = Float(column) - centerX
                var angle = (atan2(dy, dx) - turn).truncatingRemainder(dividingBy: 2 * Float.pi)
                if angle < 0 {
                    angle += 2 * Float.pi
                }
                var sector = Int(angle / step)
                sector = sector >= corners ? corners - 1 : sector
                let edgeX = cornerX[sector + 1] - cornerX[sector]
                let edgeY = cornerY[sector + 1] - cornerY[sector]
                let length = max((edgeX * edgeX + edgeY * edgeY).squareRoot(), 1e-6)
                let inside = (edgeX * (dy - cornerY[sector]) - edgeY * (dx - cornerX[sector])) / length + 0.5
                var coverage = (inside < 0 ? 0 : (inside > 1 ? 1 : inside)) * alpha
                if let mask = mask {
                    coverage *= Float(mask[line * width + column]) / 255
                }
                if coverage > Constant.faintestAlpha {
                    let offset = line * bytesPerRow + column * Constant.bytesPerPixel
                    let rest = 1 - coverage
                    let newBlue = Float(pixels[offset]) * rest + min(blue * light, 255) * coverage
                    let newGreen = Float(pixels[offset + 1]) * rest + min(green * light, 255) * coverage
                    let newRed = Float(pixels[offset + 2]) * rest + min(red * light, 255) * coverage
                    let newAlpha = Float(pixels[offset + 3]) * rest + 255 * coverage
                    pixels[offset] = UInt8(newBlue < 255 ? newBlue : 255)
                    pixels[offset + 1] = UInt8(newGreen < 255 ? newGreen : 255)
                    pixels[offset + 2] = UInt8(newRed < 255 ? newRed : 255)
                    pixels[offset + 3] = UInt8(newAlpha < 255 ? newAlpha : 255)
                }
                column += 1
            }
            line += 1
        }
    }

    /// A streak, rain's: a line from the particle back along its way, `length` long and `wide` across before the
    /// scaling softens it, fading to nothing at its end when it `fades`, a comet's. It's kept in `streaks` wherever
    /// it's the strongest there so far.
    private func drawStreak(headX: Float, headY: Float, alongX: Float, alongY: Float, length: Float, wide: Float, alpha: Float,
                            fades: Bool, mask: UnsafePointer<UInt8>?, into streaks: UnsafeMutablePointer<Float>) {
        let spread = wide * wide / 12 + Constant.streakSpread
        let fade: Float = fades && length > 0 ? 1 / length : 0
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
                    var coverage = peak * (1 - back * fade) * exp(-(offX * offX + offY * offY) / (2 * spread))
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

    /// A sprite's `count` cells, side by side in `image`, as premultiplied blue, green, red and alpha.
    private static func cells(of image: CGImage, count: Int, flips: Bool) -> Sprite? {
        let width = image.width
        let height = image.height
        guard count > 0, width >= count, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * Constant.bytesPerPixel,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data else { return nil }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        return Sprite(pixels: (0..<width * height * Constant.bytesPerPixel).map { Float(bytes[$0]) }, cellWidth: width / count,
                      cellHeight: height, cells: count, flips: flips)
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
