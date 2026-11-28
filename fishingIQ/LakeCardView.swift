import SwiftUI
import MapKit
import CoreLocation
import Combine

// MARK: - Model

/// State for the lake card shown when a lake pin is tapped on the Lakes map:
/// depth data, the depth overlay toggle and recommended fishing spots.
final class LakeCardModel: ObservableObject {

    struct Lake: Equatable {
        let id: String
        let name: String
        let coordinate: CLLocationCoordinate2D
        let areaSquareKilometers: Double?
        var basemapShowsWater: Bool? = nil

        static func == (lhs: Lake, rhs: Lake) -> Bool { lhs.id == rhs.id }
    }

    static let speciesOptions = [
        "Largemouth Bass", "Smallmouth Bass", "Northern Pike", "Walleye", "Trout", "Panfish"
    ]

    @Published private(set) var lake: Lake?
    @Published private(set) var depthInfo: LakeDepthInfo?
    @Published private(set) var isLoadingDepth = false
    @Published var showDepth = true
    @Published var species = "Largemouth Bass"
    @Published private(set) var recommendation: SpotRecommendation?
    @Published private(set) var isFindingSpots = false
    @Published private(set) var errorMessage: String?
    @Published var selectedSpotID: Int?
    @Published var showsExplanation = false
    /// Changes every time spots are recomputed, so map pins get fresh IDs.
    @Published private(set) var spotGeneration = 0

    private var outline: [[CLLocationCoordinate2D]] = []
    private var loadTask: Task<Void, Never>?
    private var fitMap: ((MKCoordinateRegion) -> Void)?
    /// True when the depth lookup failed (as opposed to finding no data).
    @Published private(set) var depthLookupFailed = false

    var overlay: DepthOverlay {
        guard showDepth, let lake, let depthInfo else { return .none }
        switch depthInfo.source {
        case .minnesotaContours, .michiganContours:
            return .contours(lakeID: lake.id, contours: depthInfo.contours)
        case .waukeshaImage:
            return .waukeshaImage
        case .none:
            return .none
        }
    }

    var hasOutline: Bool { !outline.isEmpty }

    var season: Season {
        Season(date: Date(), latitude: lake?.coordinate.latitude ?? 45)
    }

    /// Opens the card for a lake: loads its full outline (and calls
    /// `fitMap` with a region that frames it), then its depth data.
    func open(_ lake: Lake, fitMap: @escaping (MKCoordinateRegion) -> Void) {
        guard lake != self.lake else { return }
        self.fitMap = fitMap
        outline = []
        load(lake)
    }

    func retryDepth() {
        guard let lake else { return }
        load(lake)
    }

    private func load(_ lake: Lake) {
        loadTask?.cancel()
        self.lake = lake
        depthLookupFailed = false
        depthInfo = nil
        recommendation = nil
        selectedSpotID = nil
        errorMessage = nil
        isLoadingDepth = true

        loadTask = Task {
            do {
                if outline.isEmpty {
                    let rings = try await USGSWaterbodyAPI.outline(id: lake.id)
                    guard !Task.isCancelled else { return }
                    outline = rings
                    if let region = Self.region(framing: rings) { fitMap?(region) }
                }
                let rings = outline

                let info = try await LakeDepthService.shared.depthInfo(lakeID: lake.id, rings: rings)
                guard !Task.isCancelled else { return }
                depthInfo = info
            } catch {
                guard !Task.isCancelled else { return }
                depthInfo = nil
                depthLookupFailed = true
                errorMessage = "Couldn't load this lake's depth data. Check your connection and try again."
            }
            isLoadingDepth = false
        }
    }

    func close() {
        loadTask?.cancel()
        lake = nil
        depthInfo = nil
        recommendation = nil
        selectedSpotID = nil
        errorMessage = nil
        isLoadingDepth = false
        isFindingSpots = false
    }

    func findSpots() {
        guard let lake, !outline.isEmpty else { return }
        isFindingSpots = true
        errorMessage = nil
        let rings = outline
        let contours = depthInfo?.contours ?? []
        let species = species
        let season = season

        Task {
            defer { isFindingSpots = false }
            let weather: FishingWeather
            do {
                weather = try await FishingWeatherService().fetchWeather(
                    for: CLLocation(latitude: lake.coordinate.latitude, longitude: lake.coordinate.longitude)
                )
            } catch {
                errorMessage = "Couldn't get today's weather for this lake. Try again in a moment."
                return
            }
            let conditions = SpotConditions(
                species: species,
                season: season,
                windMPH: weather.windMPH,
                windFromDegrees: weather.windFromDegrees,
                cloudCoverPercent: weather.cloudCoverPercent,
                pressureTrend3hHPa: weather.pressureTrend3hHPa
            )
            let result = await Task.detached(priority: .userInitiated) {
                SpotRecommender.recommend(rings: rings, contours: contours, conditions: conditions)
            }.value

            guard self.lake == lake else { return }
            if let result {
                recommendation = result
                spotGeneration += 1
                selectedSpotID = nil
            } else {
                errorMessage = "Couldn't find good spots on this lake. It may be too small or oddly shaped."
            }
        }
    }

    private static func region(framing rings: [[CLLocationCoordinate2D]]) -> MKCoordinateRegion? {
        let points = rings.flatMap { $0 }
        guard let minLat = points.map(\.latitude).min(), let maxLat = points.map(\.latitude).max(),
              let minLon = points.map(\.longitude).min(), let maxLon = points.map(\.longitude).max() else { return nil }
        return MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2),
            // Extra height leaves room for the card at the bottom of the screen.
            span: MKCoordinateSpan(
                latitudeDelta: max(0.005, (maxLat - minLat) * 2.2),
                longitudeDelta: max(0.005, (maxLon - minLon) * 1.3)
            )
        )
    }
}

// MARK: - View

struct LakeCardView: View {
    @ObservedObject var model: LakeCardModel
    var onSelectSpot: (FishingSpot) -> Void
    var onLogCatch: () -> Void

    var body: some View {
        if let lake = model.lake {
            VStack(alignment: .leading, spacing: 10) {
                header(lake)
                if lake.basemapShowsWater == false {
                    Label("The map doesn't show water here. This may be a dry, drained or seasonal pond.", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                depthRow
                controls

                if let error = model.errorMessage {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                if let recommendation = model.recommendation {
                    recommendationView(recommendation)
                }

                Button(action: onLogCatch) {
                    Label("Log a catch here", systemImage: "plus.circle")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.fishGreen)
                }
                .buttonStyle(.plain)
            }
            .padding(14)
            .background(Color.fishCard.opacity(0.97))
            .clipShape(RoundedRectangle(cornerRadius: 18))
            .shadow(radius: 6)
        }
    }

    private func header(_ lake: LakeCardModel.Lake) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(lake.name)
                    .font(.headline)
                    .foregroundStyle(Color.fishText)
                if let area = lake.areaSquareKilometers {
                    let acres = Int((area * 247.105).rounded())
                    Text(acres < 1 ? "Under 1 acre" : acres == 1 ? "1 acre" : "\(acres.formatted()) acres")
                        .font(.caption)
                        .foregroundStyle(Color.fishMuted)
                }
            }
            Spacer()
            Button {
                withAnimation { model.close() }
            } label: {
                Image(systemName: "xmark")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.fishMuted)
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close lake details")
        }
    }

    private var depthRow: some View {
        HStack(spacing: 8) {
            if model.isLoadingDepth {
                ProgressView().scaleEffect(0.8)
                Text("Checking for depth data…")
                    .font(.caption)
                    .foregroundStyle(Color.fishMuted)
            } else if model.depthLookupFailed {
                Image(systemName: "wifi.exclamationmark")
                    .foregroundStyle(Color.fishMuted)
                Text("Depth data unavailable")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.fishText)
                Spacer()
                Button("Retry") { model.retryDepth() }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.fishGreen)
            } else if let info = model.depthInfo {
                Image(systemName: info.source == .none ? "water.waves.slash" : "water.waves")
                    .foregroundStyle(info.source == .none ? Color.fishMuted : Color.fishGreen)
                VStack(alignment: .leading, spacing: 1) {
                    Text(info.source.badgeText)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.fishText)
                    if let maxDepth = info.maxDepthFeet {
                        Text("Mapped to \(Int(maxDepth)) ft")
                            .font(.caption2)
                            .foregroundStyle(Color.fishMuted)
                    } else if info.source == .waukeshaImage {
                        Text("A scanned map: shows depth, but the app can't read the numbers")
                            .font(.caption2)
                            .foregroundStyle(Color.fishMuted)
                    }
                }
                Spacer()
                if info.source != .none {
                    Toggle("Show depth", isOn: $model.showDepth)
                        .labelsHidden()
                        .tint(Color.fishGreen)
                        .accessibilityLabel("Show depth on map")
                }
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 8) {
            Menu {
                Picker("Species", selection: $model.species) {
                    ForEach(LakeCardModel.speciesOptions, id: \.self) { Text($0) }
                }
            } label: {
                Label(model.species, systemImage: "fish")
                    .font(.subheadline)
                    .lineLimit(1)
                    .foregroundStyle(Color.fishText)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color.fishBackground, in: Capsule())
            }

            Button {
                model.findSpots()
            } label: {
                HStack(spacing: 6) {
                    if model.isFindingSpots {
                        ProgressView().tint(Color.fishBackground).scaleEffect(0.8)
                    } else {
                        Image(systemName: "scope")
                    }
                    Text(model.recommendation == nil ? "Find spots" : "Update")
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.fishBackground)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.fishGreen, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(model.isFindingSpots || model.isLoadingDepth || !model.hasOutline)
            .opacity(model.isLoadingDepth || !model.hasOutline ? 0.5 : 1)

            Spacer(minLength: 0)
        }
    }

    private func recommendationView(_ recommendation: SpotRecommendation) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(recommendation.notices, id: \.self) { notice in
                Label(notice, systemImage: notice.contains("ice") ? "snowflake" : "info.circle")
                    .font(.caption2)
                    .foregroundStyle(Color.fishText)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.18), in: RoundedRectangle(cornerRadius: 8))
            }

            Button {
                withAnimation { model.showsExplanation.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Text("\(model.season.title) · \(model.species) · \(Int(recommendation.targetDepthFeet.lowerBound))–\(Int(recommendation.targetDepthFeet.upperBound)) ft")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.fishGreen)
                    Spacer(minLength: 4)
                    Text(model.showsExplanation ? "Hide" : "Why these spots?")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.fishMuted)
                    Image(systemName: model.showsExplanation ? "chevron.up" : "chevron.down")
                        .font(.caption2)
                        .foregroundStyle(Color.fishMuted)
                }
            }
            .buttonStyle(.plain)

            if model.showsExplanation {
                Text(recommendation.summary)
                    .font(.caption)
                    .foregroundStyle(Color.fishMuted)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Try: \(recommendation.technique)")
                    .font(.caption)
                    .foregroundStyle(Color.fishText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(recommendation.spots) { spot in
                            spotCard(spot).id(spot.id)
                        }
                    }
                }
                .onChange(of: model.selectedSpotID) { _, id in
                    if let id { withAnimation { proxy.scrollTo(id, anchor: .center) } }
                }
            }
        }
    }

    private func spotCard(_ spot: FishingSpot) -> some View {
        Button {
            model.selectedSpotID = spot.id
            onSelectSpot(spot)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("\(spot.id)")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(Color.orange, in: Circle())
                    Text(spot.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.fishText)
                }
                Text(spot.depthText)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color.fishGreen)
                Text(spot.reason)
                    .font(.caption)
                    .foregroundStyle(Color.fishMuted)
                    .multilineTextAlignment(.leading)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(9)
            .frame(width: 200, alignment: .topLeading)
            .background(Color.fishBackground, in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .stroke(model.selectedSpotID == spot.id ? Color.orange : Color.clear, lineWidth: 2)
            }
        }
        .buttonStyle(.plain)
    }
}
