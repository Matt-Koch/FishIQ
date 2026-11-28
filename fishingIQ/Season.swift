import Foundation

/// Meteorological season by month, flipped for the southern hemisphere.
nonisolated enum Season: String, CaseIterable {
    case spring, summer, fall, winter

    init(date: Date, latitude: Double, calendar: Calendar = .current) {
        let month = calendar.component(.month, from: date)
        let northern: Season
        switch month {
        case 3...5: northern = .spring
        case 6...8: northern = .summer
        case 9...11: northern = .fall
        default: northern = .winter
        }
        self = latitude >= 0 ? northern : northern.opposite
    }

    var opposite: Season {
        switch self {
        case .spring: return .fall
        case .summer: return .winter
        case .fall: return .spring
        case .winter: return .summer
        }
    }

    /// Upper-case label used in section headings, e.g. "FALL".
    var label: String { rawValue.uppercased() }

    var title: String { rawValue.capitalized }
}
