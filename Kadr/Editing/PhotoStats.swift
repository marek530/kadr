import Foundation

/// What a photo looks like in numbers. Brightness values are encoded, 0...1.
struct PhotoStats: Codable, Equatable, Sendable {
    var p02 = 0.02
    var p10 = 0.12
    var p50 = 0.46
    var p90 = 0.82
    var p98 = 0.95
    /// The same for each pixel's strongest channel. Saturated colors clip long before they look bright.
    var m98 = 0.95
    /// Share of pixels with a blown-out channel.
    var clipHigh = 0.0
    var crushed = 0.0
    /// Mean saturation.
    var sat = 0.3
    /// Share of pixels that are close to gray, and their red and blue relative to green in linear light.
    var neutralFraction = 0.0
    var nR = 1.0
    var nB = 1.0
    /// The same for the brightest tenth of the picture.
    var wR = 1.0
    var wB = 1.0
    var wSat = 1.0

    init() {}

    /// Measures 8-bit RGBA pixels.
    init(pixels: [UInt8], width: Int, height: Int) {
        self.init()
        let count = min(width * height, pixels.count / 4)
        guard count > 0 else { return }

        let linear = (0...255).map { ColorMath.decode(Double($0) / 255) }
        var brightness = [Double](repeating: 0, count: count)
        var histogram = [Int](repeating: 0, count: 2048)
        var channelHistogram = histogram
        var clipped = 0
        var black = 0
        var saturationSum = 0.0
        var neutral = (count: 0, r: 0.0, g: 0.0, b: 0.0)

        for i in 0..<count {
            let r = Double(pixels[i * 4]) / 255
            let g = Double(pixels[i * 4 + 1]) / 255
            let b = Double(pixels[i * 4 + 2]) / 255
            let y = ColorMath.luminance(r, g, b)
            brightness[i] = y
            histogram[min(Int(y * 2048), 2047)] += 1
            let high = max(r, g, b)
            channelHistogram[min(Int(high * 2048), 2047)] += 1
            let saturation = high > 0.08 ? (high - min(r, g, b)) / high : 0
            saturationSum += saturation
            if high >= 0.98 { clipped += 1 }
            if y <= 0.02 { black += 1 }
            if saturation < 0.22, y > 0.2, y < 0.92, !Self.couldBeSky(r, b, y) {
                neutral.count += 1
                neutral.r += linear[Int(pixels[i * 4])]
                neutral.g += linear[Int(pixels[i * 4 + 1])]
                neutral.b += linear[Int(pixels[i * 4 + 2])]
            }
        }

        func percentile(_ share: Double, in histogram: [Int]) -> Double {
            let wanted = share * Double(count)
            var seen = 0.0
            for (bin, amount) in histogram.enumerated() {
                seen += Double(amount)
                if seen >= wanted { return (Double(bin) + 0.5) / 2048 }
            }
            return 1
        }
        p02 = percentile(0.02, in: histogram)
        p10 = percentile(0.10, in: histogram)
        p50 = percentile(0.50, in: histogram)
        p90 = percentile(0.90, in: histogram)
        p98 = percentile(0.98, in: histogram)
        m98 = percentile(0.98, in: channelHistogram)
        clipHigh = Double(clipped) / Double(count)
        crushed = Double(black) / Double(count)
        sat = saturationSum / Double(count)
        neutralFraction = Double(neutral.count) / Double(count)
        if neutral.count > 50, neutral.g > 0 {
            nR = neutral.r / neutral.g
            nB = neutral.b / neutral.g
        }

        var bright = (count: 0, r: 0.0, g: 0.0, b: 0.0)
        for i in 0..<count where brightness[i] >= p90 {
            guard max(pixels[i * 4], pixels[i * 4 + 1], pixels[i * 4 + 2]) < 250,
                  !Self.couldBeSky(Double(pixels[i * 4]) / 255, Double(pixels[i * 4 + 2]) / 255, brightness[i])
            else { continue }
            bright.count += 1
            bright.r += linear[Int(pixels[i * 4])]
            bright.g += linear[Int(pixels[i * 4 + 1])]
            bright.b += linear[Int(pixels[i * 4 + 2])]
        }
        if bright.count > 50, bright.g > 0 {
            wR = bright.r / bright.g
            wB = bright.b / bright.g
            let high = max(bright.r, bright.g, bright.b)
            wSat = 1 - min(bright.r, bright.g, bright.b) / high
        } else {
            wSat = 0
        }
    }

    /// Pale blue in the brighter half is usually sky or haze. Calling it a color cast turns skies pink.
    private static func couldBeSky(_ red: Double, _ blue: Double, _ brightness: Double) -> Bool {
        blue > red * 1.04 && brightness > 0.5
    }
}

/// Measurements that need to know where the subject and the sky are.
struct RegionStats: Equatable, Sendable {
    /// Median brightness of the subject and of everything else. Nil without a trustworthy mask.
    var subject: Double?
    var background: Double?
    /// Share of the picture the subject covers.
    var coverage = 0.0
    /// Mean brightness of the top and bottom thirds.
    var top = 0.5
    var bottom = 0.5

    init() {}

    /// `mask` holds one 0...255 value per pixel, or is nil.
    init(pixels: [UInt8], mask: [UInt8]?, width: Int, height: Int) {
        self.init()
        let count = min(width * height, pixels.count / 4)
        guard count > 0, height >= 3 else { return }
        var topSum = 0.0
        var bottomSum = 0.0
        let third = height / 3
        var inside: [Double] = []
        var outside: [Double] = []
        var uncertain = 0

        for i in 0..<count {
            let y = ColorMath.luminance(
                Double(pixels[i * 4]) / 255, Double(pixels[i * 4 + 1]) / 255, Double(pixels[i * 4 + 2]) / 255
            )
            let row = i / width
            if row < third { topSum += y }
            if row >= height - third { bottomSum += y }
            if let mask, i < mask.count {
                if mask[i] > 200 {
                    inside.append(y)
                } else if mask[i] < 55 {
                    outside.append(y)
                } else {
                    uncertain += 1
                }
            }
        }
        top = topSum / Double(third * width)
        bottom = bottomSum / Double(third * width)
        guard mask != nil else { return }
        coverage = Double(inside.count) / Double(count)
        // A mask that is mostly gray, tiny or everywhere is a guess. Editing with it would show.
        let clean = Double(uncertain) / Double(count) < 0.14
        guard clean, coverage > 0.03, coverage < 0.8, !outside.isEmpty else { return }
        subject = Self.median(&inside)
        background = Self.median(&outside)
    }

    private static func median(_ values: inout [Double]) -> Double {
        values.sort()
        return values[values.count / 2]
    }
}
