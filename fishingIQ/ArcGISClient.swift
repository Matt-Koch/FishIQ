import Foundation
import CoreLocation

/// Small client for ArcGIS REST "query" endpoints, shared by the USGS
/// waterbody layer and the state lake-depth contour layers.
nonisolated enum ArcGISClient {

    struct Feature<Attributes: Decodable>: Decodable {
        let attributes: Attributes
        let geometry: Geometry?
    }

    /// Polygons come back as `rings`, polylines as `paths`; both are lists
    /// of [longitude, latitude] pairs when `outSR=4326`.
    struct Geometry: Decodable {
        let rings: [[[Double]]]?
        let paths: [[[Double]]]?

        var polygonRings: [[CLLocationCoordinate2D]] { (rings ?? []).map(Self.coordinates) }
        var polylinePaths: [[CLLocationCoordinate2D]] { (paths ?? []).map(Self.coordinates) }

        private static func coordinates(_ points: [[Double]]) -> [CLLocationCoordinate2D] {
            points.compactMap { point in
                guard point.count >= 2 else { return nil }
                let coordinate = CLLocationCoordinate2D(latitude: point[1], longitude: point[0])
                return CLLocationCoordinate2DIsValid(coordinate) ? coordinate : nil
            }
        }
    }

    private struct Response<Attributes: Decodable>: Decodable {
        let features: [Feature<Attributes>]?
        let exceededTransferLimit: Bool?
        let error: ServiceError?
    }

    private struct ServiceError: Decodable {
        let code: Int
        let message: String
    }

    /// Runs a query, adding `outSR=4326` and `f=json`. When `pageSize` is
    /// set, follows `exceededTransferLimit` with `resultOffset` until all
    /// features are fetched or `maxFeatures` is reached.
    static func query<Attributes: Decodable>(
        _ endpoint: URL,
        items: [URLQueryItem],
        attributes: Attributes.Type,
        timeout: TimeInterval = 25,
        pageSize: Int? = nil,
        maxFeatures: Int = 10_000
    ) async throws -> [Feature<Attributes>] {
        var all: [Feature<Attributes>] = []
        var offset = 0

        while true {
            var pageItems = items + [
                URLQueryItem(name: "outSR", value: "4326"),
                URLQueryItem(name: "f", value: "json")
            ]
            if let pageSize {
                pageItems += [
                    URLQueryItem(name: "resultOffset", value: String(offset)),
                    URLQueryItem(name: "resultRecordCount", value: String(pageSize))
                ]
            }

            let page: Response<Attributes> = try await fetch(endpoint, items: pageItems, timeout: timeout)
            let features = page.features ?? []
            all += features
            offset += features.count

            guard pageSize != nil,
                  page.exceededTransferLimit == true,
                  !features.isEmpty,
                  all.count < maxFeatures else { break }
            try Task.checkCancellation()
        }
        return all
    }

    private static func fetch<Attributes: Decodable>(
        _ endpoint: URL,
        items: [URLQueryItem],
        timeout: TimeInterval
    ) async throws -> Response<Attributes> {
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = items
        guard let url = components.url else { throw URLError(.badURL) }

        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }

        let decoded = try JSONDecoder().decode(Response<Attributes>.self, from: data)
        if let serviceError = decoded.error {
            throw NSError(
                domain: "FishIQ.ArcGISClient",
                code: serviceError.code,
                userInfo: [NSLocalizedDescriptionKey: serviceError.message]
            )
        }
        return decoded
    }

    /// "minLon,minLat,maxLon,maxLat" envelope around a set of coordinates.
    static func envelope(around coordinates: [CLLocationCoordinate2D], padding: Double = 0) -> String? {
        guard let minLat = coordinates.map(\.latitude).min(),
              let maxLat = coordinates.map(\.latitude).max(),
              let minLon = coordinates.map(\.longitude).min(),
              let maxLon = coordinates.map(\.longitude).max() else { return nil }
        return "\(minLon - padding),\(minLat - padding),\(maxLon + padding),\(maxLat + padding)"
    }
}
