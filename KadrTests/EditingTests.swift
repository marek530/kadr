import CoreGraphics
import ImageIO
import UIKit
import UniformTypeIdentifiers
import Vision
import XCTest
@testable import Kadr

enum Samples {
    static func url(_ name: String, _ ext: String) throws -> URL {
        try XCTUnwrap(Bundle(for: EditingTests.self).url(forResource: name, withExtension: ext))
    }

    static func data(_ name: String) throws -> Data { try Data(contentsOf: url(name, "jpg")) }

    /// Decodes any image to 8-bit sRGB pixels.
    static func pixels(_ data: Data) throws -> (pixels: [UInt8], width: Int, height: Int) {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        pixels.withUnsafeMutableBytes { raw in
            let context = CGContext(
                data: raw.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
            context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return (pixels, image.width, image.height)
    }

    static func stats(_ data: Data) throws -> PhotoStats {
        let image = try pixels(data)
        return PhotoStats(pixels: image.pixels, width: image.width, height: image.height)
    }

    static func keepAsJPEG(_ data: Data, as name: String) throws {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        keep(try XCTUnwrap(UIImage(cgImage: image).jpegData(compressionQuality: 0.95)), as: name)
    }

    /// The simulator can write to the Mac's own disk, which is how the cloud build collects pictures.
    static func keep(_ data: Data, as name: String) {
        let folder = URL(fileURLWithPath: "/tmp/kadr-renders")
        try? data.write(to: folder.appendingPathComponent(name))
    }
}

final class EditingTests: XCTestCase {
    private struct Golden: Decodable {
        struct Plan: Decodable {
            let name: String
            let scene: SceneKind
            let stats: PhotoStats
            let recipe: [String: Double]
        }
        struct Grade: Decodable {
            let plan: Int
            let input: [Double]
            let output: [Double]
        }
        let plans: [Plan]
        let grades: [Grade]
    }

    private func loadGolden() throws -> Golden {
        try JSONDecoder().decode(Golden.self, from: Data(contentsOf: Samples.url("golden", "json")))
    }

    func testPlannerMatchesReference() throws {
        for plan in try loadGolden().plans {
            let recipe = EditPlanner().base(stats: plan.stats, scene: plan.scene)
            let actual = [
                "ev": recipe.ev, "shadowEV": recipe.shadowEV, "highlightEV": recipe.highlightEV,
                "black": recipe.black, "white": recipe.white, "contrast": recipe.contrast,
                "vibrance": recipe.vibrance, "gR": recipe.gR, "gB": recipe.gB,
                "clarity": recipe.clarity, "headroom": recipe.headroom
            ]
            XCTAssertEqual(Set(actual.keys), Set(plan.recipe.keys))
            for (key, value) in plan.recipe {
                XCTAssertEqual(actual[key] ?? .nan, value, accuracy: 1e-6, "\(plan.name) \(key)")
            }
        }
    }

    func testGradeMatchesReference() throws {
        let golden = try loadGolden()
        for (index, sample) in golden.grades.enumerated() {
            let plan = golden.plans[sample.plan]
            let recipe = EditPlanner().base(stats: plan.stats, scene: plan.scene)
            let out = ColorGrade(recipe).apply(sample.input[0], sample.input[1], sample.input[2])
            XCTAssertEqual(out.r, sample.output[0], accuracy: 1e-5, "sample \(index)")
            XCTAssertEqual(out.g, sample.output[1], accuracy: 1e-5, "sample \(index)")
            XCTAssertEqual(out.b, sample.output[2], accuracy: 1e-5, "sample \(index)")
        }
    }

    func testMeasurementsMatchReference() throws {
        for plan in try loadGolden().plans {
            let measured = try Samples.stats(Samples.data(plan.name))
            XCTAssertEqual(measured.p50, plan.stats.p50, accuracy: 0.02, plan.name)
            XCTAssertEqual(measured.p10, plan.stats.p10, accuracy: 0.02, plan.name)
            XCTAssertEqual(measured.p90, plan.stats.p90, accuracy: 0.02, plan.name)
            XCTAssertEqual(measured.sat, plan.stats.sat, accuracy: 0.03, plan.name)
        }
    }

    func testDifferentPhotosGetDifferentEdits() throws {
        let recipes = try loadGolden().plans.map { EditPlanner().base(stats: $0.stats, scene: $0.scene) }
        for i in recipes.indices {
            for j in recipes.indices where j > i { XCTAssertNotEqual(recipes[i], recipes[j]) }
        }
    }

    func testNeutralRecipeLeavesColorsAlone() {
        let grade = ColorGrade(EditRecipe())
        for value in stride(from: 0.0, through: 1, by: 0.05) {
            let out = grade.apply(value, value * 0.6, 1 - value)
            XCTAssertEqual(out.r, value, accuracy: 1e-9)
            XCTAssertEqual(out.g, value * 0.6, accuracy: 1e-9)
            XCTAssertEqual(out.b, 1 - value, accuracy: 1e-9)
        }
    }

    func testShoulderIsSmoothAndEndsAtWhite() {
        let shoulder = Shoulder(maximum: ColorMath.encode(2))
        XCTAssertEqual(shoulder.apply(ColorMath.encode(2)), 1, accuracy: 1e-3)
        var last = -1.0
        for value in stride(from: 0.0, through: ColorMath.encode(2), by: 0.01) {
            let out = shoulder.apply(value)
            XCTAssertGreaterThan(out, last)
            last = out
        }
    }

    /// Also records what the simulator's Vision models return. On some Macs they don't really work.
    func testSceneLabelsExist() throws {
        let request = VNClassifyImageRequest()
        let names = try request.supportedIdentifiers()
        Samples.keep(Data(names.sorted().joined(separator: "\n").utf8), as: "labels.txt")
        let unknown = SceneKind.labels.flatMap(\.1).filter { !names.contains($0) }
        XCTAssertEqual(unknown, [], "Scene labels must exist in Apple's classifier")
        for name in ["astronaut", "coffee", "china"] {
            let handler = VNImageRequestHandler(data: try Samples.data(name), options: [:])
            do {
                try handler.perform([request])
                let top = (request.results ?? []).sorted { $0.confidence > $1.confidence }.prefix(10)
                print("KADR labels \(name):", top.map { "\($0.identifier) \($0.confidence)" })
            } catch {
                print("KADR labels \(name) failed: \(error)")
            }
            let people = VNGeneratePersonSegmentationRequest()
            do {
                try handler.perform([people])
                print("KADR person mask \(name): \(people.results?.count ?? 0)")
            } catch {
                print("KADR person mask \(name) failed: \(error)")
            }
        }
    }

    /// Runs the whole engine on real photos: decode, analyze, edit, encode.
    func testEngineEditsRealPhotos() async throws {
        let engine = EditEngine()
        for name in ["astronaut", "cat", "coffee", "china", "china_under", "flower"] {
            let original = try Samples.data(name)
            let result = try await engine.enhance(original, style: .natural, sceneHint: nil, allowsBackgroundBlur: true)
            Samples.keep(original, as: "\(name)-1-original.jpg")
            try Samples.keepAsJPEG(result.data, as: "\(name)-2-natural.jpg")
            print("KADR \(name) scene=\(result.scene.rawValue) changes=\(result.recipe.changes) recipe=\(result.recipe)")

            let before = try Samples.pixels(original)
            let after = try Samples.pixels(result.data)
            XCTAssertEqual(before.width, after.width, name)
            XCTAssertEqual(before.height, after.height, name)
            XCTAssertNotEqual(before.pixels, after.pixels, name)

            let old = try Samples.stats(original)
            let new = try Samples.stats(result.data)
            XCTAssertLessThan(new.clipHigh, max(old.clipHigh, 0.02) + 0.05, "\(name) lost highlights")
            XCTAssertLessThan(new.crushed, max(old.crushed, 0.02) + 0.05, "\(name) lost shadows")
            XCTAssertLessThan(abs(new.sat - old.sat), 0.15, "\(name) colors look exaggerated")
        }
    }

    func testUnderexposedPhotoGetsBrighter() async throws {
        let original = try Samples.data("china_under")
        let result = try await EditEngine().enhance(original, style: .natural, sceneHint: nil, allowsBackgroundBlur: true)
        let change = try Samples.stats(result.data).p50 - Samples.stats(original).p50
        XCTAssertGreaterThan(change, 0.05)
    }

    func testStylesDiffer() async throws {
        let engine = EditEngine()
        let original = try Samples.data("china")
        var medians: [EditStyle: PhotoStats] = [:]
        for style in EditStyle.allCases {
            let result = try await engine.enhance(original, style: style, sceneHint: nil, allowsBackgroundBlur: true)
            try Samples.keepAsJPEG(result.data, as: "style-\(style.rawValue).jpg")
            medians[style] = try Samples.stats(result.data)
        }
        let natural = try XCTUnwrap(medians[.natural])
        XCTAssertGreaterThan(try XCTUnwrap(medians[.bright]).p50, natural.p50)
        XCTAssertGreaterThan(try XCTUnwrap(medians[.rich]).sat, natural.sat)
        let soft = try XCTUnwrap(medians[.soft])
        XCTAssertLessThan(soft.p90 - soft.p10, natural.p90 - natural.p10, "Soft means a smaller range of tones")
    }

    /// The camera stores portrait photos sideways with a rotation tag. The edit must come out upright.
    func testRotatedPhotoComesOutUpright() async throws {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(Samples.data("china") as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let tagged = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(tagged as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifISOSpeedRatings: [800]]
        ] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))

        let result = try await EditEngine().enhance(tagged as Data, style: .natural, sceneHint: nil, allowsBackgroundBlur: true)
        let after = try Samples.pixels(result.data)
        XCTAssertEqual(after.width, image.height)
        XCTAssertEqual(after.height, image.width)
        let properties = EditEngine.properties(of: result.data)
        XCTAssertEqual((properties[kCGImagePropertyOrientation as String] as? Int) ?? 1, 1)
        XCTAssertEqual(EditEngine.iso(in: properties), 800, "Shooting details must survive")
        XCTAssertGreaterThan(result.recipe.noiseReduction, 0)
    }

    func testBrokenFileIsReported() async {
        do {
            _ = try await EditEngine().enhance(Data([1, 2, 3]), style: .natural, sceneHint: nil, allowsBackgroundBlur: true)
            XCTFail("Expected an error")
        } catch {
            XCTAssertTrue(error is EditError)
        }
    }

    func testUnclearMaskIsNotUsed() {
        let pixels = [UInt8](repeating: 128, count: 30 * 30 * 4)
        let vague = [UInt8](repeating: 120, count: 30 * 30)
        XCTAssertNil(RegionStats(pixels: pixels, mask: vague, width: 30, height: 30).subject)
        let clear = (0..<900).map { UInt8($0 % 30 < 10 ? 255 : 0) }
        XCTAssertNotNil(RegionStats(pixels: pixels, mask: clear, width: 30, height: 30).subject)
    }

    func testBacklitSubjectIsLiftedWithoutChasingATarget() {
        var regions = RegionStats()
        regions.subject = 0.2
        regions.background = 0.7
        regions.coverage = 0.3
        let lifted = EditPlanner().plan(stats: PhotoStats(), regions: regions, scene: .portrait, style: .natural, iso: 100, faceCount: 1)
        XCTAssertGreaterThan(lifted.subjectEV, 0.3)
        XCTAssertGreaterThan(lifted.backgroundBlur, 0)

        // A dark subject in an equally dark picture is left as it is.
        regions.background = 0.22
        let kept = EditPlanner().plan(stats: PhotoStats(), regions: regions, scene: .portrait, style: .natural, iso: 100, faceCount: 1)
        XCTAssertEqual(kept.subjectEV, 0)
    }
}
