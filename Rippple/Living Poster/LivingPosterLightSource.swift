//
//  LivingPosterLightSource.swift
//  Rippple
//
//  Created by Kevin Cador on 24/11/2026.
//  Copyright © Trakt. All rights reserved.
//

import Accelerate
import CoreGraphics
import Foundation

/// Makes the mask of a bundle's light from its description: what the layer's lit still shows through. A frame is that
/// mask at one moment: the sum of the light's sources, each a curve times a still that says how strongly each pixel
/// takes it, points that twinkle, light falling down columns, a band sweeping across, or bands that switch on and off.
/// Any frame can be made without the ones before it. The sums that go over every pixel are Accelerate's: a screen of
/// posters makes thousands of masks a second, and a loop in Swift is many times slower in a build that isn't optimized.
/// The shapes that can't be summed that way are drawn through pointers, counting with `while` and comparing by hand,
/// which costs several times less there than a range, an array and `min`.
final class LivingPosterLightSource: LivingPosterFrameSource {
    private enum Constant {
        /// The bundle's masks are a fraction of this; a mask with more pixels isn't one of them.
        static let maximumPixelCount = 1 << 18
        static let bytesPerPixel = 4
        /// A still's alpha from 1 to 255 runs from the lowest gain to the highest in even ratios; 0 is no light.
        static let gainSteps: Double = 254
        /// A point that barely shows isn't drawn, as in the frames the bundle was made from.
        static let faintestPoint: Float = 0.003
        /// A column's light falls to this share of itself along its tail, and its sides are this steep.
        static let tailDecay: Float = 3
        static let faintestLevel: Float = 1.0 / 512
        /// A band's light is next to nothing this many widths from its middle.
        static let bandReach: Float = 4
    }

    /// A row of `LivingPosterManifest.Light.Source.points`.
    private enum PointColumn {
        static let x = 0
        static let y = 1
        static let cycles = 2
        static let phase = 3
    }

    /// A row of `LivingPosterManifest.Light.Source.columns`.
    private enum FallColumn {
        static let x = 0
        static let halfWidth = 1
        static let phase = 2
        static let passes = 3
        static let strength = 4
    }

    private struct Falls {
        let top: Float
        let length: Float
        let tail: Float
        let step: Float
        let head: Float
        let headWidth: Float
        let rows: [Float]
    }

    private struct Sweep {
        let alongX: Float
        let alongY: Float
        let offset: Float
        let width: Float
        let start: Float
        let end: Float
        let cycles: Float
        let delay: Float
        let travel: Float
    }

    private enum Source {
        /// `gains` says how strongly each pixel takes the light, or holds one value when they all take it the same.
        case curve(levels: [Float], gains: [Float])
        case points(radius: Float, sharpness: Float, rows: [Float])
        case columns(Falls, gains: [Float])
        case sweep(Sweep, gains: [Float])
        /// `rows` holds each band's first row and the one after its last, and `on` the frames it's on for, as pairs
        /// of the first frame and the one after the last.
        case bands(rows: [Range<Int>], on: [[Int]], gains: [Float])
    }

    private let light: LivingPosterManifest.Light
    private let subdivisions: Int
    /// The still of each source that has one, until `open` has read them.
    private var stills: [CGImage?]
    /// Made by `open`: reading the stills pixel by pixel is work for the decoder's queue, not for the thread that
    /// asks for the animation.
    private var sources = [Source]()
    private var width = 1
    private var height = 1
    /// The mask with no light at all, which is what most lights are for most of their loop: made once.
    private var darkFrame: CGImage?

    /// `stills` holds the still of each source that has one.
    init(light: LivingPosterManifest.Light, stills: [CGImage?], subdivisions: Int = 1) {
        self.light = light
        self.stills = stills
        self.subdivisions = max(subdivisions, 1)
    }

    func open() -> [CFTimeInterval] {
        if sources.isEmpty {
            guard let made = makeSources() else { return [] }
            sources = made
            // Frames only read the gains kept from each still: the images go back to the cache that holds them.
            stills = []
        }
        let frameCount = light.frameCount * subdivisions
        return Array(repeating: light.loopDuration / Double(frameCount), count: frameCount)
    }

    func frame(at index: Int) -> CGImage? {
        let count = width * height
        var levels = [Float](repeating: 0, count: count)
        // How much of the loop has gone by.
        let progress = Float(index) / Float(max(light.frameCount * subdivisions, 1))
        // The frame the bundle counts, and how far the one being made is towards the next.
        let frame = index / subdivisions
        let part = Float(index % subdivisions) / Float(subdivisions)
        var isLit = false
        for source in sources {
            switch source {
            case .curve(let curve, let gains):
                guard frame < curve.count else { continue }
                // The loop's last frame is followed by its first.
                let next = curve[(frame + 1) % curve.count]
                let level = curve[frame] + (next - curve[frame]) * part
                guard level != 0 else { continue }
                add(gains, times: level, to: &levels)
            case .points(let radius, let sharpness, let rows):
                var shape = [Float](repeating: 0, count: count)
                drawPoints(rows, radius: radius, sharpness: sharpness, progress: progress, into: &shape)
                add(shape, times: 1, to: &levels)
            case .columns(let falls, let gains):
                var shape = [Float](repeating: 0, count: count)
                drawColumns(falls, progress: progress, into: &shape)
                add(shape, under: gains, to: &levels)
            case .sweep(let sweep, let gains):
                var shape = [Float](repeating: 0, count: count)
                guard drawSweep(sweep, progress: progress, into: &shape) else { continue }
                add(shape, under: gains, to: &levels)
            case .bands(let rows, let on, let gains):
                var shape = [Float](repeating: 0, count: count)
                guard drawBands(rows, on: on, frame: frame, into: &shape) else { continue }
                add(shape, under: gains, to: &levels)
            }
            isLit = true
        }

        guard isLit else {
            darkFrame = darkFrame ?? image(of: levels)
            return darkFrame
        }
        return image(of: levels)
    }

    /// The mask that shows `levels`, each kept between none and all: white at the mask's alpha, premultiplied, so the
    /// four bytes of a pixel are the same.
    private func image(of levels: [Float]) -> CGImage? {
        let count = vDSP_Length(levels.count)
        var scale: Float = 255
        var none: Float = 0
        var all: Float = 255
        var scaled = [Float](repeating: 0, count: levels.count)
        var alpha = [UInt8](repeating: 0, count: levels.count)
        vDSP_vsmul(levels, 1, &scale, &scaled, 1, count)
        scaled.withUnsafeMutableBufferPointer { scaled in
            guard let scaled = scaled.baseAddress else { return }
            vDSP_vclip(scaled, 1, &none, &all, scaled, 1, count)
        }
        vDSP_vfixru8(scaled, 1, &alpha, 1, count)

        let bytesPerRow = width * Constant.bytesPerPixel
        guard let memory = malloc(height * bytesPerRow) else { return nil }
        let error = alpha.withUnsafeMutableBytes { bytes -> vImage_Error in
            let plane = vImage_Buffer(data: bytes.baseAddress, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width)
            var pixels = vImage_Buffer(data: memory, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: bytesPerRow)
            return withUnsafePointer(to: plane) { vImageConvert_Planar8toARGB8888($0, $0, $0, $0, &pixels, vImage_Flags(kvImageNoFlags)) }
        }
        guard error == kvImageNoError else {
            free(memory)
            return nil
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

    /// `values`, one for each pixel or one for all of them, times `factor`, added to `levels`.
    private func add(_ values: [Float], times factor: Float, to levels: inout [Float]) {
        let count = vDSP_Length(levels.count)
        levels.withUnsafeMutableBufferPointer { levels in
            guard let levels = levels.baseAddress else { return }
            if values.count == Int(count) {
                var factor = factor
                vDSP_vsma(values, 1, &factor, levels, 1, levels, 1, count)
            } else if let value = values.first {
                var sum = factor * value
                vDSP_vsadd(levels, 1, &sum, levels, 1, count)
            }
        }
    }

    /// `shape` times each pixel's gain, or times the one gain they all have, added to `levels`.
    private func add(_ shape: [Float], under gains: [Float], to levels: inout [Float]) {
        if gains.count == levels.count, shape.count == levels.count {
            let count = vDSP_Length(levels.count)
            levels.withUnsafeMutableBufferPointer { levels in
                guard let levels = levels.baseAddress else { return }
                vDSP_vma(shape, 1, gains, 1, levels, 1, levels, 1, count)
            }
        } else if let gain = gains.first {
            add(shape, times: gain, to: &levels)
        }
    }

    /// The bands that are on at `frame`, each over its rows, from side to side. False when none is.
    private func drawBands(_ rows: [Range<Int>], on: [[Int]], frame: Int, into shape: inout [Float]) -> Bool {
        var isOn = false
        for (band, stretches) in zip(rows, on) {
            guard stride(from: 0, to: stretches.count - 1, by: 2).contains(where: { stretches[$0] <= frame && frame < stretches[$0 + 1] }) else {
                continue
            }
            isOn = true
            let pixels = (band.lowerBound * width)..<min(band.upperBound * width, shape.count)
            guard pixels.isEmpty == false else { continue }
            var lit: Float = 1
            shape.withUnsafeMutableBufferPointer { shape in
                guard let shape = shape.baseAddress else { return }
                vDSP_vfill(&lit, shape + pixels.lowerBound, 1, vDSP_Length(pixels.count))
            }
        }
        return isOn
    }

    /// A band across the mask, soft on both sides, where its sweep has it now: it eases from its start to its end
    /// while it moves, and is nowhere while it rests, which false says.
    private func drawSweep(_ sweep: Sweep, progress: Float, into shape: inout [Float]) -> Bool {
        let turn = sweep.cycles * progress - sweep.delay
        let moved = turn - turn.rounded(.down)
        guard moved < sweep.travel else { return false }
        let eased = (moved / sweep.travel) * (moved / sweep.travel) * (3 - 2 * moved / sweep.travel)
        let middle = sweep.start + eased * (sweep.end - sweep.start)
        let reach = Constant.bandReach
        let width = width
        let height = height
        shape.withUnsafeMutableBufferPointer { shape in
            guard var pixel = shape.baseAddress else { return }
            var line = 0
            while line < height {
                let down = sweep.alongY * (Float(line) + 0.5) / Float(height) + sweep.offset - middle
                var column = 0
                while column < width {
                    let away = (sweep.alongX * (Float(column) + 0.5) / Float(width) + down) / sweep.width
                    if away < reach, away > -reach {
                        pixel.pointee = exp(-away * away)
                    }
                    pixel += 1
                    column += 1
                }
                line += 1
            }
        }
        return true
    }

    /// Each point as a disc, as bright as its rhythm has it now: it rises from where it starts in its cycle to full
    /// and falls back, the more sharply the higher `sharpness`. Where discs overlap a pixel goes by its nearest point,
    /// lit or not: the lit still holds every point's glint, and a bright point mustn't show its neighbour's.
    private func drawPoints(_ rows: [Float], radius: Float, sharpness: Float, progress: Float, into shape: inout [Float]) {
        let reach = radius * Float(width)
        var nearest = [Float](repeating: .infinity, count: shape.count)
        var row = 0
        while row + LivingPosterManifest.Light.pointRowLength <= rows.count {
            defer { row += LivingPosterManifest.Light.pointRowLength }
            let phase = rows[row + PointColumn.phase]
            let rest = pow(0.5 * (1 - cos(phase)), sharpness)
            let lit = pow(0.5 * (1 - cos(rows[row + PointColumn.cycles] * 2 * Float.pi * progress + phase)), sharpness)
            var level = rest < 1 ? (lit - rest) / (1 - rest) : 0
            if level.isFinite == false || level <= Constant.faintestPoint {
                level = 0
            }
            // A pixel's centre is half a pixel into it.
            let x = rows[row + PointColumn.x] * Float(width) - 0.5
            let y = rows[row + PointColumn.y] * Float(height) - 0.5
            guard x.isFinite, y.isFinite, reach.isFinite, abs(x) < 1e6, abs(y) < 1e6, reach < 1e6 else { continue }
            let left = max(0, Int((x - reach).rounded(.down)))
            let right = min(width - 1, Int((x + reach).rounded(.up)))
            let top = max(0, Int((y - reach).rounded(.down)))
            let bottom = min(height - 1, Int((y + reach).rounded(.up)))
            guard left <= right, top <= bottom else { continue }
            let width = width
            nearest.withUnsafeMutableBufferPointer { nearest in
                shape.withUnsafeMutableBufferPointer { shape in
                    guard let nearest = nearest.baseAddress, let shape = shape.baseAddress else { return }
                    var line = top
                    while line <= bottom {
                        var pixel = line * width + left
                        var column = left
                        while column <= right {
                            let away = ((Float(column) - x) * (Float(column) - x) + (Float(line) - y) * (Float(line) - y)).squareRoot()
                            if away < nearest[pixel] {
                                nearest[pixel] = away
                                let inside = reach + 0.5 - away
                                let cover: Float = inside <= 0 ? 0 : inside
                                shape[pixel] = level * (cover > 1 ? 1 : cover)
                            }
                            pixel += 1
                            column += 1
                        }
                        line += 1
                    }
                }
            }
        }
    }

    /// Each column with the light its head has left behind it: the head falls from the top to past the bottom, in
    /// jumps when the bundle says so, as many times a loop as the column has passes, and the light dies away along
    /// the tail. Where columns overlap the brightest shows.
    private func drawColumns(_ falls: Falls, progress: Float, into shape: inout [Float]) {
        let reach = falls.length - falls.tail
        var profile = [Float]()
        var row = 0
        while row + LivingPosterManifest.Light.columnRowLength <= falls.rows.count {
            defer { row += LivingPosterManifest.Light.columnRowLength }
            let centre = falls.rows[row + FallColumn.x] * Float(width) - 0.5
            let halfWidth = falls.rows[row + FallColumn.halfWidth] * Float(width)
            let strength = falls.rows[row + FallColumn.strength]
            guard centre.isFinite, halfWidth.isFinite, halfWidth > 0, abs(centre) < 1e6, halfWidth < 1e6 else { continue }
            let left = max(0, Int((centre - halfWidth).rounded(.up)))
            let right = min(width - 1, Int((centre + halfWidth).rounded(.down)))
            guard left <= right else { continue }
            profile.removeAll(keepingCapacity: true)
            var column = left
            while column <= right {
                let across = (Float(column) - centre) / (halfWidth / 2)
                profile.append(exp(-across * across * across * across))
                column += 1
            }

            let turn = falls.rows[row + FallColumn.phase] + falls.rows[row + FallColumn.passes] * progress
            var head = (turn - turn.rounded(.down)) * falls.length
            if falls.step > 0 {
                head = (head / falls.step).rounded(.down) * falls.step
            }
            let width = width
            let height = height
            let faintestLevel = Constant.faintestLevel
            let tailDecay = Constant.tailDecay
            profile.withUnsafeBufferPointer { profile in
                shape.withUnsafeMutableBufferPointer { shape in
                    guard let profile = profile.baseAddress, let shape = shape.baseAddress else { return }
                    var line = 0
                    while line < height {
                        defer { line += 1 }
                        let down = (Float(line) + 0.5) / Float(height) - falls.top
                        guard down >= 0, down < reach else { continue }
                        var behind = (head - down).truncatingRemainder(dividingBy: falls.length)
                        if behind < 0 {
                            behind += falls.length
                        }
                        let tail = behind < falls.tail ? exp(-tailDecay * behind / falls.tail) : 0
                        let level = strength * (tail + falls.head * exp(-(behind / falls.headWidth) * (behind / falls.headWidth)))
                        guard level > faintestLevel else { continue }
                        var pixel = line * width + left
                        var column = left
                        while column <= right {
                            let value = level * profile[column - left]
                            if value > shape[pixel] {
                                shape[pixel] = value
                            }
                            pixel += 1
                            column += 1
                        }
                    }
                }
            }
        }
    }

    /// Every source ready to draw, at the size of the mask: the size of the stills, which must all be the same, or
    /// the size the bundle gives when it has none. Nil when a still is missing or isn't the size of the others, or
    /// when a source with a shape has no mask of a size to draw it on: the light can't be made then.
    private func makeSources() -> [Source]? {
        var size: (width: Int, height: Int)?
        var hasShape = false
        var made = [Source]()
        // A band's rows wait for the mask's size, which a later source's still may say.
        var bandModels = [(index: Int, model: LivingPosterManifest.Light.Source)]()
        for (index, model) in light.sources.enumerated() {
            switch model.kind {
            case LivingPosterManifest.Light.pointsKind:
                hasShape = true
                made.append(.points(radius: Float(model.radius ?? 0), sharpness: Float(model.sharpness ?? 1),
                                    rows: (model.points ?? []).flatMap { $0.map { Float($0) } }))
            case LivingPosterManifest.Light.columnsKind:
                guard let gains = gains(of: model, at: index, size: &size) else { return nil }
                hasShape = true
                let falls = Falls(top: Float(model.top ?? 0), length: Float(model.length ?? 1), tail: Float(model.tail ?? 1), step: Float(model.step ?? 0),
                                  head: Float(model.head ?? 0), headWidth: Float(model.headWidth ?? 1),
                                  rows: (model.columns ?? []).flatMap { $0.map { Float($0) } })
                made.append(.columns(falls, gains: gains))
            case LivingPosterManifest.Light.sweepKind:
                guard let gains = gains(of: model, at: index, size: &size) else { return nil }
                hasShape = true
                let sweep = Sweep(alongX: Float(model.axis?.first ?? 0), alongY: Float(model.axis?.last ?? 0), offset: Float(model.offset ?? 0),
                                  width: Float(model.width ?? 1), start: Float(model.sweepStart ?? 0), end: Float(model.sweepEnd ?? 0),
                                  cycles: Float(model.cycles ?? 0), delay: Float(model.start ?? 0), travel: Float(model.travel ?? 1))
                made.append(.sweep(sweep, gains: gains))
            case LivingPosterManifest.Light.bandsKind:
                guard let gains = gains(of: model, at: index, size: &size) else { return nil }
                hasShape = true
                bandModels.append((made.count, model))
                made.append(.bands(rows: [], on: model.on ?? [], gains: gains))
            default:
                guard let gains = gains(of: model, at: index, size: &size) else { return nil }
                made.append(.curve(levels: (model.curve ?? []).map { Float($0) }, gains: gains))
            }
        }
        if size == nil, let given = light.size, given.count == 2, given[0] >= 1, given[1] >= 1,
           given[0] <= Constant.maximumPixelCount, given[1] <= Constant.maximumPixelCount, given[0] * given[1] <= Constant.maximumPixelCount {
            size = (given[0], given[1])
        }
        // A curve with one gain for every pixel is the same on a mask of one: a shape on it would be a smear.
        guard hasShape == false || size != nil else { return nil }
        width = size?.width ?? 1
        height = size?.height ?? 1
        for (index, model) in bandModels {
            guard case .bands(_, let on, let gains) = made[index] else { continue }
            // A row is in a band when its middle is.
            let rows = (model.bands ?? []).map { band -> Range<Int> in
                let first = min(max(Int((band[0] * Double(height) - 0.5).rounded(.up)), 0), height)
                let end = min(max(Int((band[1] * Double(height) - 0.5).rounded(.up)), first), height)
                return first..<end
            }
            made[index] = .bands(rows: rows, on: on, gains: gains)
        }
        return made
    }

    /// How strongly each pixel takes a source's light: read from its still, whose size becomes the mask's, or the one
    /// gain they all have when it has none. Nil when the source says no gain, or when its still is missing or isn't
    /// the size of the others.
    private func gains(of model: LivingPosterManifest.Light.Source, at index: Int, size: inout (width: Int, height: Int)?) -> [Float]? {
        guard let gain = model.gain, gain.count == 2 else { return nil }
        guard model.gainURL != nil else { return [Float(gain[1])] }
        guard index < stills.count, let still = stills[index], still.width * still.height <= Constant.maximumPixelCount,
              size == nil || size?.width == still.width && size?.height == still.height,
              let alpha = LivingPosterLightSource.alpha(of: still) else { return nil }
        size = (still.width, still.height)
        // Between logarithms, where the smallest gain a manifest may hold still has a place.
        let lowest = log(gain[0])
        let highest = log(gain[1])
        let table = (0...255).map { step -> Float in
            step == 0 ? 0 : Float(exp(lowest + (highest - lowest) * Double(step - 1) / Constant.gainSteps))
        }
        return alpha.map { table[Int($0)] }
    }

    private static func alpha(of image: CGImage) -> [UInt8]? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * Constant.bytesPerPixel,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setBlendMode(.copy)
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data else { return nil }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        return (0..<width * height).map { bytes[$0 * Constant.bytesPerPixel + 3] }
    }
}
