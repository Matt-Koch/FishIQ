
import SwiftUI
import MapKit
import MapLibre

/// What to draw on top of the basemap for the selected lake.
enum DepthOverlay: Equatable {
    case none
    /// Depth contour lines with depth labels (Minnesota, Michigan).
    case contours(lakeID: String, contours: [DepthContour])
    /// Waukesha County scanned lake maps, as map tiles.
    case waukeshaImage

    var id: String {
        switch self {
        case .none: return "none"
        case .contours(let lakeID, let contours): return "contours-\(lakeID)-\(contours.count)"
        case .waukeshaImage: return "waukesha"
        }
    }

    // Compare by identity rather than every contour point.
    static func == (lhs: DepthOverlay, rhs: DepthOverlay) -> Bool { lhs.id == rhs.id }
}

/// Asks the map to frame a set of points inside `padding`, in points from
/// the map view's edges, leaving room for controls drawn over the map.
struct MapFitRequest: Equatable {
    let id: Int
    let coordinates: [CLLocationCoordinate2D]
    let padding: UIEdgeInsets

    static func == (lhs: MapFitRequest, rhs: MapFitRequest) -> Bool { lhs.id == rhs.id }
}

struct FishIQMapView: UIViewRepresentable {
    @Binding var region: MKCoordinateRegion

    let annotations: [LakeMapPin]
    let style: MapTilerConfig.Style
    var overlay: DepthOverlay = .none
    var fitRequest: MapFitRequest?
    var onSelect: ((LakeMapPin) -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> MLNMapView {
        let mapView = MLNMapView(
            frame: .zero,
            styleURL: MapTilerConfig.styleURL(for: style)
        )

        mapView.delegate = context.coordinator
        mapView.showsUserLocation = true
        mapView.showsCompassView = true
        mapView.showsScale = true
        mapView.showsAttributionButton = true
        mapView.showsLogoView = true

        // The map has no size yet, so a zoom level can't be worked out from the
        // region here. Center it now; the coordinator applies the full region
        // once the map has loaded and been laid out.
        mapView.setCenter(region.center, animated: false)

        syncAnnotations(on: mapView, coordinator: context.coordinator)

        return mapView
    }

    func updateUIView(_ mapView: MLNMapView, context: Context) {
        context.coordinator.parent = self

        let requestedStyleURL = MapTilerConfig.styleURL(for: style)

        if mapView.styleURL != requestedStyleURL {
            // A new style drops custom layers; the coordinator re-adds the
            // overlay when the new style finishes loading.
            context.coordinator.appliedOverlay = nil
            mapView.styleURL = requestedStyleURL
        } else if let loadedStyle = mapView.style,
                  context.coordinator.appliedOverlay != overlay {
            context.coordinator.apply(overlay, to: loadedStyle)
        }

        if let fitRequest,
           fitRequest.id != context.coordinator.lastFitRequestID,
           context.coordinator.hasAppliedInitialRegion,
           let bounds = Self.bounds(around: fitRequest.coordinates) {
            context.coordinator.lastFitRequestID = fitRequest.id
            let padding = fitRequest.padding
            // While the camera animates, the region binding still holds the
            // old area; without this flag the next SwiftUI update would see
            // the difference and snap the map back, cancelling the fit.
            context.coordinator.isFittingCamera = true
            // The lake's name bubble would sit on top of the spots.
            for annotation in mapView.selectedAnnotations {
                mapView.deselectAnnotation(annotation, animated: false)
            }
            mapView.setVisibleCoordinateBounds(bounds, edgePadding: padding, animated: true) { [weak coordinator = context.coordinator] in
                coordinator?.isFittingCamera = false
            }
        } else if context.coordinator.hasAppliedInitialRegion,
           !context.coordinator.isFittingCamera,
           Self.regionNeedsUpdate(mapView, target: region) {
            mapView.setCenter(
                region.center,
                zoomLevel: Self.zoomLevel(
                    for: region,
                    mapWidth: mapView.bounds.width
                ),
                animated: true
            )
        }

        syncAnnotations(on: mapView, coordinator: context.coordinator)
    }

    private func syncAnnotations(
        on mapView: MLNMapView,
        coordinator: Coordinator
    ) {
        let wantedIDs = Set(annotations.map(\.id))

        let existing = (mapView.annotations ?? []).compactMap {
            $0 as? MLNPointAnnotation
        }

        for annotation in existing {
            let objectID = ObjectIdentifier(annotation)

            guard let pinID = coordinator.annotationIDs[objectID] else {
                continue
            }

            if !wantedIDs.contains(pinID) {
                mapView.removeAnnotation(annotation)
                coordinator.annotationIDs.removeValue(forKey: objectID)
            }
        }

        let currentIDs = Set(coordinator.annotationIDs.values)

        // Record pins before adding them: MapLibre can ask for an
        // annotation's view during addAnnotation, and without the ID it fell
        // back to its default red marker.
        coordinator.pinsByID = Dictionary(
            annotations.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        var addedPins = false
        for pin in annotations where !currentIDs.contains(pin.id) {
            let annotation = MLNPointAnnotation()
            annotation.coordinate = pin.coordinate
            annotation.title = pin.spotNumber.map { "Spot \($0)" } ?? pin.name

            coordinator.annotationIDs[ObjectIdentifier(annotation)] = pin.id
            mapView.addAnnotation(annotation)
            addedPins = true
        }

        // New lake pins usually arrive after the map has finished drawing,
        // so check them against the basemap's water once they're placed.
        if addedPins {
            DispatchQueue.main.async { [weak mapView] in
                guard let mapView else { return }
                coordinator.checkBasemapWater(on: mapView)
            }
        }
    }

    private static func bounds(around coordinates: [CLLocationCoordinate2D]) -> MLNCoordinateBounds? {
        guard let minLat = coordinates.map(\.latitude).min(), let maxLat = coordinates.map(\.latitude).max(),
              let minLon = coordinates.map(\.longitude).min(), let maxLon = coordinates.map(\.longitude).max() else { return nil }
        // Keep a sensible minimum size so a single spot isn't zoomed to the max.
        let pad = 0.004
        return MLNCoordinateBounds(
            sw: CLLocationCoordinate2D(latitude: minLat - pad, longitude: minLon - pad),
            ne: CLLocationCoordinate2D(latitude: maxLat + pad, longitude: maxLon + pad)
        )
    }

    private static func zoomLevel(
        for region: MKCoordinateRegion,
        mapWidth: CGFloat
    ) -> Double {
        let width = max(Double(mapWidth), 1)
        let longitudeSpan = max(region.span.longitudeDelta, 0.000001)

        // MapLibre zoom levels are based on 512-point tiles (the world is
        // 512 * 2^zoom points wide). Using 256 here put every update one
        // zoom level too deep, so each region round trip zoomed the map in.
        let zoom = log2((360.0 * width / 512.0) / longitudeSpan)

        return min(max(zoom, 1), 20)
    }

    private static func regionNeedsUpdate(
        _ mapView: MLNMapView,
        target: MKCoordinateRegion
    ) -> Bool {
        abs(mapView.centerCoordinate.latitude - target.center.latitude) > 0.0001 ||
        abs(mapView.centerCoordinate.longitude - target.center.longitude) > 0.0001 ||
        abs(mapView.zoomLevel - zoomLevel(
            for: target,
            mapWidth: mapView.bounds.width
        )) > 0.05
    }

    final class Coordinator: NSObject, MLNMapViewDelegate {
        var parent: FishIQMapView

        var annotationIDs: [ObjectIdentifier: String] = [:]
        var pinsByID: [String: LakeMapPin] = [:]
        var appliedOverlay: DepthOverlay?
        var lastFitRequestID: Int?
        var isFittingCamera = false
        /// Lake pins where the basemap shows no water (see checkBasemapWater).
        var pinsWithoutBasemapWater: Set<String> = []
        /// Lake pins confirmed to have basemap water under them.
        var pinsWithBasemapWater: Set<String> = []

        /// False until the map has a real size and the starting region has
        /// been applied. Until then, region changes from the map are ignored
        /// so the zoomed-out default camera isn't written back to the binding.
        private(set) var hasAppliedInitialRegion = false

        init(parent: FishIQMapView) {
            self.parent = parent
        }

        func mapView(
            _ mapView: MLNMapView,
            didSelect annotation: MLNAnnotation
        ) {
            let objectID = ObjectIdentifier(annotation as AnyObject)

            guard
                let pinID = annotationIDs[objectID],
                var pin = pinsByID[pinID]
            else {
                return
            }

            if pinsWithoutBasemapWater.contains(pinID) {
                pin.basemapShowsWater = false
            } else if pinsWithBasemapWater.contains(pinID) {
                pin.basemapShowsWater = true
            }
            parent.onSelect?(pin)
        }

        func mapView(
            _ mapView: MLNMapView,
            viewFor annotation: MLNAnnotation
        ) -> MLNAnnotationView? {
            let objectID = ObjectIdentifier(annotation as AnyObject)

            guard
                let pinID = annotationIDs[objectID],
                let pin = pinsByID[pinID]
            else {
                return nil
            }

            if let number = pin.spotNumber {
                let identifier = "FishIQSpotPin"
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: identifier)
                    ?? MLNAnnotationView(reuseIdentifier: identifier)
                view.bounds = CGRect(x: 0, y: 0, width: 30, height: 30)
                view.backgroundColor = .systemOrange
                view.layer.cornerRadius = 15
                view.layer.borderWidth = 2
                view.layer.borderColor = UIColor.white.cgColor

                let label = (view.viewWithTag(1) as? UILabel) ?? {
                    let label = UILabel(frame: view.bounds)
                    label.tag = 1
                    label.textAlignment = .center
                    label.font = .systemFont(ofSize: 14, weight: .bold)
                    label.textColor = .white
                    label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                    view.addSubview(label)
                    return label
                }()
                label.text = "\(number)"
                view.accessibilityLabel = "Fishing spot \(number)"
                return view
            }

            if pin.waterbodyID == nil {
                // Search results: a dark dot, so they aren't mistaken for lakes.
                let identifier = "FishIQSearchPin"
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: identifier)
                    ?? MLNAnnotationView(reuseIdentifier: identifier)
                view.bounds = CGRect(x: 0, y: 0, width: 16, height: 16)
                view.backgroundColor = UIColor(white: 0.15, alpha: 1)
                view.layer.cornerRadius = 8
                view.layer.borderWidth = 3
                view.layer.borderColor = UIColor.white.cgColor
                view.accessibilityLabel = "Search result: \(pin.name)"
                return view
            }

            let identifier = "FishIQLakePin"
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: identifier)
                ?? MLNAnnotationView(reuseIdentifier: identifier)
            view.bounds = CGRect(x: 0, y: 0, width: 22, height: 22)
            view.layer.cornerRadius = 11
            view.layer.borderWidth = 2
            view.layer.borderColor = UIColor.white.cgColor
            view.accessibilityLabel = pin.name
            styleLakePin(view, looksDry: pinsWithoutBasemapWater.contains(pinID))

            return view
        }

        func mapView(
            _ mapView: MLNMapView,
            annotationCanShowCallout annotation: MLNAnnotation
        ) -> Bool {
            true
        }

        func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
            apply(parent.overlay, to: style)
        }

        // MARK: Depth overlay

        private enum LayerID {
            static let contourSource = "fishiq-depth-contours"
            static let contourLines = "fishiq-depth-lines"
            static let contourLabels = "fishiq-depth-labels"
            static let rasterSource = "fishiq-depth-raster"
            static let rasterLayer = "fishiq-depth-raster-layer"
        }

        func apply(_ overlay: DepthOverlay, to style: MLNStyle) {
            for id in [LayerID.contourLabels, LayerID.contourLines, LayerID.rasterLayer] {
                if let layer = style.layer(withIdentifier: id) { style.removeLayer(layer) }
            }
            for id in [LayerID.contourSource, LayerID.rasterSource] {
                if let source = style.source(withIdentifier: id) { style.removeSource(source) }
            }

            // Draw overlays above every fill and line layer (water, land,
            // roads) but below the labels that come after them. MapTiler
            // styles put some label layers before the water fill, so "below
            // the first label layer" would hide the overlay under the lake.
            let lastShapeLayer = style.layers.last { !($0 is MLNSymbolStyleLayer) }
            func insertBelowLabels(_ layer: MLNStyleLayer) {
                if let lastShapeLayer { style.insertLayer(layer, above: lastShapeLayer) } else { style.addLayer(layer) }
            }

            switch overlay {
            case .none:
                break

            case .contours(_, let contours):
                let features = contours.map { contour -> MLNPolylineFeature in
                    let feature = contour.points.withUnsafeBufferPointer { buffer in
                        MLNPolylineFeature(coordinates: buffer.baseAddress!, count: UInt(buffer.count))
                    }
                    feature.attributes = [
                        "depth": contour.depthFeet,
                        "label": "\(Int(contour.depthFeet)) ft"
                    ]
                    return feature
                }
                let source = MLNShapeSource(identifier: LayerID.contourSource, features: features, options: nil)
                style.addSource(source)

                let lines = MLNLineStyleLayer(identifier: LayerID.contourLines, source: source)
                lines.lineColor = NSExpression(
                    forMLNInterpolating: NSExpression(forKeyPath: "depth"),
                    curveType: .linear,
                    parameters: nil,
                    stops: NSExpression(forConstantValue: [
                        0: UIColor(red: 0.45, green: 0.75, blue: 0.95, alpha: 1),
                        20: UIColor(red: 0.15, green: 0.45, blue: 0.85, alpha: 1),
                        60: UIColor(red: 0.05, green: 0.15, blue: 0.50, alpha: 1)
                    ])
                )
                lines.lineWidth = NSExpression(forConstantValue: 1.4)
                lines.lineOpacity = NSExpression(forConstantValue: 0.9)
                insertBelowLabels(lines)

                let labels = MLNSymbolStyleLayer(identifier: LayerID.contourLabels, source: source)
                labels.text = NSExpression(forKeyPath: "label")
                labels.symbolPlacement = NSExpression(forConstantValue: "line")
                labels.textFontNames = NSExpression(forConstantValue: ["Noto Sans Regular"])
                labels.textFontSize = NSExpression(forConstantValue: 11)
                labels.textColor = NSExpression(forConstantValue: UIColor(red: 0.05, green: 0.20, blue: 0.50, alpha: 1))
                labels.textHaloColor = NSExpression(forConstantValue: UIColor.white)
                labels.textHaloWidth = NSExpression(forConstantValue: 1.2)
                labels.minimumZoomLevel = 12
                style.addLayer(labels)

            case .waukeshaImage:
                // The county's ImageServer renders any box on request. Each
                // 512-point tile asks for a 1024 px image: the scans are thin
                // line drawings, and at 512 px the lines break up into specks.
                let template = LakeDepthService.waukeshaImageServer.absoluteString
                    + "/exportImage?bbox={bbox-epsg-3857}&bboxSR=3857&imageSR=3857&size=1024,1024"
                    + "&format=png32&transparent=true&noData=255,255,255"
                    + "&noDataInterpretation=esriNoDataMatchAll&interpolation=RSP_BilinearInterpolation&f=image"
                let source = MLNRasterTileSource(
                    identifier: LayerID.rasterSource,
                    tileURLTemplates: [template],
                    options: [
                        .tileSize: 512,
                        .minimumZoomLevel: 10,
                        .maximumZoomLevel: 18
                    ]
                )
                style.addSource(source)
                let layer = MLNRasterStyleLayer(identifier: LayerID.rasterLayer, source: source)
                layer.rasterOpacity = NSExpression(forConstantValue: 0.85)
                insertBelowLabels(layer)
            }

            appliedOverlay = overlay
        }

        // MARK: Checking lake pins against the basemap's water

        /// Below this zoom the basemap leaves out small ponds, so a missing
        /// pond there doesn't mean the pond is gone.
        private static let minimumZoomForWaterCheck = 13.0

        func styleLakePin(_ view: MLNAnnotationView, looksDry: Bool) {
            view.backgroundColor = looksDry ? .systemGray : .systemBlue
            view.alpha = looksDry ? 0.55 : 1
        }

        func mapViewDidFinishRenderingMap(_ mapView: MLNMapView, fullyRendered: Bool) {
            if fullyRendered { checkBasemapWater(on: mapView) }
        }

        /// USGS includes ponds that are dry, drained or long gone. The
        /// basemap's water comes from a different source (OpenStreetMap), so
        /// a lake pin with no basemap water under it is shown dimmed and the
        /// lake card says so. Only runs on styles that draw water layers.
        func checkBasemapWater(on mapView: MLNMapView) {
            guard let style = mapView.style else { return }
            let waterLayers = Set(style.layers.compactMap { layer -> String? in
                let id = layer.identifier.lowercased()
                let isWaterFill = layer is MLNFillStyleLayer && id.contains("water")
                let isRiverLine = layer is MLNLineStyleLayer && (id.contains("river") || id.contains("stream"))
                return isWaterFill || isRiverLine ? layer.identifier : nil
            })
            guard !waterLayers.isEmpty else {
                // Satellite imagery has no water layer to check against.
                pinsWithoutBasemapWater = []
                pinsWithBasemapWater = []
                for annotation in mapView.annotations ?? [] {
                    if let view = mapView.view(for: annotation),
                       view.reuseIdentifier == "FishIQLakePin" {
                        styleLakePin(view, looksDry: false)
                    }
                }
                return
            }
            // Zoomed out, keep what earlier close-up checks found.
            guard mapView.zoomLevel >= Self.minimumZoomForWaterCheck else { return }

            var dry = pinsWithoutBasemapWater
            var wet = pinsWithBasemapWater
            for annotation in mapView.annotations ?? [] {
                guard let pinID = annotationIDs[ObjectIdentifier(annotation as AnyObject)],
                      let pin = pinsByID[pinID], pin.waterbodyID != nil else { continue }
                let point = mapView.convert(annotation.coordinate, toPointTo: mapView)
                guard mapView.bounds.contains(point) else { continue }
                let box = CGRect(x: point.x - 6, y: point.y - 6, width: 12, height: 12)
                if mapView.visibleFeatures(in: box, styleLayerIdentifiers: waterLayers).isEmpty {
                    dry.insert(pinID)
                    wet.remove(pinID)
                } else {
                    dry.remove(pinID)
                    wet.insert(pinID)
                }
                if let view = mapView.view(for: annotation) {
                    styleLakePin(view, looksDry: dry.contains(pinID))
                }
            }
            pinsWithoutBasemapWater = dry
            pinsWithBasemapWater = wet
        }

        func mapViewDidFinishLoadingMap(_ mapView: MLNMapView) {
            guard !hasAppliedInitialRegion, mapView.bounds.width > 0 else { return }

            mapView.setCenter(
                parent.region.center,
                zoomLevel: FishIQMapView.zoomLevel(
                    for: parent.region,
                    mapWidth: mapView.bounds.width
                ),
                animated: false
            )
            hasAppliedInitialRegion = true
        }

        func mapView(
            _ mapView: MLNMapView,
            regionDidChangeAnimated animated: Bool
        ) {
            guard hasAppliedInitialRegion else { return }
            checkBasemapWater(on: mapView)

            let bounds = mapView.visibleCoordinateBounds

            let latitudeDelta = abs(
                bounds.ne.latitude - bounds.sw.latitude
            )

            let longitudeDelta = abs(
                bounds.ne.longitude - bounds.sw.longitude
            )

            guard latitudeDelta > 0, longitudeDelta > 0 else {
                return
            }

            parent.region = MKCoordinateRegion(
                center: mapView.centerCoordinate,
                span: MKCoordinateSpan(
                    latitudeDelta: latitudeDelta,
                    longitudeDelta: longitudeDelta
                )
            )
        }

        func mapViewDidFailLoadingMap(
            _ mapView: MLNMapView,
            withError error: Error
        ) {
            print("FishIQ MapLibre error: \(error.localizedDescription)")
        }
    }
}

