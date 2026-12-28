import Foundation

/// Pure color math shared by the analysis, the edit planner and the grading table.
/// "Encoded" values are what a picture file stores. "Linear" values are proportional to light.
enum ColorMath {
    static func decode(_ v: Double) -> Double {
        let a = abs(v)
        let linear = a <= 0.04045 ? a / 12.92 : pow((a + 0.055) / 1.055, 2.4)
        return v < 0 ? -linear : linear
    }

    static func encode(_ v: Double) -> Double {
        let a = abs(v)
        let encoded = a <= 0.0031308 ? a * 12.92 : 1.055 * pow(a, 1 / 2.4) - 0.055
        return v < 0 ? -encoded : encoded
    }

    static func luminance(_ r: Double, _ g: Double, _ b: Double) -> Double {
        0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    /// S-shaped contrast that keeps black and white fixed.
    static func contrast(_ v: Double, _ amount: Double) -> Double {
        let x = min(max(v, 0), 1)
        return x + (x * x * (3 - 2 * x) - x) * amount * 2
    }

    /// Hue in degrees, 0..<360.
    static func hue(_ r: Double, _ g: Double, _ b: Double) -> Double {
        let high = max(r, g, b)
        let range = max(high - min(r, g, b), 1e-5)
        let sector: Double
        if high == r {
            let raw = (g - b) / range
            sector = raw < 0 ? raw + 6 : raw
        } else if high == g {
            sector = (b - r) / range + 2
        } else {
            sector = (r - g) / range + 4
        }
        return sector * 60
    }
}

/// Rolls bright values off smoothly toward white, so a brightened sky doesn't clip.
struct Shoulder {
    private static let knee = 0.8
    private let rate: Double

    /// `maximum` is the brightest encoded value that will be passed in.
    init(maximum: Double) {
        let range = (maximum - Self.knee) / (1 - Self.knee)
        guard range > 1.0001 else {
            rate = 0
            return
        }
        // Solve for the curve that leaves the knee without a kink and reaches exactly 1.
        var g = 0.999
        for _ in 0..<60 { g = 1 - exp(-g * range) }
        rate = g
    }

    func apply(_ v: Double) -> Double {
        guard rate > 0 else { return min(v, 1) }
        guard v >= Self.knee else { return v }
        let position = (v - Self.knee) / (1 - Self.knee)
        return Self.knee + (1 - Self.knee) * (1 - exp(-rate * position)) / rate
    }
}

/// The final color step: white and black points, contrast, and vibrance that goes easy on skin.
struct ColorGrade {
    private let headroom: Double
    private let black: Double
    private let white: Double
    private let contrast: Double
    private let vibrance: Double
    private let shoulder: Shoulder

    init(_ recipe: EditRecipe) {
        headroom = recipe.headroom
        black = recipe.black
        white = recipe.white
        contrast = recipe.contrast
        vibrance = recipe.vibrance
        shoulder = Shoulder(maximum: ColorMath.encode(recipe.headroom))
    }

    /// Takes encoded values that were scaled down by `headroom` in linear light.
    func apply(_ r: Double, _ g: Double, _ b: Double) -> (r: Double, g: Double, b: Double) {
        func level(_ v: Double) -> Double {
            let scaled = ColorMath.encode(ColorMath.decode(v) * headroom)
            return min(max((shoulder.apply(scaled) - black) / (white - black), 0), 1)
        }
        var red = level(r)
        var green = level(g)
        var blue = level(b)

        // Mix contrast on brightness (keeps hue) with contrast per channel (keeps punch).
        let before = ColorMath.luminance(red, green, blue)
        let ratio = before > 1e-4 ? ColorMath.contrast(before, contrast) / before : 1
        func contrasted(_ v: Double) -> Double {
            v * 0.55 * ratio + ColorMath.contrast(v, contrast) * 0.45
        }
        red = contrasted(red)
        green = contrasted(green)
        blue = contrasted(blue)

        let high = max(red, green, blue)
        let low = min(red, green, blue)
        let saturation = high > 1e-4 ? (high - low) / high : 0
        let distanceFromSkin = (ColorMath.hue(red, green, blue) - 26) / 18
        let skin = exp(-distanceFromSkin * distanceFromSkin)
        let amount = vibrance * pow(1 - saturation, 1.2) * (1 - 0.6 * skin) * min(saturation / 0.08, 1)
        let gray = ColorMath.luminance(red, green, blue)
        func vivid(_ v: Double) -> Double { min(max(gray + (v - gray) * (1 + amount), 0), 1) }
        return (vivid(red), vivid(green), vivid(blue))
    }

    /// A lookup table in the layout Core Image expects: RGBA floats with red changing fastest.
    func table(size: Int) -> Data {
        var values = [Float]()
        values.reserveCapacity(size * size * size * 4)
        let last = Double(size - 1)
        for blue in 0..<size {
            for green in 0..<size {
                for red in 0..<size {
                    let out = apply(Double(red) / last, Double(green) / last, Double(blue) / last)
                    values.append(Float(out.r))
                    values.append(Float(out.g))
                    values.append(Float(out.b))
                    values.append(1)
                }
            }
        }
        return values.withUnsafeBufferPointer { Data(buffer: $0) }
    }
}
