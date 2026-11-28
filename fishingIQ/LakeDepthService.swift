import Foundation
import CoreLocation

/// One depth contour line: every point on it is `depthFeet` deep.
nonisolated struct DepthContour: Equatable {
    let depthFeet: Double
    let points: [CLLocationCoordinate2D]

    static func == (lhs: DepthContour, rhs: DepthContour) -> Bool {
        lhs.depthFeet == rhs.depthFeet
            && lhs.points.count == rhs.points.count
            && zip(lhs.points, rhs.points).allSatisfy {
                $0.latitude == $1.latitude && $0.longitude == $1.longitude
            }
    }
}

/// Where a lake's depth information comes from.
nonisolated enum DepthSource: Equatable {
    /// Minnesota DNR lake bathymetric contours (real depth values).
    case minnesotaContours
    /// Michigan Institute for Fisheries Research lake contours (real depth values).
    case michiganContours
    /// Waukesha County scanned DNR lake maps. A picture only: no depth values.
    case waukeshaImage
    case none

    var hasDepthValues: Bool {
        self == .minnesotaContours || self == .michiganContours
    }

    var badgeText: String {
        switch self {
        case .minnesotaContours: return "Depth contours · Minnesota DNR"
        case .michiganContours: return "Depth contours · Michigan IFR"
        case .waukeshaImage: return "Depth map picture · Waukesha County"
        case .none: return "No depth data for this lake"
        }
    }
}

nonisolated struct LakeDepthInfo: Equatable {
    let source: DepthSource
    let contours: [DepthContour]

    static let none = LakeDepthInfo(source: .none, contours: [])

    var maxDepthFeet: Double? { contours.map(\.depthFeet).max() }
}

/// Finds depth data for a lake. Only Minnesota and Michigan publish lake
/// depth contours the app can read; for Waukesha County, Wisconsin, only
/// scanned paper maps exist, which can be shown but not measured.
actor LakeDepthService {
    static let shared = LakeDepthService()

    private var cache: [String: LakeDepthInfo] = [:]

    private let minnesotaContours = URL(
        string: "https://enterprise.gisdata.mn.gov/aghost/rest/services/us_mn_state_dnr/water_lake_bathymetry/MapServer/0/query"
    )!
    private let michiganContours = URL(
        string: "https://arcgis-server.lsa.umich.edu/arcgis/rest/services/IFR/mi_lakemaps/MapServer/2/query"
    )!
    static let waukeshaImageServer = URL(
        string: "https://gis.waukeshacounty.gov/image/rest/services/RASTER/WaukeshaBathymetry/ImageServer"
    )!

    func depthInfo(lakeID: String, rings: [[CLLocationCoordinate2D]]) async throws -> LakeDepthInfo {
        if let cached = cache[lakeID] { return cached }

        let points = rings.flatMap { $0 }
        guard let envelope = ArcGISClient.envelope(around: points, padding: 0.001),
              let center = LakeGeometry.interiorPoint(ofRings: rings) else { return .none }

        var info = LakeDepthInfo.none
        if Self.inMinnesota(center) {
            let contours = try await fetchMinnesota(envelope: envelope, rings: rings)
            if !contours.isEmpty { info = LakeDepthInfo(source: .minnesotaContours, contours: contours) }
        }
        if info.source == .none, Self.inMichigan(center) {
            let contours = try await fetchMichigan(envelope: envelope, rings: rings)
            if !contours.isEmpty { info = LakeDepthInfo(source: .michiganContours, contours: contours) }
        }
        if info.source == .none, Self.inWaukeshaCounty(center),
           try await waukeshaHasMap(envelope: envelope) {
            info = LakeDepthInfo(source: .waukeshaImage, contours: [])
        }

        cache[lakeID] = info
        return info
    }

    // MARK: - Coverage areas (rough boxes; a query confirms actual coverage)

    static func inMinnesota(_ c: CLLocationCoordinate2D) -> Bool {
        (43.49...49.39).contains(c.latitude) && (-97.24 ... -89.48).contains(c.longitude)
    }

    static func inMichigan(_ c: CLLocationCoordinate2D) -> Bool {
        let lower = (41.69...45.85).contains(c.latitude) && (-86.95 ... -82.40).contains(c.longitude)
        let upper = (45.08...47.50).contains(c.latitude) && (-90.42 ... -83.40).contains(c.longitude)
        return lower || upper
    }

    static func inWaukeshaCounty(_ c: CLLocationCoordinate2D) -> Bool {
        (42.84...43.20).contains(c.latitude) && (-88.55 ... -88.06).contains(c.longitude)
    }

    // MARK: - Minnesota DNR

    private struct MinnesotaAttributes: Decodable {
        let abs_depth: Double?
    }

    private func fetchMinnesota(envelope: String, rings: [[CLLocationCoordinate2D]]) async throws -> [DepthContour] {
        let features = try await ArcGISClient.query(
            minnesotaContours,
            items: Self.envelopeItems(envelope) + [
                URLQueryItem(name: "outFields", value: "abs_depth"),
                URLQueryItem(name: "returnGeometry", value: "true"),
                URLQueryItem(name: "maxAllowableOffset", value: "0.00002")
            ],
            attributes: MinnesotaAttributes.self,
            timeout: 30,
            pageSize: 2_000
        )
        let contours = features.flatMap { feature -> [DepthContour] in
            guard let depth = feature.attributes.abs_depth, depth > 0 else { return [] }
            return (feature.geometry?.polylinePaths ?? []).map { DepthContour(depthFeet: depth, points: $0) }
        }
        return Self.keepInside(contours, rings: rings)
    }

    // MARK: - Michigan IFR

    private struct MichiganAttributes: Decodable {
        let Min_Depth: Double?
        let Max_Depth: Double?
    }

    private func fetchMichigan(envelope: String, rings: [[CLLocationCoordinate2D]]) async throws -> [DepthContour] {
        let features = try await ArcGISClient.query(
            michiganContours,
            items: Self.envelopeItems(envelope) + [
                URLQueryItem(name: "outFields", value: "Min_Depth,Max_Depth"),
                URLQueryItem(name: "returnGeometry", value: "true"),
                URLQueryItem(name: "maxAllowableOffset", value: "0.00002")
            ],
            attributes: MichiganAttributes.self,
            timeout: 30,
            pageSize: 2_000
        )
        let contours = features.flatMap { feature -> [DepthContour] in
            // Each line separates two depth bands; it sits at the shallower one.
            guard let depth = feature.attributes.Min_Depth ?? feature.attributes.Max_Depth, depth > 0 else { return [] }
            return (feature.geometry?.polylinePaths ?? []).map { DepthContour(depthFeet: depth, points: $0) }
        }
        return Self.keepInside(contours, rings: rings)
    }

    // MARK: - Waukesha County scanned maps

    private struct WaukeshaRasterAttributes: Decodable {
        let Category: Int?
    }

    /// Category 1 rasters are the scanned lake maps; category 2 are overviews.
    private func waukeshaHasMap(envelope: String) async throws -> Bool {
        let features = try await ArcGISClient.query(
            Self.waukeshaImageServer.appendingPathComponent("query"),
            items: Self.envelopeItems(envelope) + [
                URLQueryItem(name: "where", value: "Category = 1"),
                URLQueryItem(name: "outFields", value: "Category"),
                URLQueryItem(name: "returnGeometry", value: "false")
            ],
            attributes: WaukeshaRasterAttributes.self,
            timeout: 40
        )
        return !features.isEmpty
    }

    // MARK: - Helpers

    private static func envelopeItems(_ envelope: String) -> [URLQueryItem] {
        [
            URLQueryItem(name: "geometry", value: envelope),
            URLQueryItem(name: "geometryType", value: "esriGeometryEnvelope"),
            URLQueryItem(name: "inSR", value: "4326"),
            URLQueryItem(name: "spatialRel", value: "esriSpatialRelIntersects")
        ]
    }

    /// The envelope query also returns contours from neighboring lakes; keep
    /// only contours whose middle point is on this lake's water.
    private static func keepInside(_ contours: [DepthContour], rings: [[CLLocationCoordinate2D]]) -> [DepthContour] {
        let projection = LocalProjection(around: rings)
        guard let polygon = LakeGeometry.waterPolygon(fromRings: rings, projection: projection) else { return [] }
        return contours.filter { contour in
            guard contour.points.count >= 2 else { return false }
            let middle = contour.points[contour.points.count / 2]
            return LakeGeometry.ringContains(polygon.shore, projection.project(middle))
        }
    }
}
