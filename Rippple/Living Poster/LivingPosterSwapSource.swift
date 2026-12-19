//
//  LivingPosterSwapSource.swift
//  Rippple
//
//  Created by Kevin Cador on 27/11/2026.
//  Copyright © Trakt. All rights reserved.
//

import CoreGraphics
import Foundation

/// Draws a bundle's swap from its description: two pictures of the same size, one replaced by the other through a
/// glitch. A frame is a picture, or while a tear lasts the bands of both, each moved sideways, with the red and the
/// blue of the whole frame pulled apart. Any frame can be drawn without the ones before it, and a frame outside a
/// tear is a picture as it is.
final class LivingPosterSwapSource: LivingPosterFrameSource {
    private enum Constant {
        /// The bundle's pictures are a fraction of this; a picture with more pixels on a side isn't one of them.
        static let maximumSide = 2048
        static let bytesPerPixel = 4
    }

    /// The bytes of a pixel, in a picture's pixels.
    private enum Channel {
        static let red = 0
        static let green = 1
        static let blue = 2
        static let alpha = 3
    }

    /// A picture's pixels, red, green, blue and alpha, with the colour not multiplied by the alpha.
    private struct Picture {
        let image: CGImage
        let pixels: [UInt8]
    }

    private let swap: LivingPosterManifest.Swap
    /// The two pictures, A then B, until `open` has read them.
    private var pictures: [CGImage?]
    /// Made by `open`: reading the pictures pixel by pixel is work for the decoder's queue, not for the thread that
    /// asks for the animation.
    private var made = [Picture]()
    /// Each band's first row and the one after its last.
    private var rows = [Range<Int>]()
    private var width = 1
    private var height = 1
    /// The tear drawn last, which the frames after it show too while they're in the same state. Kept only while a
    /// tear lasts.
    private var drawnTear: (state: Int, image: CGImage)?

    /// `pictures` holds picture A, then picture B.
    init(swap: LivingPosterManifest.Swap, pictures: [CGImage?]) {
        self.swap = swap
        self.pictures = pictures
    }

    func open() -> [CFTimeInterval] {
        if made.isEmpty {
            guard pictures.count == 2, let first = pictures[0], let second = pictures[1],
                  first.width == second.width, first.height == second.height,
                  first.width >= 1, first.height >= 1, first.width <= Constant.maximumSide, first.height <= Constant.maximumSide,
                  let firstPixels = LivingPosterSwapSource.pixels(of: first), let secondPixels = LivingPosterSwapSource.pixels(of: second) else {
                return []
            }
            width = first.width
            height = first.height
            // A row is in a band when its middle is.
            rows = swap.bands.map { band -> Range<Int> in
                let top = min(max(Int((band[0] * Double(height) - 0.5).rounded(.up)), 0), height)
                let end = min(max(Int((band[1] * Double(height) - 0.5).rounded(.up)), top), height)
                return top..<end
            }
            made = [Picture(image: first, pixels: firstPixels), Picture(image: second, pixels: secondPixels)]
            // Frames only read the pixels kept from each picture: the images are kept to be shown as they are.
            pictures = []
        }
        return Array(repeating: swap.loopDuration / Double(swap.frameCount), count: swap.frameCount)
    }

    func frame(at index: Int) -> CGImage? {
        guard made.count == 2 else { return nil }
        if let tear = swap.tears.first(where: { $0[0] <= index && index < $0[1] }) {
            if let drawnTear = drawnTear, drawnTear.state == tear[2] {
                return drawnTear.image
            }
            let image = drawTear(swap.states[tear[2]])
            drawnTear = image.map { (tear[2], $0) }
            return image
        }
        drawnTear = nil
        let isB = stride(from: 0, to: swap.pictureBFrames.count - 1, by: 2).contains {
            swap.pictureBFrames[$0] <= index && index < swap.pictureBFrames[$0 + 1]
        }
        return made[isB ? 1 : 0].image
    }

    /// The bands of the pictures `state` takes them from, each moved sideways, then the frame's red and blue pulled
    /// apart. A band moved sideways leaves what it moved in from outside the picture transparent.
    private func drawTear(_ state: LivingPosterManifest.Swap.State) -> CGImage? {
        let bytesPerPixel = Constant.bytesPerPixel
        let bytesPerRow = width * bytesPerPixel
        // Counted with `while`, row by row and through pointers: a tear goes over every pixel of the picture, and
        // ranges and arrays cost several times more each time round in a build that isn't optimized.
        let moved = UnsafeMutablePointer<UInt8>.allocate(capacity: height * bytesPerRow)
        moved.initialize(repeating: 0, count: height * bytesPerRow)
        defer { moved.deallocate() }
        for (band, range) in rows.enumerated() {
            let offset = Int((state.shift[band] * Double(width) + 0.5).rounded(.down))
            let first = max(0, offset)
            let end = min(width, width + offset)
            guard first < end else { continue }
            made[state.b[band] == 1 ? 1 : 0].pixels.withUnsafeBufferPointer { source in
                guard let source = source.baseAddress else { return }
                var row = range.lowerBound
                while row < range.upperBound {
                    let start = row * bytesPerRow
                    (moved + start + first * bytesPerPixel).update(from: source + start + (first - offset) * bytesPerPixel,
                                                                   count: (end - first) * bytesPerPixel)
                    row += 1
                }
            }
        }

        guard let memory = malloc(height * bytesPerRow) else { return nil }
        let pixels = memory.assumingMemoryBound(to: UInt8.self)
        let split = Int((swap.split * Double(width) + 0.5).rounded(.down))
        let redOffset = Channel.red - split * bytesPerPixel
        let blueOffset = Channel.blue + split * bytesPerPixel
        var row = 0
        while row < height {
            let start = row * bytesPerRow
            var column = 0
            while column < width {
                let target = start + column * bytesPerPixel
                let alpha = Int(moved[target + Channel.alpha])
                let red = column - split >= 0 && column - split < width ? Int(moved[target + redOffset]) : 0
                let blue = column + split >= 0 && column + split < width ? Int(moved[target + blueOffset]) : 0
                let green = Int(moved[target + Channel.green])
                // Blue, green, red and alpha: the order of a pixel's bytes, with the colour multiplied by the alpha.
                pixels[target] = UInt8((blue * alpha + 127) / 255)
                pixels[target + 1] = UInt8((green * alpha + 127) / 255)
                pixels[target + 2] = UInt8((red * alpha + 127) / 255)
                pixels[target + 3] = UInt8(alpha)
                column += 1
            }
            row += 1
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

    /// The pixels of `image`, with the colour of a pixel that has no alpha at 0.
    private static func pixels(of image: CGImage) -> [UInt8]? {
        let width = image.width
        let height = image.height
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * Constant.bytesPerPixel,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setBlendMode(.copy)
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data else { return nil }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        var pixels = [UInt8](repeating: 0, count: width * height * Constant.bytesPerPixel)
        for pixel in 0..<width * height {
            let at = pixel * Constant.bytesPerPixel
            let alpha = Int(bytes[at + Channel.alpha])
            guard alpha > 0 else { continue }
            for channel in Channel.red...Channel.blue {
                pixels[at + channel] = UInt8(min((Int(bytes[at + channel]) * 255 + alpha / 2) / alpha, 255))
            }
            pixels[at + Channel.alpha] = UInt8(alpha)
        }
        return pixels
    }
}
