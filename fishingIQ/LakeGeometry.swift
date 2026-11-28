import Foundation
import CoreLocation

// Geometry helpers for lake outlines and depth contours.
// Everything here is plain math (no UI, no networking) so it can be unit tested.

/// A point in meters on a flat local projection centered near a lake.
/// Lakes are small enough that an equirectangular projection is accurate
/// to well under a meter, which keeps distance and angle math simple.
nonisolated struct PlanarPoint: Equatable {
    var x: Double
    var y: Double

    static func - (lhs: PlanarPoint, rhs: PlanarPoint) -> PlanarPoint {
        PlanarPoint(x: lhs.x - rhs.x, y: lhs.y - rhs.y)
    }

    static func + (lhs: PlanarPoint, rhs: PlanarPoint) -> PlanarPoint {
        PlanarPoint(x: lhs.x + rhs.x, y: lhs.y + rhs.y)
    }

    static func * (lhs: PlanarPoint, scale: Double) -> PlanarPoint {
        PlanarPoint(x: lhs.x * scale, y: lhs.y * scale)
    }

    var length: Double { (x * x + y * y).squareRoot() }

    func distance(to other: PlanarPoint) -> Double { (self - other).length }

    /// Compass bearing of this vector in degrees (0 = north, 90 = east).
    var bearingDegrees: Double {
        let degrees = atan2(x, y) * 180 / .pi
        return degrees < 0 ? degrees + 360 : degrees
    }
}

nonisolated struct LocalProjection {
    let origin: CLLocationCoordinate2D
    private let metersPerDegreeLatitude = 110_540.0
    private let metersPerDegreeLongitude: Double

    init(origin: CLLocationCoordinate2D) {
        self.origin = origin
        metersPerDegreeLongitude = 111_320.0 * cos(origin.latitude * .pi / 180)
    }

    init(around rings: [[CLLocationCoordinate2D]]) {
        let points = rings.flatMap { $0 }
        let latitude = points.isEmpty ? 0 : points.map(\.latitude).reduce(0, +) / Double(points.count)
        let longitude = points.isEmpty ? 0 : points.map(\.longitude).reduce(0, +) / Double(points.count)
        self.init(origin: CLLocationCoordinate2D(latitude: latitude, longitude: longitude))
    }

    func project(_ coordinate: CLLocationCoordinate2D) -> PlanarPoint {
        PlanarPoint(
            x: (coordinate.longitude - origin.longitude) * metersPerDegreeLongitude,
            y: (coordinate.latitude - origin.latitude) * metersPerDegreeLatitude
        )
    }

    func unproject(_ point: PlanarPoint) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(
            latitude: origin.latitude + point.y / metersPerDegreeLatitude,
            longitude: origin.longitude + point.x / metersPerDegreeLongitude
        )
    }
}

/// A lake (or river) surface: one outer shoreline plus any islands.
nonisolated struct WaterPolygon {
    /// Outer shoreline, not closed (first point is not repeated at the end).
    let shore: [PlanarPoint]
    /// Island shorelines inside the lake (land).
    let islands: [[PlanarPoint]]

    var rings: [[PlanarPoint]] { [shore] + islands }

    /// True when the point is on water: inside the shoreline and not on an island.
    func contains(_ point: PlanarPoint) -> Bool {
        guard LakeGeometry.ringContains(shore, point) else { return false }
        return !islands.contains { LakeGeometry.ringContains($0, point) }
    }

    /// Distance from the point to the nearest shoreline or island edge.
    func distanceToShore(_ point: PlanarPoint) -> Double {
        rings.map { LakeGeometry.distance(from: point, toRing: $0) }.min() ?? .infinity
    }

    var area: Double {
        abs(LakeGeometry.signedArea(shore)) - islands.map { abs(LakeGeometry.signedArea($0)) }.reduce(0, +)
    }

    var perimeter: Double { LakeGeometry.length(of: shore, closed: true) }
}

nonisolated enum LakeGeometry {

    // MARK: - Building a water polygon from ArcGIS rings

    /// ArcGIS polygons can hold several outer rings (separate pieces) and
    /// holes (islands). This keeps the largest piece, which is the main body
    /// of water, plus the islands that sit inside it.
    static func waterPolygon(
        fromRings rings: [[CLLocationCoordinate2D]],
        projection: LocalProjection
    ) -> WaterPolygon? {
        let projected = rings
            .map { ring in openRing(ring.map(projection.project)) }
            .filter { $0.count >= 3 }
        guard let largest = projected.max(by: { abs(signedArea($0)) < abs(signedArea($1)) }) else {
            return nil
        }
        let islands = projected.filter { ring in
            ring != largest
                && abs(signedArea(ring)) < abs(signedArea(largest))
                && ringContains(largest, ring[0])
        }
        return WaterPolygon(shore: largest, islands: islands)
    }

    /// A point guaranteed to be on the water, as far from shore as possible.
    /// Falls back to nil only for degenerate shapes.
    static func interiorPoint(
        ofRings rings: [[CLLocationCoordinate2D]]
    ) -> CLLocationCoordinate2D? {
        let projection = LocalProjection(around: rings)
        guard let polygon = waterPolygon(fromRings: rings, projection: projection),
              let point = poleOfInaccessibility(polygon) else { return nil }
        let coordinate = projection.unproject(point)
        return CLLocationCoordinate2DIsValid(coordinate) ? coordinate : nil
    }

    // MARK: - Pole of inaccessibility (polylabel)

    /// The point inside the polygon farthest from any edge, found with the
    /// grid-refinement algorithm from Mapbox's polylabel. Unlike an average
    /// of the outline's points, it always lands on the water, even for
    /// crescent, U-shaped or river-shaped polygons.
    static func poleOfInaccessibility(
        _ polygon: WaterPolygon,
        precisionMeters: Double = 1
    ) -> PlanarPoint? {
        let xs = polygon.shore.map(\.x)
        let ys = polygon.shore.map(\.y)
        guard let minX = xs.min(), let maxX = xs.max(),
              let minY = ys.min(), let maxY = ys.max() else { return nil }

        let width = maxX - minX
        let height = maxY - minY
        let cellSize = min(width, height)
        guard cellSize > 0 else { return polygon.shore.first }

        func signedDistance(_ point: PlanarPoint) -> Double {
            let distance = polygon.distanceToShore(point)
            return polygon.contains(point) ? distance : -distance
        }

        struct Cell {
            let center: PlanarPoint
            let half: Double
            let distance: Double
            var potential: Double { distance + half * 2.squareRoot() }
        }

        func makeCell(_ center: PlanarPoint, _ half: Double) -> Cell {
            Cell(center: center, half: half, distance: signedDistance(center))
        }

        var queue = MaxHeap<Cell> { $0.potential < $1.potential }
        var half = cellSize / 2
        var x = minX
        while x < maxX {
            var y = minY
            while y < maxY {
                queue.push(makeCell(PlanarPoint(x: x + half, y: y + half), half))
                y += cellSize
            }
            x += cellSize
        }

        var best = makeCell(centroid(of: polygon.shore), 0)
        let boxCenter = makeCell(PlanarPoint(x: minX + width / 2, y: minY + height / 2), 0)
        if boxCenter.distance > best.distance { best = boxCenter }

        let precision = max(precisionMeters, cellSize / 1_000)
        var iterations = 0
        while let cell = queue.pop(), iterations < 20_000 {
            iterations += 1

            if cell.distance > best.distance { best = cell }
            if cell.potential - best.distance <= precision { continue }

            half = cell.half / 2
            for dx in [-half, half] {
                for dy in [-half, half] {
                    queue.push(makeCell(PlanarPoint(x: cell.center.x + dx, y: cell.center.y + dy), half))
                }
            }
        }

        return best.distance > 0 ? best.center : nil
    }

    // MARK: - Ring math

    static func openRing(_ ring: [PlanarPoint]) -> [PlanarPoint] {
        guard ring.count > 1, let first = ring.first, let last = ring.last,
              first.distance(to: last) < 0.01 else { return ring }
        return Array(ring.dropLast())
    }

    /// Shoelace area; positive for counter-clockwise rings.
    static func signedArea(_ ring: [PlanarPoint]) -> Double {
        guard ring.count >= 3 else { return 0 }
        var sum = 0.0
        for index in ring.indices {
            let a = ring[index]
            let b = ring[(index + 1) % ring.count]
            sum += a.x * b.y - b.x * a.y
        }
        return sum / 2
    }

    static func centroid(of ring: [PlanarPoint]) -> PlanarPoint {
        let area = signedArea(ring)
        guard abs(area) > 1e-9 else {
            let count = Double(max(ring.count, 1))
            return PlanarPoint(x: ring.map(\.x).reduce(0, +) / count, y: ring.map(\.y).reduce(0, +) / count)
        }
        var cx = 0.0
        var cy = 0.0
        for index in ring.indices {
            let a = ring[index]
            let b = ring[(index + 1) % ring.count]
            let cross = a.x * b.y - b.x * a.y
            cx += (a.x + b.x) * cross
            cy += (a.y + b.y) * cross
        }
        return PlanarPoint(x: cx / (6 * area), y: cy / (6 * area))
    }

    /// Even-odd ray casting test.
    static func ringContains(_ ring: [PlanarPoint], _ point: PlanarPoint) -> Bool {
        var inside = false
        var j = ring.count - 1
        for i in ring.indices {
            let a = ring[i]
            let b = ring[j]
            if (a.y > point.y) != (b.y > point.y),
               point.x < (b.x - a.x) * (point.y - a.y) / (b.y - a.y) + a.x {
                inside.toggle()
            }
            j = i
        }
        return inside
    }

    static func distance(from point: PlanarPoint, toSegment a: PlanarPoint, _ b: PlanarPoint) -> Double {
        let ab = b - a
        let lengthSquared = ab.x * ab.x + ab.y * ab.y
        guard lengthSquared > 0 else { return point.distance(to: a) }
        let t = max(0, min(1, ((point.x - a.x) * ab.x + (point.y - a.y) * ab.y) / lengthSquared))
        return point.distance(to: a + ab * t)
    }

    static func distance(from point: PlanarPoint, toRing ring: [PlanarPoint]) -> Double {
        guard ring.count > 1 else { return ring.first.map { point.distance(to: $0) } ?? .infinity }
        var best = Double.infinity
        for index in ring.indices {
            best = min(best, distance(from: point, toSegment: ring[index], ring[(index + 1) % ring.count]))
        }
        return best
    }

    static func distance(from point: PlanarPoint, toPath path: [PlanarPoint]) -> Double {
        guard path.count > 1 else { return path.first.map { point.distance(to: $0) } ?? .infinity }
        var best = Double.infinity
        for index in 0..<(path.count - 1) {
            best = min(best, distance(from: point, toSegment: path[index], path[index + 1]))
        }
        return best
    }

    static func length(of path: [PlanarPoint], closed: Bool) -> Double {
        guard path.count > 1 else { return 0 }
        var total = 0.0
        for index in 0..<(path.count - 1) { total += path[index].distance(to: path[index + 1]) }
        if closed, let first = path.first, let last = path.last { total += last.distance(to: first) }
        return total
    }

    /// Points every `spacing` meters along a path (or closed ring).
    static func resample(_ path: [PlanarPoint], spacing: Double, closed: Bool) -> [PlanarPoint] {
        guard path.count > 1, spacing > 0 else { return path }
        let points = closed ? path + [path[0]] : path
        var result: [PlanarPoint] = [points[0]]
        var carried = 0.0
        for index in 0..<(points.count - 1) {
            let a = points[index]
            let b = points[index + 1]
            let segment = a.distance(to: b)
            guard segment > 0 else { continue }
            var position = spacing - carried
            while position <= segment {
                result.append(a + (b - a) * (position / segment))
                position += spacing
            }
            carried = segment - (position - spacing)
        }
        if closed, result.count > 1, let first = result.first, let last = result.last,
           first.distance(to: last) < spacing / 2 {
            result.removeLast()
        }
        return result
    }

    /// Signed turn in degrees at `index`, measured between the points
    /// `reach` samples before and after. Positive is a left turn.
    static func turnAngle(in samples: [PlanarPoint], at index: Int, reach: Int, closed: Bool) -> Double {
        let count = samples.count
        guard count >= 3, reach >= 1 else { return 0 }
        let previousIndex = closed ? (index - reach + count * 4) % count : max(0, index - reach)
        let nextIndex = closed ? (index + reach) % count : min(count - 1, index + reach)
        guard previousIndex != index, nextIndex != index else { return 0 }
        let incoming = samples[index] - samples[previousIndex]
        let outgoing = samples[nextIndex] - samples[index]
        guard incoming.length > 0, outgoing.length > 0 else { return 0 }
        let cross = incoming.x * outgoing.y - incoming.y * outgoing.x
        let dot = incoming.x * outgoing.x + incoming.y * outgoing.y
        return atan2(cross, dot) * 180 / .pi
    }

    /// Smallest difference between two compass bearings, 0...180.
    static func bearingDifference(_ a: Double, _ b: Double) -> Double {
        let difference = abs(a - b).truncatingRemainder(dividingBy: 360)
        return difference > 180 ? 360 - difference : difference
    }
}

/// Minimal binary max-heap used by the pole-of-inaccessibility search.
nonisolated struct MaxHeap<Element> {
    private var items: [Element] = []
    private let isLower: (Element, Element) -> Bool

    init(isLower: @escaping (Element, Element) -> Bool) {
        self.isLower = isLower
    }

    var isEmpty: Bool { items.isEmpty }

    mutating func push(_ element: Element) {
        items.append(element)
        var child = items.count - 1
        while child > 0 {
            let parent = (child - 1) / 2
            guard isLower(items[parent], items[child]) else { break }
            items.swapAt(parent, child)
            child = parent
        }
    }

    mutating func pop() -> Element? {
        guard !items.isEmpty else { return nil }
        items.swapAt(0, items.count - 1)
        let top = items.removeLast()
        var parent = 0
        while true {
            let left = parent * 2 + 1
            let right = left + 1
            var largest = parent
            if left < items.count, isLower(items[largest], items[left]) { largest = left }
            if right < items.count, isLower(items[largest], items[right]) { largest = right }
            guard largest != parent else { break }
            items.swapAt(parent, largest)
            parent = largest
        }
        return top
    }
}
