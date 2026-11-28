import Foundation
import CoreLocation

/// Shared access to the nationwide USGS 3D Hydrography Program (3DHP)
/// waterbody layer. Used by the Lakes map (`USGSWaterbodyService`), the
/// catch-log lake search (`CatchWaterbodySearchService`) and the lake card.
nonisolated enum USGSWaterbodyAPI {
    static let endpoint = URL(
        string: "https://3dhp.nationalmap.gov/arcgis/rest/services/usgs_3dhp_all/MapServer/60/query"
    )!

    // USGS 3DHP featuretype: 3 = lake, 1 = river, 4 = ocean/Great Lakes.
    // Type 4 is restricted to the five named Great Lakes to avoid coastal
    // ocean polygons appearing as thousands of separate lakes.
    static let greatLakesClause = "(featuretype = 4 AND gnisidlabel IN ('Lake Superior','Lake Michigan','Lake Huron','Lake Erie','Lake Ontario'))"

    /// Many small unnamed USGS "lakes" are stormwater basins or farm ponds,
    /// some of which no longer exist. Hide unnamed waterbodies under about
    /// 2.5 acres unless the user asks for small lakes.
    static let hideTinyUnnamedClause = "(gnisidlabel IS NOT NULL OR areasqkm >= 0.01)"

    struct Attributes: Decodable {
        let id3dhp: String?
        let gnisidlabel: String?
        let featuretypelabel: String?
        let featuretype: Int?
        let areasqkm: Double?
    }

    typealias Feature = ArcGISClient.Feature<Attributes>

    /// Runs a query against the waterbody layer. Pass only the
    /// query-specific items (where clause, geometry filter, sorting, limit).
    static func query(
        _ queryItems: [URLQueryItem],
        timeout: TimeInterval
    ) async throws -> [Feature] {
        try await ArcGISClient.query(
            endpoint,
            items: queryItems + [
                URLQueryItem(name: "outFields", value: "id3dhp,gnisidlabel,featuretypelabel,featuretype,areasqkm"),
                URLQueryItem(name: "returnGeometry", value: "true")
            ],
            attributes: Attributes.self,
            timeout: timeout
        )
    }

    /// Full-detail outline of one waterbody, for depth overlays and spot
    /// recommendations (the map query simplifies outlines to the zoom level).
    static func outline(id: String) async throws -> [[CLLocationCoordinate2D]] {
        let escaped = id.replacingOccurrences(of: "'", with: "''")
        let features = try await query([
            URLQueryItem(name: "where", value: "id3dhp = '\(escaped)'"),
            URLQueryItem(name: "maxAllowableOffset", value: "0.00001")
        ], timeout: 30)
        return features.first?.geometry?.polygonRings ?? []
    }

    /// Some USGS names end in a code number ("Pewaukee Lake 27.6",
    /// "Okauchee Lake 85"). Drop it for display.
    static func displayName(_ raw: String?) -> String? {
        guard var name = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        if let range = name.range(of: #"\s+\d+(\.\d+)?$"#, options: .regularExpression),
           name[..<range.lowerBound].contains(where: \.isLetter) {
            name.removeSubrange(range)
        }
        return name
    }

    /// A point on the water, as far from shore as possible. See
    /// `LakeGeometry.poleOfInaccessibility` for why this replaces averaging
    /// the outline's points.
    static func pinCoordinate(for feature: Feature) -> CLLocationCoordinate2D? {
        guard let rings = feature.geometry?.polygonRings, !rings.isEmpty else { return nil }
        return LakeGeometry.interiorPoint(ofRings: rings)
    }
}

nonisolated extension ArcGISClient.Feature where Attributes == USGSWaterbodyAPI.Attributes {
    /// The main shoreline (largest ring), for drawing or previews.
    var outerBoundary: [CLLocationCoordinate2D] {
        let rings = geometry?.polygonRings ?? []
        let projection = LocalProjection(around: rings)
        return rings.max { lhs, rhs in
            abs(LakeGeometry.signedArea(lhs.map(projection.project)))
                < abs(LakeGeometry.signedArea(rhs.map(projection.project)))
        } ?? []
    }
}
