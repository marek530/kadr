import Foundation

/// Different readings of the same photo. Redo moves to the next one.
enum EditStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case natural, bright, rich, soft

    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var next: EditStyle {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }
}

/// Every adjustment made to one photo. Neutral values leave the picture alone.
struct EditRecipe: Codable, Equatable, Sendable {
    /// Overall exposure in stops.
    var ev = 0.0
    var shadowEV = 0.0
    var highlightEV = 0.0
    var black = 0.0
    var white = 1.0
    var contrast = 0.0
    var vibrance = 0.0
    /// White balance gains for red and blue relative to green, in linear light.
    var gR = 1.0
    var gB = 1.0
    /// Local contrast.
    var clarity = 0.0
    /// Linear range kept above white while grading.
    var headroom = 1.0

    var subjectEV = 0.0
    var backgroundEV = 0.0
    var backgroundSaturation = 1.0
    /// Background blur radius as a share of the picture's longer side.
    var backgroundBlur = 0.0
    var skyEV = 0.0
    var noiseReduction = 0.0
    var sharpness = 0.0
}

/// Decides how to edit a photo from its measurements. No fixed filter is involved:
/// a photo that needs nothing gets almost nothing.
struct EditPlanner: Sendable {
    var allowsBackgroundBlur = true

    func plan(
        stats: PhotoStats, regions: RegionStats, scene: SceneKind, style: EditStyle, iso: Double,
        faceCount: Int
    ) -> EditRecipe {
        var recipe = base(stats: stats, scene: scene)
        local(&recipe, regions: regions, scene: scene, faceCount: faceCount)
        detail(&recipe, scene: scene, iso: iso)
        apply(style, to: &recipe)
        return recipe
    }

    // MARK: Whole picture

    func base(stats s: PhotoStats, scene: SceneKind) -> EditRecipe {
        var r = EditRecipe()

        let target: Double
        switch scene {
        case .portrait, .group: target = 0.47
        case .night: target = 0.27
        case .sunset: target = 0.36
        case .snow, .document: target = 0.60
        case .food: target = 0.52
        default: target = 0.46
        }
        var ev = (0.55 * log2(ColorMath.decode(target) / max(ColorMath.decode(s.p50), 1e-3))).clamped(-0.5, 1.0)
        if ev > 0 {
            // Bright areas already present mean the dark median is intentional.
            ev *= 1 - ((s.clipHigh - 0.01) / 0.12).clamped(0, 0.7)
            ev *= 1 - ((s.p90 - 0.55) / 0.35).clamped(0, 0.8)
            // Leave room for the strongest color, such as the red in a flower.
            let room = log2(ColorMath.decode(0.97) / max(ColorMath.decode(s.m98), 1e-3))
            ev = min(ev, max(0, room) + 0.2)
        } else {
            // Don't darken a picture that already has deep shadows.
            ev *= ((s.p10 - 0.05) / 0.3).clamped(0.3, 1)
        }
        r.ev = ev

        let gain = pow(2, ev)
        func exposed(_ v: Double) -> Double { ColorMath.encode(ColorMath.decode(v) * gain) }
        let p02 = exposed(s.p02)
        let p10 = exposed(s.p10)
        let p90 = exposed(s.p90)
        let p98 = exposed(s.p98)

        let keepsDarkness = scene == .night || scene == .sunset
        r.shadowEV = ((0.20 - p10) / 0.20).clamped(0, 1) * 0.8 * (keepsDarkness ? 0.45 : 1)
        r.highlightEV = ((p98 - 0.88) / 0.14).clamped(0, 1) * 0.45 + (s.clipHigh * 4).clamped(0, 0.3)
        // A picture whose darkest tones are gray is hazy, so its black point may move further.
        r.black = (p02 * 0.7).clamped(0, 0.07 + (p02 - 0.15).clamped(0, 0.25) * 0.7)
        r.white = 1 - ((1 - max(p98, exposed(s.m98))) * 0.55).clamped(0, 0.10)
        let range = (p90 - p10) / (r.white - r.black)
        r.contrast = ((0.66 - range) * 0.75).clamped(0.02, 0.34)

        var vibrance = ((0.36 - s.sat) / 0.36).clamped(0, 1) * 0.34 + 0.06
        switch scene {
        case .landscape: vibrance += 0.08
        case .food: vibrance += 0.06
        case .sunset: vibrance += 0.05
        case .portrait, .group, .night: vibrance -= 0.05
        default: break
        }
        r.vibrance = scene == .document ? 0 : vibrance.clamped(0, 0.42)

        whiteBalance(&r, stats: s, scene: scene)

        r.clarity = 0.12
        if scene == .landscape || scene == .building { r.clarity = 0.22 }
        if scene == .portrait || scene == .group { r.clarity = 0.05 }
        r.headroom = pow(2, ev).clamped(1, 2)
        return r
    }

    /// Removes a color cast only as far as there is evidence that it is one.
    /// A sunset or candlelight is supposed to be warm, and blue sky is not a cast.
    private func whiteBalance(_ r: inout EditRecipe, stats s: PhotoStats, scene: SceneKind) {
        let strength: Double
        switch scene {
        case .sunset: strength = 0.10
        case .landscape: strength = 0.20
        case .pet: strength = 0.30
        case .night, .food: strength = 0.35
        case .portrait, .group: strength = 0.60
        default: strength = 0.50
        }
        let trust = ((s.neutralFraction - 0.03) / 0.15).clamped(0, 1)
        let size = abs(log2(s.nR)) + abs(log2(s.nB))
        let fromGrays = strength * trust * (1 - ((size - 0.3) / 0.4).clamped(0, 0.8))
        let fromBrights = s.wSat < 0.55 ? (1 - trust) * strength * 0.9 : 0
        let red = pow(1 / s.nR, fromGrays) * pow(1 / s.wR, fromBrights)
        let blue = pow(1 / s.nB, fromGrays) * pow(1 / s.wB, fromBrights)
        r.gR = red.clamped(0.86, 1.16)
        r.gB = blue.clamped(0.86, 1.25)
    }

    // MARK: Parts of the picture

    private func local(_ r: inout EditRecipe, regions: RegionStats, scene: SceneKind, faceCount: Int) {
        let isPortrait = scene == .portrait || scene == .group
        if let subject = regions.subject, let background = regions.background {
            let gap = background - subject
            if subject < 0.38, gap > 0.10 {
                // Lift relative to the surroundings. There is no "correct" brightness for skin.
                let goal = min(0.42, subject + gap * 0.5)
                let lift = 0.6 * log2(ColorMath.decode(goal) / max(ColorMath.decode(subject), 1e-3))
                r.subjectEV = lift.clamped(0, 0.7)
            }
            if isPortrait || scene == .pet {
                r.backgroundEV = -(gap * 0.6).clamped(0, 0.3)
                r.backgroundSaturation = 0.94
            }
            let suitsBlur = scene == .portrait && faceCount == 1
            if allowsBackgroundBlur, suitsBlur, regions.coverage > 0.08, regions.coverage < 0.6 {
                r.backgroundBlur = 0.0022
            }
        }
        if scene.isWideView, regions.top > 0.72, regions.top - regions.bottom > 0.18 {
            r.skyEV = -(regions.top - regions.bottom - 0.1).clamped(0, 0.4)
        }
    }

    private func detail(_ r: inout EditRecipe, scene: SceneKind, iso: Double) {
        r.noiseReduction = ((iso - 250) / 2200).clamped(0, 1) * 0.045
        // Sharpening noise makes it worse.
        var sharpness = (0.40 - iso / 5000).clamped(0.08, 0.40)
        if scene == .portrait || scene == .group { sharpness *= 0.6 }
        r.sharpness = sharpness
    }

    private func apply(_ style: EditStyle, to r: inout EditRecipe) {
        switch style {
        case .natural:
            break
        case .bright:
            r.ev = min(r.ev + 0.28, 1.2)
            r.shadowEV = min(r.shadowEV * 1.2 + 0.1, 1)
            r.contrast *= 0.8
            r.headroom = pow(2, r.ev).clamped(1, 2.3)
        case .rich:
            r.contrast = min(r.contrast + 0.10, 0.40)
            r.vibrance = min(r.vibrance + 0.12, 0.5)
            r.clarity += 0.05
            r.black = min(r.black + 0.012, 0.25)
        case .soft:
            r.contrast = max(r.contrast - 0.06, 0)
            r.vibrance = max(r.vibrance - 0.05, 0)
            r.shadowEV = min(r.shadowEV + 0.12, 1)
            r.highlightEV = min(r.highlightEV + 0.12, 0.9)
            r.clarity = min(r.clarity, 0.03)
            r.gR *= 1.015
            r.gB *= 0.985
        }
    }
}

extension EditRecipe {
    /// Plain-language list of what was changed, most visible first.
    var changes: [String] {
        var list: [String] = []
        if ev > 0.12 { list.append("Brightened") }
        if ev < -0.12 { list.append("Darkened slightly") }
        if subjectEV > 0.1 { list.append("Subject lifted") }
        if black > 0.12 { list.append("Haze reduced") }
        if shadowEV > 0.2 { list.append("Shadows opened") }
        if highlightEV > 0.15 { list.append("Highlights recovered") }
        if skyEV < -0.08 { list.append("Sky balanced") }
        if abs(log2(gR)) + abs(log2(gB)) > 0.08 { list.append("Color cast corrected") }
        if contrast > 0.10 { list.append("Contrast added") }
        if vibrance > 0.16 { list.append("Muted colors enriched") }
        if backgroundBlur > 0 { list.append("Background softened") }
        if noiseReduction > 0.008 { list.append("Noise reduced") }
        if list.isEmpty { list.append("Fine detail and tone only") }
        return list
    }
}
