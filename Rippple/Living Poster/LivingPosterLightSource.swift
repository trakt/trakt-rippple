//
//  LivingPosterLightSource.swift
//  Rippple
//
//  Created by Kevin Cador on 24/11/2026.
//  Copyright © Trakt. All rights reserved.
//

import CoreGraphics
import Foundation

/// Makes the mask of a bundle's light from its description: how bright each of its lights is at each moment of the
/// loop, and a still that says how strongly each pixel takes it. A frame is what the bundle's own mask animation holds
/// at that moment, so the app shows the same light without downloading it. Any frame can be made without the ones
/// before it.
final class LivingPosterLightSource: LivingPosterFrameSource {
    private enum Constant {
        /// The bundle's masks are a fraction of this; a still with more pixels isn't one of them.
        static let maximumPixelCount = 1 << 18
        static let bytesPerPixel = 4
        /// A still's alpha from 1 to 255 runs from the lowest gain to the highest in even ratios; 0 is no light.
        static let gainSteps: Double = 254
    }

    private struct Source {
        let curve: [Float]
        /// How strongly each pixel takes the light, or one value when they all take it the same.
        let gains: [Float]
    }

    private let light: LivingPosterManifest.Light
    /// The still of each light that has one, until `open` has read them.
    private var stills: [CGImage?]
    /// Made by `open`: reading the stills pixel by pixel is work for the decoder's queue, not for the thread that
    /// asks for the animation.
    private var sources = [Source]()
    private var width = 1
    private var height = 1

    /// `stills` holds the still of each light that has one.
    init(light: LivingPosterManifest.Light, stills: [CGImage?]) {
        self.light = light
        self.stills = stills
    }

    func open() -> [CFTimeInterval] {
        if sources.isEmpty {
            guard let made = makeSources() else { return [] }
            sources = made
            // Frames only read the gains kept from each still: the images go back to the cache that holds them.
            stills = []
        }
        return Array(repeating: light.loopDuration / Double(light.frameCount), count: light.frameCount)
    }

    func frame(at index: Int) -> CGImage? {
        let count = width * height
        var levels = [Float](repeating: 0, count: count)
        for source in sources where index < source.curve.count {
            let level = source.curve[index]
            guard level != 0 else { continue }
            if source.gains.count == count {
                source.gains.withUnsafeBufferPointer { gains in
                    for pixel in 0..<count {
                        levels[pixel] += level * gains[pixel]
                    }
                }
            } else if let gain = source.gains.first {
                for pixel in 0..<count {
                    levels[pixel] += level * gain
                }
            }
        }

        let bytesPerRow = width * Constant.bytesPerPixel
        guard let memory = malloc(height * bytesPerRow) else { return nil }
        // White at the mask's alpha, premultiplied: the four bytes of a pixel are the same.
        let pixels = memory.assumingMemoryBound(to: UInt32.self)
        for pixel in 0..<count {
            let alpha = UInt32((min(max(levels[pixel], 0), 1) * 255).rounded())
            pixels[pixel] = alpha &* 0x01010101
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

    /// The gains of every light, at the size of the stills, which must all be the same. Nil when a still is missing,
    /// or isn't the size of the others: the light can't be made then.
    private func makeSources() -> [Source]? {
        var size: (width: Int, height: Int)?
        var made = [Source]()
        for (index, model) in light.sources.enumerated() {
            let curve = model.curve.map { Float($0) }
            guard model.gainURL != nil else {
                made.append(Source(curve: curve, gains: [Float(model.gain[1])]))
                continue
            }
            guard index < stills.count, let still = stills[index], still.width * still.height <= Constant.maximumPixelCount,
                  size == nil || size?.width == still.width && size?.height == still.height,
                  let alpha = LivingPosterLightSource.alpha(of: still) else { return nil }
            size = (still.width, still.height)
            // Between logarithms, where the smallest gain a manifest may hold still has a place.
            let lowest = log(model.gain[0])
            let highest = log(model.gain[1])
            let table = (0...255).map { step -> Float in
                step == 0 ? 0 : Float(exp(lowest + (highest - lowest) * Double(step - 1) / Constant.gainSteps))
            }
            made.append(Source(curve: curve, gains: alpha.map { table[Int($0)] }))
        }
        width = size?.width ?? 1
        height = size?.height ?? 1
        return made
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
