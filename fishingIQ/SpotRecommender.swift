import Foundation
import CoreLocation

// Recommends places to fish on a lake from its depth contours (when the
// state publishes them) or its shoreline shape (when it doesn't), the
// target species, the season and today's weather.
//
// These are rules of thumb from general freshwater fishing patterns, not
// predictions. The UI labels them as estimates.

nonisolated enum SpotBasis: Equatable {
    case depthContours
    case shoreShape
}

nonisolated struct FishingSpot: Identifiable, Equatable {
    /// 1-based rank, shown on the map pin.
    let id: Int
    let coordinate: CLLocationCoordinate2D
    let title: String
    let reason: String
    let depthText: String
    let basis: SpotBasis

    static func == (lhs: FishingSpot, rhs: FishingSpot) -> Bool {
        lhs.id == rhs.id
            && lhs.coordinate.latitude == rhs.coordinate.latitude
            && lhs.coordinate.longitude == rhs.coordinate.longitude
            && lhs.title == rhs.title
    }
}

nonisolated struct SpotConditions {
    var species: String
    var season: Season
    var windMPH: Double
    /// Direction the wind blows FROM, compass degrees.
    var windFromDegrees: Double
    var cloudCoverPercent: Double
    var pressureTrend3hHPa: Double?
}

nonisolated struct SpotRecommendation {
    let spots: [FishingSpot]
    let basis: SpotBasis
    /// One-paragraph plan, e.g. "Fall walleye: work 12–25 ft …".
    let summary: String
    let technique: String
    /// Safety and data notices to show above the spots.
    let notices: [String]
    let targetDepthFeet: ClosedRange<Double>
}

// MARK: - Playbook

nonisolated enum SpeciesGroup: Equatable {
    case largemouth, smallmouth, pike, walleye, trout, panfish, general

    init(species: String) {
        let name = species.lowercased()
        if name.contains("largemouth") { self = .largemouth }
        else if name.contains("smallmouth") { self = .smallmouth }
        else if name.contains("pike") || name.contains("musk") { self = .pike }
        else if name.contains("walleye") || name.contains("sauger") { self = .walleye }
        else if name.contains("trout") || name.contains("salmon") { self = .trout }
        else if ["bluegill", "crappie", "perch", "panfish", "sunfish"].contains(where: name.contains) { self = .panfish }
        else { self = .general }
    }
}

/// How much each kind of structure matters, 0...1.
nonisolated struct StructureWeights {
    var steepBreak = 0.0
    var point = 0.0
    var hump = 0.0
    var flatEdge = 0.0
    var bay = 0.0
    var narrows = 0.0
}

nonisolated struct DepthPlan {
    var depthFeet: ClosedRange<Double>
    var weights: StructureWeights
    var technique: String
    var pattern: String
}

nonisolated enum DepthPlaybook {

    static func plan(for group: SpeciesGroup, season: Season) -> DepthPlan {
        func w(steep: Double = 0, point: Double = 0, hump: Double = 0, flat: Double = 0, bay: Double = 0, narrows: Double = 0) -> StructureWeights {
            StructureWeights(steepBreak: steep, point: point, hump: hump, flatEdge: flat, bay: bay, narrows: narrows)
        }

        switch (group, season) {
        case (.largemouth, .spring):
            return DepthPlan(depthFeet: 2...8, weights: w(point: 0.5, flat: 0.8, bay: 0.9),
                             technique: "Slow soft plastics, jigs and suspending jerkbaits around cover.",
                             pattern: "Bass move into shallow, protected bays and flats as the water warms.")
        case (.largemouth, .summer):
            return DepthPlan(depthFeet: 6...15, weights: w(steep: 0.4, point: 0.7, flat: 0.9),
                             technique: "Texas rigs and jigs on weed edges; topwater early and late.",
                             pattern: "Bass hold on weed edges and drop-offs, sliding shallow in low light.")
        case (.largemouth, .fall):
            return DepthPlan(depthFeet: 4...15, weights: w(steep: 0.5, point: 0.9, flat: 0.7),
                             technique: "Cover water with crankbaits, spinnerbaits and swimbaits.",
                             pattern: "Bass chase baitfish on points and the edges of flats.")
        case (.largemouth, .winter):
            return DepthPlan(depthFeet: 12...25, weights: w(steep: 0.8, point: 0.5),
                             technique: "Small jigs and blade baits worked slowly.",
                             pattern: "Bass group up on the steepest nearby drop to deep water.")

        case (.smallmouth, .spring):
            return DepthPlan(depthFeet: 4...12, weights: w(steep: 0.4, point: 0.8, flat: 0.6),
                             technique: "Jerkbaits, tubes and ned rigs.",
                             pattern: "Smallmouth move up onto rocky points and gravel flats.")
        case (.smallmouth, .summer):
            return DepthPlan(depthFeet: 10...25, weights: w(steep: 0.7, point: 0.9, hump: 0.9),
                             technique: "Drop shots and tubes on rock; topwater when calm.",
                             pattern: "Smallmouth relate to humps, rock piles and points near deep water.")
        case (.smallmouth, .fall):
            return DepthPlan(depthFeet: 15...30, weights: w(steep: 0.9, point: 0.7, hump: 0.8),
                             technique: "Hair jigs, blade baits and swimbaits.",
                             pattern: "Smallmouth feed heavily on steep breaks before winter.")
        case (.smallmouth, .winter):
            return DepthPlan(depthFeet: 25...40, weights: w(steep: 0.9, hump: 0.5),
                             technique: "Blade baits and small jigs fished vertically.",
                             pattern: "Smallmouth sit tight to the deepest steep breaks.")

        case (.pike, .spring):
            return DepthPlan(depthFeet: 2...8, weights: w(point: 0.4, flat: 0.8, bay: 0.9),
                             technique: "Suckers under a float, spoons and slow swimbaits.",
                             pattern: "Pike spawn and feed in shallow bays that warm first.")
        case (.pike, .summer):
            return DepthPlan(depthFeet: 8...20, weights: w(steep: 0.4, point: 0.6, flat: 0.9),
                             technique: "Spinnerbaits and swimbaits along weed edges.",
                             pattern: "Pike ambush along deep weed edges.")
        case (.pike, .fall):
            return DepthPlan(depthFeet: 8...20, weights: w(steep: 0.5, point: 0.8, flat: 0.7),
                             technique: "Large swimbaits and jerkbaits.",
                             pattern: "Pike roam points and weed edges chasing baitfish.")
        case (.pike, .winter):
            return DepthPlan(depthFeet: 5...15, weights: w(point: 0.6, flat: 0.8),
                             technique: "Tip-ups with live bait on weed edges.",
                             pattern: "Pike stay along shallow-to-mid-depth weed edges.")

        case (.walleye, .spring):
            return DepthPlan(depthFeet: 4...12, weights: w(steep: 0.4, point: 0.7, flat: 0.6, narrows: 0.7),
                             technique: "Jig and minnow, slip bobbers at dusk.",
                             pattern: "Walleye move shallow after spawning, around current and gravel.")
        case (.walleye, .summer):
            return DepthPlan(depthFeet: 15...30, weights: w(steep: 0.9, point: 0.7, hump: 0.8),
                             technique: "Live-bait rigs, bottom bouncers and crankbaits.",
                             pattern: "Walleye hold on deep breaks and humps, moving up at night.")
        case (.walleye, .fall):
            return DepthPlan(depthFeet: 12...25, weights: w(steep: 0.9, point: 0.8, hump: 0.7),
                             technique: "Jig and minnow on breaks; crankbaits at night.",
                             pattern: "Walleye feed on steep breaks and points as water cools.")
        case (.walleye, .winter):
            return DepthPlan(depthFeet: 20...35, weights: w(steep: 0.8, hump: 0.7),
                             technique: "Jigging spoons and tip-ups at dawn and dusk.",
                             pattern: "Walleye stay on deep structure and feed in low light.")

        case (.trout, .spring):
            return DepthPlan(depthFeet: 5...15, weights: w(steep: 0.6, point: 0.7),
                             technique: "Spoons, spinners and small crankbaits.",
                             pattern: "Trout roam near the surface while the water is cold.")
        case (.trout, .summer):
            return DepthPlan(depthFeet: 25...60, weights: w(steep: 0.9, hump: 0.6),
                             technique: "Trolled spoons or vertical jigging near the thermocline.",
                             pattern: "Trout go deep to find cold water.")
        case (.trout, .fall):
            return DepthPlan(depthFeet: 10...30, weights: w(steep: 0.7, point: 0.7),
                             technique: "Spoons and spinners.",
                             pattern: "Trout come back up as the lake cools.")
        case (.trout, .winter):
            return DepthPlan(depthFeet: 15...40, weights: w(steep: 0.8),
                             technique: "Small spoons and jigs.",
                             pattern: "Trout suspend over deep water.")

        case (.panfish, .spring):
            return DepthPlan(depthFeet: 2...6, weights: w(flat: 0.8, bay: 0.9),
                             technique: "Small jigs or worms under a float.",
                             pattern: "Panfish crowd shallow bays to spawn.")
        case (.panfish, .summer):
            return DepthPlan(depthFeet: 8...18, weights: w(steep: 0.5, flat: 0.8),
                             technique: "Small jigs and live bait on weed edges.",
                             pattern: "Panfish hold on weed edges and drop-offs.")
        case (.panfish, .fall):
            return DepthPlan(depthFeet: 8...20, weights: w(steep: 0.6, flat: 0.7),
                             technique: "Small jigs fished slowly.",
                             pattern: "Panfish school up on the edges of flats.")
        case (.panfish, .winter):
            return DepthPlan(depthFeet: 12...25, weights: w(steep: 0.7, flat: 0.5),
                             technique: "Ice jigs tipped with waxworms or spikes.",
                             pattern: "Panfish suspend over the deep basin.")

        case (.general, let season):
            let depth: ClosedRange<Double> = season == .spring ? 3...10 : season == .summer ? 10...20 : season == .fall ? 8...20 : 15...30
            return DepthPlan(depthFeet: depth, weights: w(steep: 0.7, point: 0.8, hump: 0.5, flat: 0.5, bay: season == .spring ? 0.7 : 0.3),
                             technique: "Start with a versatile search bait, then slow down where you get bites.",
                             pattern: "Fish relate to structure: points, drop-offs and weed edges.")
        }
    }
}

// MARK: - Recommender

nonisolated enum SpotRecommender {

    static let maxSpots = 5

    static func recommend(
        rings: [[CLLocationCoordinate2D]],
        contours: [DepthContour],
        conditions: SpotConditions
    ) -> SpotRecommendation? {
        let projection = LocalProjection(around: rings)
        guard let lake = LakeGeometry.waterPolygon(fromRings: rings, projection: projection),
              let center = LakeGeometry.poleOfInaccessibility(lake) else { return nil }

        var plan = DepthPlaybook.plan(for: SpeciesGroup(species: conditions.species), season: conditions.season)
        var notes: [String] = [plan.pattern]

        // Weather adjustments.
        let trend = conditions.pressureTrend3hHPa ?? 0
        if trend >= 1.5 && conditions.cloudCoverPercent < 30 {
            plan.depthFeet = scaled(plan.depthFeet, by: 1.25)
            notes.append("Pressure is rising under clear skies after a front, so fish often hold deeper and bite slower.")
        } else if trend <= -1.5 || conditions.cloudCoverPercent >= 70 {
            plan.depthFeet = scaled(plan.depthFeet, by: 0.8)
            notes.append("Falling pressure or heavy cloud often pushes fish shallower and makes them more active.")
        }

        let windWeight: Double
        if conditions.windMPH >= 10 {
            windWeight = 0.6
            notes.append("Wind from the \(compassName(conditions.windFromDegrees)) at \(Int(conditions.windMPH.rounded())) mph pushes baitfish onto the \(compassName(conditions.windFromDegrees + 180)) side, so windblown spots rank higher.")
        } else if conditions.windMPH >= 5 {
            windWeight = 0.15
        } else {
            windWeight = 0
        }

        var notices: [String] = []
        if conditions.season == .winter {
            notices.append("Ice conditions vary. Never go on the ice unless you have checked it is safe.")
        }

        let downwindBearing = (conditions.windFromDegrees + 180).truncatingRemainder(dividingBy: 360)
        let context = ScoringContext(
            lake: lake, center: center, projection: projection,
            plan: plan, windWeight: windWeight, downwindBearing: downwindBearing
        )

        let usable = contours.filter { $0.points.count >= 2 }
        if !usable.isEmpty {
            let (spots, band, depthNote) = contourSpots(usable, context: context)
            if let depthNote { notes.append(depthNote) }
            guard !spots.isEmpty else { return nil }
            return SpotRecommendation(
                spots: spots, basis: .depthContours,
                summary: notes.joined(separator: " "),
                technique: plan.technique, notices: notices, targetDepthFeet: band
            )
        }

        notices.insert("Based on the lake's shape, season and weather, not depth readings. Check the depth on the water.", at: 0)
        let spots = shoreSpots(context: context)
        guard !spots.isEmpty else { return nil }
        return SpotRecommendation(
            spots: spots, basis: .shoreShape,
            summary: notes.joined(separator: " "),
            technique: plan.technique, notices: notices, targetDepthFeet: plan.depthFeet
        )
    }

    // MARK: Scoring context

    struct ScoringContext {
        let lake: WaterPolygon
        let center: PlanarPoint
        let projection: LocalProjection
        let plan: DepthPlan
        let windWeight: Double
        let downwindBearing: Double

        /// 1 on the shore the wind blows toward, 0 on the upwind side.
        func windExposure(_ point: PlanarPoint) -> Double {
            let bearing = (point - center).bearingDegrees
            let difference = LakeGeometry.bearingDifference(bearing, downwindBearing)
            return max(0, cos(difference * .pi / 180))
        }

        var minimumSpacing: Double {
            max(80, min(300, lake.area.squareRoot() / 4))
        }
    }

    struct Candidate {
        let point: PlanarPoint
        let score: Double
        let title: String
        let reason: String
        let depthText: String
    }

    // MARK: Depth contour spots

    private struct ProjectedContour {
        let depth: Double
        let points: [PlanarPoint]
        let closed: Bool
    }

    private static func contourSpots(
        _ contours: [DepthContour],
        context: ScoringContext
    ) -> (spots: [FishingSpot], band: ClosedRange<Double>, note: String?) {
        let projected = contours.map { contour -> ProjectedContour in
            let points = contour.points.map(context.projection.project)
            let closed = points.count > 2 && points.first!.distance(to: points.last!) < 5
            return ProjectedContour(depth: contour.depthFeet, points: points, closed: closed)
        }

        // Fit the target band to the depths this lake actually has.
        let depths = Set(projected.map(\.depth)).sorted()
        var band = context.plan.depthFeet
        var note: String?
        if let deepest = depths.last, deepest < band.lowerBound {
            band = max(depths.first ?? 0, deepest * 0.6)...deepest
            note = "This lake only reaches about \(Int(deepest)) ft, so the deepest water is the target."
        }
        var targetDepths = depths.filter { band.contains($0) }
        if targetDepths.isEmpty, let nearest = depths.min(by: {
            distance(of: $0, to: band) < distance(of: $1, to: band)
        }) {
            targetDepths = [nearest]
        }

        let index = SegmentIndex(contours: projected.map { ($0.depth, $0.points) }, cellSize: 100)

        // Resample the target contours, keeping the total manageable.
        let targets = projected.filter { targetDepths.contains($0.depth) }
        let totalLength = targets.map { LakeGeometry.length(of: $0.points, closed: $0.closed) }.reduce(0, +)
        let spacing = max(40, totalLength / 4_000)

        var candidates: [Candidate] = []
        for contour in targets {
            let samples = LakeGeometry.resample(contour.points, spacing: spacing, closed: contour.closed)
            guard samples.count >= 3 else { continue }
            let length = LakeGeometry.length(of: contour.points, closed: contour.closed)
            let isHump = contour.closed && length < 2_500
                && isHumpTop(contour, among: projected, index: index)
            let reach = max(1, Int((80 / spacing).rounded()))

            for (i, sample) in samples.enumerated() where context.lake.contains(sample) {
                let deeper = index.nearest(to: sample, deeperThan: contour.depth, radius: 250)
                var slope = 0.0
                if let deeper, deeper.distance > 1 {
                    slope = (deeper.depth - contour.depth) / deeper.distance
                }
                let steep = min(1, slope / 0.25)

                let turn = abs(LakeGeometry.turnAngle(in: samples, at: i, reach: reach, closed: contour.closed))
                let turnScore = min(1, turn / 60)
                var isPoint = false
                if turnScore > 0.3, let deeper {
                    let previous = samples[contour.closed ? (i - reach + samples.count * 4) % samples.count : max(0, i - reach)]
                    let next = samples[contour.closed ? (i + reach) % samples.count : min(samples.count - 1, i + reach)]
                    let outward = sample - (previous + next) * 0.5
                    let toDeeper = deeper.point - sample
                    isPoint = outward.x * toDeeper.x + outward.y * toDeeper.y > 0
                }

                let flatEdge = deeper == nil ? 0.3 : max(0, 1 - steep) * (slope > 0.02 ? 1 : 0.5)
                let wind = context.windExposure(sample)
                let weights = context.plan.weights

                var parts: [(score: Double, title: String, reason: String)] = []
                parts.append((weights.steepBreak * steep, "Steep break",
                              "Steep \(Int(contour.depth))→\(Int(deeper?.depth ?? contour.depth)) ft drop-off"))
                parts.append((weights.point * turnScore, isPoint ? "Point" : "Inside turn",
                              isPoint ? "Contour point reaching into deeper water" : "Inside turn on the \(Int(contour.depth)) ft line"))
                if isHump {
                    parts.append((max(weights.hump, 0.3), "Hump", "Underwater hump topping out near \(Int(contour.depth)) ft"))
                }
                parts.append((weights.flatEdge * flatEdge, "Flat edge", "Edge of a \(Int(contour.depth)) ft flat"))
                parts.append((context.windWeight * wind, "Windblown break", "On the windblown side of the lake"))
                if let deepest = depths.last, contour.depth >= deepest * 0.9 {
                    parts.append((0.25, "Deep basin", "Edge of the deepest water in the lake, about \(Int(contour.depth)) ft"))
                }
                // Baseline, so a lake still gets spots when none of the
                // preferred structure exists at the target depth.
                parts.append((0.06, "Target depth", "On the \(Int(contour.depth)) ft line, inside the target range"))

                let score = parts.map(\.score).reduce(0, +)
                let ranked = parts.filter { $0.score > 0.05 }.sorted { $0.score > $1.score }
                guard let top = ranked.first else { continue }
                let side = compassName((sample - context.center).bearingDegrees)
                let reason = ranked.prefix(2).map(\.reason).joined(separator: "; ") + " (\(side) side)"
                candidates.append(Candidate(point: sample, score: score, title: top.title, reason: reason,
                                            depthText: "About \(Int(contour.depth)) ft"))
            }
        }

        return (pick(candidates, context: context, basis: .depthContours), band, note)
    }

    /// A small closed contour is either the top of a hump (shallower water
    /// inside, deeper around it) or a hole (deeper water inside). Look at the
    /// contours inside it first; if there are none, compare with the nearest
    /// contour outside.
    private static func isHumpTop(_ contour: ProjectedContour, among all: [ProjectedContour], index: SegmentIndex) -> Bool {
        let xs = contour.points.map(\.x), ys = contour.points.map(\.y)
        guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return false }
        for other in all where other.depth != contour.depth {
            guard let probe = other.points.first,
                  (minX...maxX).contains(probe.x), (minY...maxY).contains(probe.y),
                  LakeGeometry.ringContains(contour.points, probe) else { continue }
            return other.depth < contour.depth
        }
        guard let outside = index.nearest(to: contour.points[0], excludingDepth: contour.depth, radius: 400) else { return false }
        return outside.depth > contour.depth && !LakeGeometry.ringContains(contour.points, outside.point)
    }

    // MARK: Shoreline-shape spots (no depth data)

    private static func shoreSpots(context: ScoringContext) -> [FishingSpot] {
        let lake = context.lake
        let perimeter = lake.perimeter
            + lake.islands.map { LakeGeometry.length(of: $0, closed: true) }.reduce(0, +)
        let spacing = max(20, perimeter / 3_000)
        let typicalHalfWidth = max(15, lake.distanceToShore(context.center))
        let weights = context.plan.weights
        // Deeper seasonal targets sit farther off the bank.
        let offset = min(80, max(20, context.plan.depthFeet.lowerBound * 4))

        var candidates: [Candidate] = []
        for (ringIndex, ring) in lake.rings.enumerated() {
            let isIsland = ringIndex > 0
            let samples = LakeGeometry.resample(ring, spacing: spacing, closed: true)
            guard samples.count >= 6 else { continue }
            // Make "positive turn" mean the water bulges outward (a bay)
            // for the shoreline and the island juts into the water for islands.
            let counterClockwise = LakeGeometry.signedArea(ring) > 0
            let orientation: Double = (counterClockwise ? 1 : -1) * (isIsland ? -1 : 1)
            let smallReach = max(1, Int((60 / spacing).rounded()))
            let largeReach = max(2, Int((220 / spacing).rounded()))

            for i in samples.indices {
                let sample = samples[i]
                guard let inward = inwardNormal(samples: samples, at: i, lake: lake) else { continue }

                let localTurn = LakeGeometry.turnAngle(in: samples, at: i, reach: smallReach, closed: true) * orientation
                let broadTurn = LakeGeometry.turnAngle(in: samples, at: i, reach: largeReach, closed: true) * orientation
                // Land jutting into the water: a right turn on the water's outline.
                let pointScore = isIsland ? min(1, max(0, -localTurn) / 70 + 0.3) : min(1, max(0, -localTurn) / 70)
                let bayScore = isIsland ? 0 : min(1, max(0, broadTurn) / 120)

                let width = rayDistanceToShore(from: sample + inward * 2, direction: inward, lake: lake) ?? typicalHalfWidth * 2
                // Too tight to fish from a boat (canals, ditches, cove tips).
                guard width >= 50 else { continue }
                // A narrows is a pinch between two larger areas of water: the
                // shoreline runs fairly straight along it. The tip of a dead-end
                // cove is also narrow but curves sharply, so it doesn't count.
                let narrowsScore = abs(broadTurn) < 45
                    ? max(0, min(1, 1 - width / (typicalHalfWidth * 1.4)))
                    : 0
                let wind = context.windExposure(sample)

                var parts: [(score: Double, title: String, reason: String)] = []
                let pointWeight = max(weights.point, weights.steepBreak * 0.7)
                if isIsland {
                    parts.append((max(weights.hump, pointWeight * 0.6) * pointScore, "Island edge", "Island shoreline, often with a drop-off nearby"))
                } else {
                    parts.append((pointWeight * pointScore, "Point", "Shoreline point sticking out into the lake"))
                }
                parts.append((weights.bay * bayScore, "Bay", "Back of a bay, which warms and greens up first"))
                parts.append((max(weights.narrows, 0.3) * narrowsScore, "Narrows", "Narrows between two shorelines, where fish funnel through"))
                parts.append((context.windWeight * wind, "Windblown shore", "On the windblown shore"))
                // A small baseline, so even a plain round lake on a calm day
                // gets shoreline spots; real features still outrank it.
                parts.append((0.06, "Shoreline edge", "Edge of the shoreline drop-off"))

                let score = parts.map(\.score).reduce(0, +)
                let ranked = parts.filter { $0.score > 0.05 }.sorted { $0.score > $1.score }
                guard let top = ranked.first else { continue }

                // Move the spot off the bank into the water, and skip it if it
                // still ends up hugging the shore.
                let reach = min(offset, width * 0.45)
                var spot = sample + inward * reach
                if !lake.contains(spot) { spot = sample + inward * (reach / 2) }
                guard lake.contains(spot), lake.distanceToShore(spot) >= 15 else { continue }

                let side = compassName((sample - context.center).bearingDegrees)
                let reason = ranked.prefix(2).map(\.reason).joined(separator: "; ") + " (\(side) side)"
                candidates.append(Candidate(point: spot, score: score, title: top.title, reason: reason,
                                            depthText: "Depth unknown"))
            }
        }
        return pick(candidates, context: context, basis: .shoreShape)
    }

    /// Unit vector pointing from the shore sample into the water.
    private static func inwardNormal(samples: [PlanarPoint], at i: Int, lake: WaterPolygon) -> PlanarPoint? {
        let previous = samples[(i - 1 + samples.count) % samples.count]
        let next = samples[(i + 1) % samples.count]
        let tangent = next - previous
        guard tangent.length > 0 else { return nil }
        let normal = PlanarPoint(x: -tangent.y / tangent.length, y: tangent.x / tangent.length)
        if lake.contains(samples[i] + normal * 3) { return normal }
        if lake.contains(samples[i] + normal * -3) { return normal * -1 }
        return nil
    }

    /// Distance along a ray to the first shoreline or island edge it hits.
    private static func rayDistanceToShore(from origin: PlanarPoint, direction: PlanarPoint, lake: WaterPolygon) -> Double? {
        var best: Double?
        for ring in lake.rings {
            for i in ring.indices {
                let a = ring[i]
                let b = ring[(i + 1) % ring.count]
                let edge = b - a
                let denominator = direction.x * edge.y - direction.y * edge.x
                guard abs(denominator) > 1e-9 else { continue }
                let offset = a - origin
                let t = (offset.x * edge.y - offset.y * edge.x) / denominator
                let u = (offset.x * direction.y - offset.y * direction.x) / denominator
                if t > 0, (0...1).contains(u), t < (best ?? .infinity) { best = t }
            }
        }
        return best
    }

    // MARK: Picking spots

    private static func pick(_ candidates: [Candidate], context: ScoringContext, basis: SpotBasis) -> [FishingSpot] {
        let spacing = context.minimumSpacing
        var chosen: [Candidate] = []
        for candidate in candidates.sorted(by: { $0.score > $1.score }) {
            guard chosen.count < maxSpots else { break }
            if chosen.allSatisfy({ $0.point.distance(to: candidate.point) >= spacing }) {
                chosen.append(candidate)
            }
        }
        return chosen.enumerated().map { index, candidate in
            FishingSpot(
                id: index + 1,
                coordinate: context.projection.unproject(candidate.point),
                title: candidate.title,
                reason: candidate.reason,
                depthText: candidate.depthText,
                basis: basis
            )
        }
    }

    // MARK: Helpers

    private static func scaled(_ range: ClosedRange<Double>, by factor: Double) -> ClosedRange<Double> {
        (range.lowerBound * factor).rounded()...(range.upperBound * factor).rounded()
    }

    private static func distance(of value: Double, to range: ClosedRange<Double>) -> Double {
        range.contains(value) ? 0 : min(abs(value - range.lowerBound), abs(value - range.upperBound))
    }

    static func compassName(_ degrees: Double) -> String {
        let names = ["north", "northeast", "east", "southeast", "south", "southwest", "west", "northwest"]
        let normalized = (degrees.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        return names[Int((normalized + 22.5) / 45) % 8]
    }
}

// MARK: - Spatial index for contour segments

/// Buckets contour segments into a grid so "nearest deeper contour" lookups
/// stay fast on big lakes with hundreds of contours.
nonisolated struct SegmentIndex {
    struct Segment {
        let a: PlanarPoint
        let b: PlanarPoint
        let depth: Double
    }

    struct Hit {
        let depth: Double
        let distance: Double
        let point: PlanarPoint
    }

    private let cellSize: Double
    private var buckets: [Int: [Segment]] = [:]

    init(contours: [(depth: Double, points: [PlanarPoint])], cellSize: Double) {
        self.cellSize = cellSize
        for contour in contours where contour.points.count >= 2 {
            for i in 0..<(contour.points.count - 1) {
                let segment = Segment(a: contour.points[i], b: contour.points[i + 1], depth: contour.depth)
                let minX = Int(floor(min(segment.a.x, segment.b.x) / cellSize))
                let maxX = Int(floor(max(segment.a.x, segment.b.x) / cellSize))
                let minY = Int(floor(min(segment.a.y, segment.b.y) / cellSize))
                let maxY = Int(floor(max(segment.a.y, segment.b.y) / cellSize))
                for x in minX...maxX {
                    for y in minY...maxY {
                        buckets[Self.key(x, y), default: []].append(segment)
                    }
                }
            }
        }
    }

    private static func key(_ x: Int, _ y: Int) -> Int { x &* 73_856_093 ^ y &* 19_349_663 }

    func nearest(to point: PlanarPoint, deeperThan depth: Double, radius: Double) -> Hit? {
        nearest(to: point, radius: radius) { $0.depth > depth }
    }

    func nearest(to point: PlanarPoint, excludingDepth depth: Double, radius: Double) -> Hit? {
        nearest(to: point, radius: radius) { $0.depth != depth }
    }

    private func nearest(to point: PlanarPoint, radius: Double, where include: (Segment) -> Bool) -> Hit? {
        let cx = Int(floor(point.x / cellSize))
        let cy = Int(floor(point.y / cellSize))
        let reach = Int(ceil(radius / cellSize))
        var best: Hit?
        for x in (cx - reach)...(cx + reach) {
            for y in (cy - reach)...(cy + reach) {
                for segment in buckets[Self.key(x, y)] ?? [] where include(segment) {
                    let ab = segment.b - segment.a
                    let lengthSquared = ab.x * ab.x + ab.y * ab.y
                    let t = lengthSquared > 0
                        ? max(0, min(1, ((point.x - segment.a.x) * ab.x + (point.y - segment.a.y) * ab.y) / lengthSquared))
                        : 0
                    let closest = segment.a + ab * t
                    let distance = point.distance(to: closest)
                    if distance <= radius, distance < (best?.distance ?? .infinity) {
                        best = Hit(depth: segment.depth, distance: distance, point: closest)
                    }
                }
            }
        }
        return best
    }
}
