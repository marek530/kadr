import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// Applies a recipe to a full-size picture. The input is never modified.
/// Everything before the grade happens in linear light, where exposure behaves like a real camera.
struct EditRenderer {
    static let tableSize = 48
    static let gradeSpace = CGColorSpace(name: CGColorSpace.displayP3)!

    /// `mask` is white on the subject, black elsewhere, and covers the same area as the image.
    func render(_ source: CIImage, recipe: EditRecipe, mask: CIImage?) -> CIImage {
        let extent = source.extent
        let longSide = max(extent.width, extent.height)
        var image = source

        if recipe.noiseReduction > 0 {
            let filter = CIFilter.noiseReduction()
            filter.inputImage = image.clampedToExtent()
            filter.noiseLevel = Float(recipe.noiseReduction)
            filter.sharpness = 0.35
            image = filter.outputImage?.cropped(to: extent) ?? image
        }

        image = exposed(image, recipe: recipe)
        image = tonesBalanced(image, recipe: recipe, longSide: longSide)
        if let mask { image = separated(image, recipe: recipe, mask: mask, longSide: longSide) }
        if recipe.skyEV < 0 { image = skyBalanced(image, recipe: recipe) }

        if recipe.clarity > 0 {
            let filter = CIFilter.unsharpMask()
            filter.inputImage = image.clampedToExtent()
            filter.radius = Float(longSide * 0.012)
            filter.intensity = Float(recipe.clarity)
            image = filter.outputImage?.cropped(to: extent) ?? image
        }

        image = graded(image, recipe: recipe)

        if recipe.sharpness > 0 {
            let filter = CIFilter.sharpenLuminance()
            filter.inputImage = image.clampedToExtent()
            filter.sharpness = Float(recipe.sharpness)
            filter.radius = 1.6
            image = filter.outputImage?.cropped(to: extent) ?? image
        }
        return image.cropped(to: extent)
    }

    // MARK: Steps

    private func exposed(_ image: CIImage, recipe: EditRecipe) -> CIImage {
        // Keep gray at the same brightness while its color is corrected.
        let neutral = ColorMath.luminance(recipe.gR, 1, recipe.gB)
        let gain = pow(2, recipe.ev) / neutral
        return scaled(image, red: recipe.gR * gain, green: gain, blue: recipe.gB * gain)
    }

    /// Opens shadows and holds back highlights by area, so local contrast survives.
    private func tonesBalanced(_ image: CIImage, recipe: EditRecipe, longSide: CGFloat) -> CIImage {
        guard recipe.shadowEV > 0.01 || recipe.highlightEV > 0.01 else { return image }
        let brightness = blurredBrightness(of: image, radius: longSide * 0.025)
        var result = image
        if recipe.shadowEV > 0.01 {
            // 1 in black areas, falling to 0 at middle gray.
            let shadows = ramp(brightness, slope: -2, offset: 1)
            result = blend(gained(image, stops: recipe.shadowEV), over: result, mask: shadows)
        }
        if recipe.highlightEV > 0.01 {
            // 0 up to just above middle gray, rising to 1 at white.
            let highlights = ramp(brightness, slope: 1 / 0.45, offset: -0.55 / 0.45)
            result = blend(gained(result, stops: -recipe.highlightEV), over: result, mask: highlights)
        }
        return result
    }

    private func separated(_ image: CIImage, recipe: EditRecipe, mask: CIImage, longSide: CGFloat) -> CIImage {
        var subject = image
        var background = image
        if recipe.subjectEV > 0.01 { subject = gained(subject, stops: recipe.subjectEV) }
        if recipe.backgroundEV < -0.01 { background = gained(background, stops: recipe.backgroundEV) }
        if recipe.backgroundSaturation < 0.999 {
            let filter = CIFilter.colorControls()
            filter.inputImage = background
            filter.saturation = Float(recipe.backgroundSaturation)
            filter.contrast = 1
            filter.brightness = 0
            background = filter.outputImage ?? background
        }
        if recipe.backgroundBlur > 0 {
            let filter = CIFilter.maskedVariableBlur()
            filter.inputImage = background.clampedToExtent()
            filter.mask = ramp(mask, slope: -1, offset: 1).clampedToExtent()
            filter.radius = Float(longSide * CGFloat(recipe.backgroundBlur))
            background = filter.outputImage?.cropped(to: image.extent) ?? background
        }
        return blend(subject, over: background, mask: mask)
    }

    /// Works like a graduated filter on a lens: strongest at the top, gone by the middle.
    private func skyBalanced(_ image: CIImage, recipe: EditRecipe) -> CIImage {
        let extent = image.extent
        let filter = CIFilter.smoothLinearGradient()
        filter.point0 = CGPoint(x: extent.midX, y: extent.minY + extent.height * 0.45)
        filter.point1 = CGPoint(x: extent.midX, y: extent.minY + extent.height * 0.85)
        filter.color0 = CIColor.black
        filter.color1 = CIColor.white
        guard let gradient = filter.outputImage?.cropped(to: extent) else { return image }
        return blend(gained(image, stops: recipe.skyEV), over: image, mask: gradient)
    }

    private func graded(_ image: CIImage, recipe: EditRecipe) -> CIImage {
        // Scale down so brightened highlights still fit in the table, which then rolls them off.
        let fit = 1 / recipe.headroom
        let filter = CIFilter.colorCubeWithColorSpace()
        filter.inputImage = scaled(image, red: fit, green: fit, blue: fit)
        filter.cubeDimension = Float(Self.tableSize)
        filter.cubeData = ColorGrade(recipe).table(size: Self.tableSize)
        filter.colorSpace = Self.gradeSpace
        return filter.outputImage ?? image
    }

    // MARK: Building blocks

    private func gained(_ image: CIImage, stops: Double) -> CIImage {
        let gain = pow(2, stops)
        return scaled(image, red: gain, green: gain, blue: gain)
    }

    private func scaled(_ image: CIImage, red: Double, green: Double, blue: Double) -> CIImage {
        let filter = CIFilter.colorMatrix()
        filter.inputImage = image
        filter.rVector = CIVector(x: CGFloat(red), y: 0, z: 0, w: 0)
        filter.gVector = CIVector(x: 0, y: CGFloat(green), z: 0, w: 0)
        filter.bVector = CIVector(x: 0, y: 0, z: CGFloat(blue), w: 0)
        filter.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        filter.biasVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        return filter.outputImage ?? image
    }

    /// Turns a gray image into a mask: value * slope + offset, held between 0 and 1.
    private func ramp(_ image: CIImage, slope: Double, offset: Double) -> CIImage {
        let filter = CIFilter.colorMatrix()
        filter.inputImage = image
        filter.rVector = CIVector(x: CGFloat(slope), y: 0, z: 0, w: 0)
        filter.gVector = CIVector(x: CGFloat(slope), y: 0, z: 0, w: 0)
        filter.bVector = CIVector(x: CGFloat(slope), y: 0, z: 0, w: 0)
        filter.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        filter.biasVector = CIVector(x: CGFloat(offset), y: CGFloat(offset), z: CGFloat(offset), w: 0)
        return clampedToUnit(filter.outputImage ?? image)
    }

    private func clampedToUnit(_ image: CIImage) -> CIImage {
        let filter = CIFilter.colorClamp()
        filter.inputImage = image
        filter.minComponents = CIVector(x: 0, y: 0, z: 0, w: 0)
        filter.maxComponents = CIVector(x: 1, y: 1, z: 1, w: 1)
        return filter.outputImage ?? image
    }

    private func blurredBrightness(of image: CIImage, radius: CGFloat) -> CIImage {
        let weights = CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0)
        let gray = CIFilter.colorMatrix()
        gray.inputImage = image
        gray.rVector = weights
        gray.gVector = weights
        gray.bVector = weights
        gray.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        gray.biasVector = CIVector(x: 0, y: 0, z: 0, w: 0)

        let encode = CIFilter.linearToSRGBToneCurve()
        encode.inputImage = clampedToUnit(gray.outputImage ?? image)

        let blur = CIFilter.gaussianBlur()
        blur.inputImage = (encode.outputImage ?? image).clampedToExtent()
        blur.radius = Float(radius)
        return (blur.outputImage ?? image).cropped(to: image.extent)
    }

    private func blend(_ top: CIImage, over bottom: CIImage, mask: CIImage) -> CIImage {
        let filter = CIFilter.blendWithMask()
        filter.inputImage = top
        filter.backgroundImage = bottom
        filter.maskImage = mask
        return filter.outputImage ?? bottom
    }
}
