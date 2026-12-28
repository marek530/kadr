import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

enum EditError: LocalizedError {
    case unreadable
    case cannotWrite

    var errorDescription: String? {
        switch self {
        case .unreadable: return "This photo could not be read."
        case .cannotWrite: return "The enhanced photo could not be written."
        }
    }
}

struct EditResult: Sendable {
    /// The finished file: HEIC, or JPEG if the device can't write HEIC.
    let data: Data
    let fileExtension: String
    let recipe: EditRecipe
    let scene: SceneKind
}

/// Analyzes a finished photo and renders an enhanced copy. The original data is only ever read.
actor EditEngine {
    private let context = CIContext(options: [
        .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!,
        .cacheIntermediates: false
    ])

    func enhance(
        _ original: Data, style: EditStyle, sceneHint: SceneKind?, allowsBackgroundBlur: Bool
    ) throws -> EditResult {
        guard let loaded = CIImage(data: original, options: [.applyOrientationProperty: true]),
              !loaded.extent.isInfinite, loaded.extent.width >= 16, loaded.extent.height >= 16
        else { throw EditError.unreadable }
        let image = loaded.transformed(
            by: CGAffineTransform(translationX: -loaded.extent.minX, y: -loaded.extent.minY)
        )
        let properties = Self.properties(of: original)

        let understanding = try understand(image, sceneHint: sceneHint)
        let iso = Self.iso(in: properties)
        let recipe = EditPlanner(allowsBackgroundBlur: allowsBackgroundBlur).plan(
            stats: understanding.stats, regions: understanding.regions, scene: understanding.scene,
            style: style, iso: iso, faceCount: understanding.faceCount
        )
        // Only use the mask when the measurements say it is clean.
        let mask = understanding.regions.subject == nil ? nil : understanding.mask
        let edited = EditRenderer().render(image, recipe: recipe, mask: mask)
            .settingProperties(Self.uprightProperties(from: properties))

        let written = try write(edited)
        return EditResult(data: written.data, fileExtension: written.fileExtension, recipe: recipe,
                          scene: understanding.scene)
    }

    // MARK: Analysis

    private struct Understanding {
        var stats: PhotoStats
        var regions: RegionStats
        var scene: SceneKind
        var mask: CIImage?
        var faceCount: Int
    }

    private func understand(_ image: CIImage, sceneHint: SceneKind?) throws -> Understanding {
        let small = Self.resized(image, longSide: 1024)
        guard let preview = context.createCGImage(small, from: small.extent) else { throw EditError.unreadable }

        let faces = VNDetectFaceRectanglesRequest()
        let animals = VNRecognizeAnimalsRequest()
        let labels = VNClassifyImageRequest()
        let handler = VNImageRequestHandler(cgImage: preview, options: [:])
        for request in [faces, animals, labels] as [VNRequest] { try? handler.perform([request]) }

        let faceBoxes = FrameAnalyzer.boxes(faces.results, minimumConfidence: 0.5)
        let animalBoxes = FrameAnalyzer.boxes(animals.results, minimumConfidence: 0.6)
        let found = SceneKind.classify(
            labels: FrameAnalyzer.confident(labels.results ?? []), faces: faceBoxes, people: 0,
            animals: animalBoxes.count, ev100: nil
        )
        // The live view knew how dark it was. The finished photo hides that.
        let scene = sceneHint == .night && faceBoxes.isEmpty ? .night : found

        let maskSmall = subjectMask(with: handler, hasPeople: !faceBoxes.isEmpty)
        let fitted = maskSmall.map { Self.stretched($0, over: image.extent) }

        let tiny = Self.resized(image, longSide: 384)
        let width = Int(tiny.extent.width)
        let height = Int(tiny.extent.height)
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let pixels = bitmap(tiny, bounds: bounds, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        let maskPixels: [UInt8]? = maskSmall.map { small in
            let rgba = bitmap(Self.stretched(small, over: bounds), bounds: bounds, colorSpace: nil)
            return stride(from: 0, to: rgba.count, by: 4).map { rgba[$0] }
        }

        return Understanding(
            stats: PhotoStats(pixels: pixels, width: width, height: height),
            regions: RegionStats(pixels: pixels, mask: maskPixels, width: width, height: height),
            scene: scene,
            mask: fitted,
            faceCount: faceBoxes.count
        )
    }

    /// People get the dedicated person model. Everything else uses the general foreground model.
    private func subjectMask(with handler: VNImageRequestHandler, hasPeople: Bool) -> CIImage? {
        var buffer: CVPixelBuffer?
        if hasPeople {
            let request = VNGeneratePersonSegmentationRequest()
            request.qualityLevel = .accurate
            request.outputPixelFormat = kCVPixelFormatType_OneComponent8
            try? handler.perform([request])
            buffer = request.results?.first?.pixelBuffer
        } else {
            let request = VNGenerateForegroundInstanceMaskRequest()
            try? handler.perform([request])
            if let result = request.results?.first {
                buffer = try? result.generateScaledMaskForImage(forInstances: result.allInstances, from: handler)
            }
        }
        // A mask is data, not a picture, so color management must leave it alone.
        return buffer.map { CIImage(cvPixelBuffer: $0, options: [.colorSpace: NSNull()]) }.map(Self.grayscale)
    }

    /// Single-channel buffers arrive as red only. Copy red into every channel and make it opaque.
    private static func grayscale(_ image: CIImage) -> CIImage {
        let red = CIVector(x: 1, y: 0, z: 0, w: 0)
        return image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": red, "inputGVector": red, "inputBVector": red,
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1)
        ])
    }

    private func bitmap(_ image: CIImage, bounds: CGRect, colorSpace: CGColorSpace?) -> [UInt8] {
        let width = Int(bounds.width)
        var pixels = [UInt8](repeating: 0, count: width * Int(bounds.height) * 4)
        pixels.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            context.render(image, toBitmap: base, rowBytes: width * 4, bounds: bounds, format: .RGBA8,
                           colorSpace: colorSpace)
        }
        return pixels
    }

    // MARK: Geometry

    private static func resized(_ image: CIImage, longSide: CGFloat) -> CIImage {
        let scale = min(longSide / max(image.extent.width, image.extent.height), 1)
        guard scale < 1 else { return image }
        let width = (image.extent.width * scale).rounded(.down)
        let height = (image.extent.height * scale).rounded(.down)
        let filter = image.clampedToExtent().applyingFilter("CILanczosScaleTransform", parameters: [
            kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1.0
        ])
        return filter.cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
    }

    private static func stretched(_ mask: CIImage, over extent: CGRect) -> CIImage {
        let scaleX = extent.width / mask.extent.width
        let scaleY = extent.height / mask.extent.height
        let scaled = mask.clampedToExtent().transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
        // Feather by about one mask pixel, so the edge has no steps.
        let feather = max(scaleX, scaleY) * 0.8
        let soft = feather > 1
            ? scaled.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: feather])
            : scaled
        return soft.cropped(to: extent)
    }

    // MARK: Files

    private func write(_ image: CIImage) throws -> (data: Data, fileExtension: String) {
        let space = CGColorSpace(name: CGColorSpace.displayP3)!
        let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        if let data = context.heifRepresentation(of: image, format: .RGBA8, colorSpace: space,
                                                 options: [quality: 0.92]) {
            return (data, "heic")
        }
        if let data = context.jpegRepresentation(of: image, colorSpace: space, options: [quality: 0.94]) {
            return (data, "jpg")
        }
        throw EditError.cannotWrite
    }

    static func properties(of data: Data) -> [String: Any] {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
        else { return [:] }
        return properties
    }

    static func iso(in properties: [String: Any]) -> Double {
        let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any]
        let ratings = exif?[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber]
        return ratings?.first?.doubleValue ?? 100
    }

    /// Keeps date, lens and exposure details, but marks the picture upright because its pixels now are.
    private static func uprightProperties(from properties: [String: Any]) -> [String: Any] {
        var kept: [String: Any] = [:]
        for key in [kCGImagePropertyExifDictionary, kCGImagePropertyTIFFDictionary,
                    kCGImagePropertyExifAuxDictionary] {
            kept[key as String] = properties[key as String]
        }
        if var tiff = kept[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            tiff[kCGImagePropertyTIFFOrientation as String] = 1
            tiff[kCGImagePropertyTIFFSoftware as String] = "Kadr"
            kept[kCGImagePropertyTIFFDictionary as String] = tiff
        }
        kept[kCGImagePropertyOrientation as String] = 1
        return kept
    }
}
