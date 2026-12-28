import CoreGraphics
import Foundation

enum SceneKind: String, Codable, CaseIterable, Sendable {
    case general, portrait, group, pet, food, landscape, building, sunset, snow, night, document

    var title: String {
        switch self {
        case .general: return "Everyday"
        case .portrait: return "Portrait"
        case .group: return "Group"
        case .pet: return "Pet"
        case .food: return "Food"
        case .landscape: return "Landscape"
        case .building: return "Architecture"
        case .sunset: return "Sunset"
        case .snow: return "Snow"
        case .night: return "Night"
        case .document: return "Document"
        }
    }

    /// Scenes where the view itself is the subject, so nobody should be told to step closer.
    var isWideView: Bool { self == .landscape || self == .building || self == .sunset || self == .snow }

    private static let words: [(SceneKind, Set<String>)] = [
        (.sunset, ["sunset", "sunrise"]),
        (.snow, ["snow", "ski", "skiing", "glacier", "snowboarding"]),
        (.food, ["food", "meal", "dessert", "drink", "coffee", "fruit", "plate", "cake", "pizza",
                 "salad", "bread", "vegetable", "sushi", "tableware", "tea"]),
        (.document, ["document", "receipt", "handwriting", "printed", "book", "whiteboard"]),
        (.building, ["building", "skyline", "cityscape", "architecture", "tower", "bridge", "castle",
                     "church", "monument", "skyscraper", "temple", "pagoda"]),
        (.landscape, ["landscape", "mountain", "beach", "ocean", "sea", "lake", "forest", "field",
                      "desert", "cliff", "waterfall", "shore", "hill", "valley", "river", "canyon", "coast"])
    ]

    /// Combines what was detected with the classifier's labels and the measured light.
    static func classify(
        labels: [String: Float], faces: [CGRect], people: Int, animals: Int, ev100: Double?
    ) -> SceneKind {
        var scores: [SceneKind: Float] = [:]
        for (label, confidence) in labels where confidence > 0.25 {
            let parts = Set(label.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init))
            for (kind, vocabulary) in words where !parts.isDisjoint(with: vocabulary) {
                scores[kind] = max(scores[kind] ?? 0, confidence)
            }
        }
        let biggestFace = faces.map { Double($0.height) }.max() ?? 0
        let similarFaces = faces.filter { Double($0.height) >= biggestFace * 0.45 }.count
        if biggestFace > 0.05 { return similarFaces >= 2 ? .group : .portrait }
        if let sunset = scores[.sunset], sunset > 0.4 { return .sunset }
        if let ev100, ev100 < 2.5 { return .night }
        if animals > 0 { return .pet }
        if people >= 2, scores[.landscape] == nil { return .group }
        if people == 1, (scores[.landscape] ?? 0) < 0.5, (scores[.building] ?? 0) < 0.5 { return .portrait }
        return scores.max { $0.value < $1.value }?.key ?? .general
    }
}

/// Everything measured in one camera frame. Rectangles are in the upright frame.
struct SceneReading: Sendable {
    var time: TimeInterval = 0
    var scene: SceneKind = .general
    var faces: [CGRect] = []
    var people: [CGRect] = []
    var animals: [CGRect] = []
    /// Where the eye goes first, most important first.
    var salient: [CGRect] = []
    /// Separate things in the frame, used to spot clutter near the edges.
    var objects: [CGRect] = []
    var grid = LumaGrid(columns: 24, rows: 32, uniform: 0.45)
    var clipped = 0.0
    var crushed = 0.0
    /// Degrees from the nearest level position. Positive means the phone leans clockwise.
    var roll = 0.0
    /// Degrees the camera points down (positive) or up (negative).
    var pitch = 0.0
    /// Light level. About 15 is full sun, 7 a bright room, below 3 is dark.
    var ev100: Double?
    /// How fast the phone itself is turning, in radians per second.
    var cameraMotion = 0.0
    /// How fast the subject crosses the frame, in frame widths per second.
    var subjectSpeed = 0.0
    /// The zoom shown to the user: 0.5 or 1 for the two lenses.
    var zoom = 1.0

    var isDark: Bool { (ev100 ?? 10) < 4 }
    /// The camera has run out of light when a dark scene still looks dark after full amplification.
    var isVeryDark: Bool { (ev100 ?? 10) < 1 || (isDark && grid.meanLuma < 0.12) }
    var subjectIsMoving: Bool { subjectSpeed > 0.45 && cameraMotion < 0.9 }
}

/// What the picture is about.
struct Subject: Equatable, Sendable {
    enum Kind: Sendable { case face, group, person, animal, object }
    var kind: Kind
    var rect: CGRect
    /// The point that should be sharp and well placed: the eyes for people, the center otherwise.
    var focus: CGPoint
    /// Height of the largest face as a share of the frame.
    var faceHeight = 0.0

    var isHuman: Bool { kind == .face || kind == .group || kind == .person }

    static func eyes(of face: CGRect) -> CGPoint {
        CGPoint(x: face.midX, y: face.minY + face.height * 0.38)
    }

    static func find(in reading: SceneReading) -> Subject? {
        let faces = reading.faces.sorted { $0.area > $1.area }
        if let main = faces.first {
            let together = faces.filter { $0.height >= main.height * 0.45 }
            if together.count >= 2 {
                let bodies = reading.people.filter { body in together.contains { $0.overlap(with: body) > 0.5 } }
                let faceBox = CGRect.enclosing(together)
                let eyeLine = together.map { Subject.eyes(of: $0).y }
                let focus = CGPoint(
                    x: faceBox.midX,
                    y: eyeLine.reduce(0, +) / CGFloat(eyeLine.count)
                )
                return Subject(kind: .group, rect: CGRect.enclosing(together + bodies), focus: focus,
                               faceHeight: main.height)
            }
            let body = reading.people.first { main.overlap(with: $0) > 0.5 }
            return Subject(kind: .face, rect: body.map { $0.union(main) } ?? main, focus: eyes(of: main),
                           faceHeight: main.height)
        }
        if let person = reading.people.max(by: { $0.area < $1.area }), person.area > 0.01 {
            let similar = reading.people.filter { $0.area > person.area * 0.4 }
            let box = CGRect.enclosing(similar)
            return Subject(kind: similar.count > 1 ? .group : .person, rect: box,
                           focus: CGPoint(x: box.midX, y: box.minY + box.height * 0.15))
        }
        if let animal = reading.animals.max(by: { $0.area < $1.area }) {
            return Subject(kind: .animal, rect: animal,
                           focus: CGPoint(x: animal.midX, y: animal.minY + animal.height * 0.3))
        }
        if let object = reading.salient.first, object.area > 0.006, object.area < 0.92 {
            return Subject(kind: .object, rect: object, focus: object.center)
        }
        return nil
    }
}
