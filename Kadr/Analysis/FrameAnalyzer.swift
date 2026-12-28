import CoreGraphics
import CoreVideo
import Foundation
import Vision

/// Runs Apple's on-device Vision models on camera frames. Nothing leaves the phone.
///
/// Quick detectors run on every analyzed frame. Slower ones take turns, so a single frame never
/// carries the whole cost. Use from one queue only.
final class FrameAnalyzer {
    private let faces = VNDetectFaceRectanglesRequest()
    private let people: VNDetectHumanRectanglesRequest = {
        let request = VNDetectHumanRectanglesRequest()
        request.upperBodyOnly = false
        return request
    }()
    private let animals = VNRecognizeAnimalsRequest()
    private let attention = VNGenerateAttentionBasedSaliencyImageRequest()
    private let objectness = VNGenerateObjectnessBasedSaliencyImageRequest()
    private let labels = VNClassifyImageRequest()

    private var frame = 0
    private var lastAnimals: [CGRect] = []
    private var lastSalient: [CGRect] = []
    private var lastObjects: [CGRect] = []
    private var lastLabels: [String: Float] = [:]
    private var lastOrientation = FrameOrientation.portrait

    /// Fills in everything that comes from the picture itself. Motion and exposure data are the caller's.
    func read(_ buffer: CVPixelBuffer, orientation: FrameOrientation, ev100: Double?) -> SceneReading {
        if orientation != lastOrientation {
            // Old rectangles belong to a frame that was turned differently.
            lastOrientation = orientation
            lastAnimals = []
            lastSalient = []
            lastObjects = []
        }

        let handler = VNImageRequestHandler(cvPixelBuffer: buffer, orientation: orientation.exif, options: [:])
        run([faces, people], with: handler)
        let faceBoxes = Self.boxes(faces.results, minimumConfidence: 0.5)
        let peopleBoxes = Self.boxes(people.results, minimumConfidence: 0.5)

        switch frame % 3 {
        case 0:
            run([attention], with: handler)
            if let salient = attention.results?.first?.salientObjects {
                lastSalient = Self.boxes(salient, minimumConfidence: 0.3)
            }
        case 1:
            run([objectness, animals], with: handler)
            if let objects = objectness.results?.first?.salientObjects {
                lastObjects = Self.boxes(objects, minimumConfidence: 0.3)
            }
            lastAnimals = Self.boxes(animals.results, minimumConfidence: 0.6)
        default:
            run([labels], with: handler)
            if let results = labels.results {
                lastLabels = Self.confident(results)
            }
        }
        frame += 1

        var reading = SceneReading()
        reading.faces = faceBoxes
        reading.people = peopleBoxes
        reading.animals = lastAnimals
        reading.salient = lastSalient
        reading.objects = lastObjects
        reading.ev100 = ev100
        reading.scene = SceneKind.classify(
            labels: lastLabels, faces: faceBoxes, people: peopleBoxes.count, animals: lastAnimals.count,
            ev100: ev100
        )
        if let measured = FrameLuma.measure(buffer) {
            reading.grid = measured.grid.upright(for: orientation)
            reading.clipped = measured.clipped
            reading.crushed = measured.crushed
        }
        return reading
    }

    /// One failing detector must not stop the others.
    private func run(_ requests: [VNRequest], with handler: VNImageRequestHandler) {
        for request in requests { try? handler.perform([request]) }
    }

    static func boxes(_ found: [VNDetectedObjectObservation]?, minimumConfidence: Float) -> [CGRect] {
        (found ?? [])
            .filter { $0.confidence >= minimumConfidence }
            .map { $0.boundingBox.flippedVertically }
    }

    static func confident(_ results: [VNClassificationObservation]) -> [String: Float] {
        var labels: [String: Float] = [:]
        for result in results where result.confidence > 0.2 { labels[result.identifier] = result.confidence }
        return labels
    }
}
