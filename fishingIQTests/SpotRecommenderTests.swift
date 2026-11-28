import Testing
import CoreLocation
@testable import fishingIQ

private let origin = CLLocationCoordinate2D(latitude: 44.9, longitude: -93.6)
private let projection = LocalProjection(origin: origin)

private func coords(_ points: [(Double, Double)]) -> [CLLocationCoordinate2D] {
    points.map { projection.unproject(PlanarPoint(x: $0.0, y: $0.1)) }
}

/// A 2 km x 2 km square lake.
private let squareLake = [coords([(-1000, -1000), (1000, -1000), (1000, 1000), (-1000, 1000)])]

private func conditions(
    species: String = "Walleye",
    season: Season = .fall,
    windMPH: Double = 0,
    windFrom: Double = 0,
    cloud: Double = 50,
    trend: Double? = 0
) -> SpotConditions {
    SpotConditions(species: species, season: season, windMPH: windMPH,
                   windFromDegrees: windFrom, cloudCoverPercent: cloud, pressureTrend3hHPa: trend)
}

struct SpotRecommenderTests {

    @Test func picksTheSteepBreakOverTheGentleSlope() throws {
        // East side: 20 ft and 30 ft lines 40 m apart (steep).
        // West side: the same depths 600 m apart (gentle).
        let contours = [
            DepthContour(depthFeet: 20, points: coords([(400, -600), (400, 600)])),
            DepthContour(depthFeet: 30, points: coords([(440, -600), (440, 600)])),
            DepthContour(depthFeet: 20, points: coords([(-200, -600), (-200, 600)])),
            DepthContour(depthFeet: 30, points: coords([(-800, -600), (-800, 600)]))
        ]
        let result = try #require(SpotRecommender.recommend(rings: squareLake, contours: contours, conditions: conditions()))
        #expect(result.basis == .depthContours)
        let best = projection.project(try #require(result.spots.first).coordinate)
        #expect(best.x > 300, "Best spot should be on the steep east-side break, got x = \(best.x)")
    }

    @Test func windFavorsTheDownwindShore() throws {
        // Wind from the west at 15 mph should push the top spot to the east side.
        let result = try #require(SpotRecommender.recommend(
            rings: squareLake, contours: [], conditions: conditions(windMPH: 15, windFrom: 270)))
        #expect(result.basis == .shoreShape)
        let best = projection.project(try #require(result.spots.first).coordinate)
        #expect(best.x > 0, "Top spot should be on the east (downwind) half, got x = \(best.x)")
        #expect(result.summary.contains("west"))
    }

    @Test func allSpotsAreOnTheWaterAndSpreadOut() throws {
        let result = try #require(SpotRecommender.recommend(
            rings: squareLake, contours: [], conditions: conditions(windMPH: 12, windFrom: 180)))
        let lake = try #require(LakeGeometry.waterPolygon(fromRings: squareLake, projection: projection))
        let points = result.spots.map { projection.project($0.coordinate) }
        #expect(!points.isEmpty && points.count <= SpotRecommender.maxSpots)
        for point in points { #expect(lake.contains(point)) }
        for i in points.indices { for j in points.indices where j > i {
            #expect(points[i].distance(to: points[j]) >= 80)
        } }
    }

    @Test func shapeBasedSpotsAreLabeled() throws {
        let result = try #require(SpotRecommender.recommend(rings: squareLake, contours: [], conditions: conditions()))
        #expect(result.notices.contains { $0.contains("not depth readings") })
        #expect(result.spots.allSatisfy { $0.depthText == "Depth unknown" })
    }

    @Test func winterAddsAnIceSafetyNotice() throws {
        let result = try #require(SpotRecommender.recommend(
            rings: squareLake, contours: [], conditions: conditions(season: .winter)))
        #expect(result.notices.contains { $0.lowercased().contains("ice") })
    }

    @Test func coldFrontPushesTargetDeeper() throws {
        let calm = try #require(SpotRecommender.recommend(
            rings: squareLake, contours: [], conditions: conditions(cloud: 50, trend: 0)))
        let front = try #require(SpotRecommender.recommend(
            rings: squareLake, contours: [], conditions: conditions(cloud: 5, trend: 2.5)))
        #expect(front.targetDepthFeet.lowerBound > calm.targetDepthFeet.lowerBound)
    }

    @Test func shallowLakeTargetsItsDeepestWater() throws {
        // Summer walleye want 15-30 ft, but this lake only reaches 10 ft.
        let contours = [
            DepthContour(depthFeet: 5, points: coords([(-800, -800), (800, -800), (800, 800), (-800, 800), (-800, -800)])),
            DepthContour(depthFeet: 10, points: coords([(-300, -300), (300, -300), (300, 300), (-300, 300), (-300, -300)]))
        ]
        let result = try #require(SpotRecommender.recommend(
            rings: squareLake, contours: contours, conditions: conditions(season: .summer)))
        #expect(result.targetDepthFeet.upperBound == 10)
        #expect(result.summary.contains("only reaches about 10 ft"))
    }

    @Test func everySpeciesAndSeasonGetsSpots() throws {
        // Regression: a calm day, or a target depth with none of the
        // preferred structure, used to return no spots at all.
        let contours = [
            DepthContour(depthFeet: 10, points: coords([(-800, -800), (800, -800), (800, 800), (-800, 800), (-800, -800)])),
            DepthContour(depthFeet: 20, points: coords([(-300, -300), (300, -300), (300, 300), (-300, 300), (-300, -300)]))
        ]
        for species in LakeCardModel.speciesOptions {
            for season in Season.allCases {
                for lakeContours in [[], contours] {
                    let result = SpotRecommender.recommend(
                        rings: squareLake, contours: lakeContours,
                        conditions: conditions(species: species, season: season))
                    #expect(result?.spots.isEmpty == false, "\(species), \(season), contours: \(lakeContours.count)")
                }
            }
        }
    }

    @Test func speciesNamesMapToGroups() {
        #expect(SpeciesGroup(species: "Largemouth Bass") == .largemouth)
        #expect(SpeciesGroup(species: "Northern Pike") == .pike)
        #expect(SpeciesGroup(species: "Panfish") == .panfish)
        #expect(SpeciesGroup(species: "Carp") == .general)
    }

    @Test func seasonsFlipInTheSouthernHemisphere() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let october = calendar.date(from: DateComponents(year: 2026, month: 10, day: 15))!
        #expect(Season(date: october, latitude: 43, calendar: calendar) == .fall)
        #expect(Season(date: october, latitude: -33, calendar: calendar) == .spring)
    }
}
