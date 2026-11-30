import Foundation

/// How the student is getting there. Walking, biking, and driving are routed by Valhalla;
/// bus and train by Google's Routes API, which has transit schedules.
enum TravelMode: String, CaseIterable, Identifiable, Codable {
    case walk, bike, car, bus, train

    var id: Self { self }

    var title: String {
        switch self {
        case .walk: "Walk"
        case .bike: "Bike / Scooter"
        case .car: "Car"
        case .bus: "Bus"
        case .train: "Train"
        }
    }

    var symbol: String {
        switch self {
        case .walk: "figure.walk"
        case .bike: "bicycle"
        case .car: "car.fill"
        case .bus: "bus.fill"
        case .train: "tram.fill"
        }
    }

    /// "Arissa is walking to …" on a friend's shared-route page.
    var verb: String {
        switch self {
        case .walk: "walking"
        case .bike: "biking"
        case .car: "driving"
        case .bus: "taking the bus"
        case .train: "taking the train"
        }
    }

    /// Valhalla's costing model, or nil for transit.
    var valhallaCosting: String? {
        switch self {
        case .walk: "pedestrian"
        case .bike: "bicycle"
        case .car: "auto"
        case .bus, .train: nil
        }
    }

    /// Streetlights and crowds only matter for routes the student is out on the street for.
    var scoresStreets: Bool { self == .walk || self == .bike }
}
