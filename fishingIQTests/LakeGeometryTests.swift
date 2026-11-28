import Testing
import CoreLocation
@testable import fishingIQ

/// Builds lon/lat rings from shapes described in meters, so tests can use
/// simple numbers. Origin is near Pewaukee, WI.
private func rings(_ shapes: [[(Double, Double)]]) -> [[CLLocationCoordinate2D]] {
    let projection = LocalProjection(origin: CLLocationCoordinate2D(latitude: 43.08, longitude: -88.29))
    return shapes.map { shape in
        shape.map { projection.unproject(PlanarPoint(x: $0.0, y: $0.1)) }
    }
}

private func isOnWater(_ coordinate: CLLocationCoordinate2D, _ rings: [[CLLocationCoordinate2D]]) -> Bool {
    let projection = LocalProjection(around: rings)
    guard let polygon = LakeGeometry.waterPolygon(fromRings: rings, projection: projection) else { return false }
    return polygon.contains(projection.project(coordinate))
}

struct LakeGeometryTests {

    @Test func pinLandsInsideACrescentLake() throws {
        // A C-shaped lake: averaging its outline points lands on the land
        // inside the curve, which is how pins ended up off the water.
        let crescent = rings([[
            (0, 0), (1000, 0), (1000, 200), (200, 200), (200, 800),
            (1000, 800), (1000, 1000), (0, 1000)
        ]])
        let pin = try #require(LakeGeometry.interiorPoint(ofRings: crescent))
        #expect(isOnWater(pin, crescent))

        let projection = LocalProjection(around: crescent)
        let mean = PlanarPoint(
            x: crescent[0].map { projection.project($0).x }.reduce(0, +) / Double(crescent[0].count),
            y: crescent[0].map { projection.project($0).y }.reduce(0, +) / Double(crescent[0].count)
        )
        let polygon = try #require(LakeGeometry.waterPolygon(fromRings: crescent, projection: projection))
        #expect(!polygon.contains(mean), "The old averaged pin should be on land for this shape")
    }

    @Test func pinAvoidsAnIslandInTheMiddle() throws {
        let lakeWithIsland = rings([
            [(0, 0), (1000, 0), (1000, 1000), (0, 1000)],
            [(350, 350), (650, 350), (650, 650), (350, 650)]
        ])
        let pin = try #require(LakeGeometry.interiorPoint(ofRings: lakeWithIsland))
        #expect(isOnWater(pin, lakeWithIsland))
    }

    @Test func pinUsesTheLargestPieceOfAMultiPartLake() throws {
        let twoPieces = rings([
            [(0, 0), (50, 0), (50, 50), (0, 50)],
            [(500, 0), (1500, 0), (1500, 1000), (500, 1000)]
        ])
        let pin = try #require(LakeGeometry.interiorPoint(ofRings: twoPieces))
        let projection = LocalProjection(around: twoPieces)
        #expect(projection.project(pin).x > 400)
    }

    @Test func compassBearingsAndDifferences() {
        #expect(PlanarPoint(x: 0, y: 1).bearingDegrees == 0)
        #expect(abs(PlanarPoint(x: 1, y: 0).bearingDegrees - 90) < 0.001)
        #expect(LakeGeometry.bearingDifference(350, 10) == 20)
        #expect(LakeGeometry.bearingDifference(90, 270) == 180)
    }

    @Test func displayNameDropsUSGSCodeNumbers() {
        #expect(USGSWaterbodyAPI.displayName("Pewaukee Lake 27.6") == "Pewaukee Lake")
        #expect(USGSWaterbodyAPI.displayName("Okauchee Lake 85") == "Okauchee Lake")
        #expect(USGSWaterbodyAPI.displayName("Lake Minnetonka") == "Lake Minnetonka")
        #expect(USGSWaterbodyAPI.displayName("  ") == nil)
    }
}
