import CoreLocation
import Foundation

/// A route scored for safety (F6).
struct SafeRoute: Identifiable, Equatable {
    let id = UUID()
    let mode: TravelMode
    let path: [CLLocationCoordinate2D]
    let meters: Double
    let seconds: Double
    /// Share of the route within ~35 m of a city streetlight (walking and biking only).
    let litFraction: Double
    /// 0 (empty) … 1 (busy), from population pings (walking and biking only).
    let crowdLevel: Double
    /// Live reports within 50 m of the route.
    let nearbyReports: Int
    let score: Double
    /// Turn-by-turn steps, in order.
    let maneuvers: [Maneuver]
    /// One leg per stop, so the time to each stop is known.
    let legs: [RouteLeg]
    /// For bus and train: the first ride, e.g. "Bus 51B · leaves 6:45 PM from Telegraph & Durant".
    let summary: String?
    /// For bus and train: each bus or train taken, in order.
    let rides: [Ride]

    static func == (lhs: SafeRoute, rhs: SafeRoute) -> Bool { lhs.id == rhs.id }

    /// Whether `point` lies within `meters` of this route.
    func passes(near point: CLLocationCoordinate2D, within meters: CLLocationDistance) -> Bool {
        let target = CLLocation(latitude: point.latitude, longitude: point.longitude)
        return RouteService.densify(path).contains {
            CLLocation(latitude: $0.latitude, longitude: $0.longitude).distance(from: target) <= meters
        }
    }

    /// Seconds from `location` to each stop, or nil for stops already passed.
    func secondsToStops(from location: CLLocationCoordinate2D) -> [Double?] {
        guard path.count > 1 else { return legs.map { _ in nil } }
        var cumulative = [0.0]
        for i in 1..<path.count {
            cumulative.append(cumulative[i - 1] + CLLocation(latitude: path[i - 1].latitude, longitude: path[i - 1].longitude)
                .distance(from: CLLocation(latitude: path[i].latitude, longitude: path[i].longitude)))
        }
        let along = RouteService.distanceAlong(path, cumulative: cumulative, to: location)
        // Time at a distance along the route, from each leg's own pace.
        func time(at distance: Double) -> Double {
            var elapsed = 0.0, start = 0.0
            for leg in legs {
                let end = cumulative[min(leg.endIndex, cumulative.count - 1)]
                if distance <= end {
                    return elapsed + (end > start ? (distance - start) / (end - start) : 0) * leg.seconds
                }
                elapsed += leg.seconds
                start = end
            }
            return elapsed
        }
        let now = time(at: along)
        var elapsed = 0.0
        return legs.map { leg in
            elapsed += leg.seconds
            let end = cumulative[min(leg.endIndex, cumulative.count - 1)]
            return along >= end - 20 ? nil : max(elapsed - now, 0)
        }
    }
}

/// One bus or train taken on a route.
struct Ride: Hashable {
    /// Vehicle type and line, e.g. "BUS:51B": what ratings and live positions are grouped by.
    let key: String
    /// "Bus 51B"
    let name: String
    let headsign: String?
    /// Where the student gets on.
    let stopName: String
    let stop: CLLocationCoordinate2D?
    let departure: Date?
    /// Index of this ride's step in the route's maneuvers.
    let maneuverIndex: Int

    static func == (a: Ride, b: Ride) -> Bool { a.key == b.key && a.maneuverIndex == b.maneuverIndex && a.headsign == b.headsign }
    func hash(into hasher: inout Hasher) { hasher.combine(key); hasher.combine(maneuverIndex) }
}

/// The part of a route that ends at one stop.
struct RouteLeg {
    /// Index into the route path where this leg ends (at its stop).
    let endIndex: Int
    let seconds: Double
}

/// One turn-by-turn step.
struct Maneuver {
    /// Valhalla maneuver type (e.g. 10 = right, 15 = left, 4–6 = arrive); 100 = board a bus, 101 = board a train.
    let type: Int
    let instruction: String
    /// Index into the route path where this step begins.
    let beginIndex: Int

    var isArrival: Bool { (4...6).contains(type) }

    /// SF Symbol for the turn arrow.
    var symbol: String {
        switch type {
        case 4, 5, 6: "mappin.circle.fill"
        case 100: "bus.fill"
        case 101: "tram.fill"
        case 9, 20, 23: "arrow.up.right"
        case 21, 24: "arrow.up.left"
        case 10, 11: "arrow.turn.up.right"
        case 12, 13: "arrow.uturn.down"
        case 14, 15: "arrow.turn.up.left"
        case 16: "arrow.up.left"
        default: "arrow.up"
        }
    }
}

enum RouteError: LocalizedError {
    case noRoute(TravelMode, String)

    var errorDescription: String? {
        switch self {
        case .noRoute(let mode, let message):
            let kind = switch mode {
            case .walk: "walking"
            case .bike: "biking"
            case .car: "driving"
            case .bus: "bus"
            case .train: "train"
            }
            return "No \(kind) route found. \(message)".trimmingCharacters(in: .whitespaces)
        }
    }
}

/// A route before it is scored: where it goes, how long it takes, and its steps.
struct Trip {
    let path: [CLLocationCoordinate2D]
    let meters: Double
    let seconds: Double
    let maneuvers: [Maneuver]
    let legs: [RouteLeg]
    var summary: String? = nil
    var rides: [Ride] = []
}

/// Routing that avoids live incidents and, on foot or by bike, prefers lit streets, then ranks
/// the alternatives by lighting, crowds, and nearby reports.
enum RouteService {
    /// Routes from `origin` through each of `stops` in order (the last one is the destination).
    static func routes(
        from origin: CLLocationCoordinate2D,
        via stops: [CLLocationCoordinate2D],
        mode: TravelMode,
        reports: [Report],
        crowdLevel: (CLLocationCoordinate2D) -> Double,
        preferences: RoutePreferences
    ) async throws -> [SafeRoute] {
        let points = [origin] + stops
        let trips: [Trip]
        if let costing = mode.valhallaCosting {
            let endpoints = points.map { CLLocation(latitude: $0.latitude, longitude: $0.longitude) }
            // Valhalla can't exclude an area that contains the start, a stop, or the end, so skip those reports.
            let avoidable = preferences.avoidIncidents ? reports.filter { report in
                let here = CLLocation(latitude: report.lat, longitude: report.lng)
                return endpoints.allSatisfy { $0.distance(from: here) > 60 }
            } : []
            let preferLit = preferences.avoidPoorLighting && mode == .walk
            do {
                trips = try await request(points, costing: costing, mode: mode, avoiding: avoidable, preferLit: preferLit)
            } catch {
                // If avoiding every incident leaves no path, fall back to scoring unrestricted routes.
                guard !avoidable.isEmpty else { throw error }
                trips = try await request(points, costing: costing, mode: mode, avoiding: [], preferLit: preferLit)
            }
        } else {
            trips = try await TransitService.routes(points, mode: mode)
        }

        let lights = StreetlightIndex.shared
        return trips.map { trip in
            let samples = densify(trip.path)
            let streets = mode.scoresStreets && !samples.isEmpty
            let lit = streets ? Double(samples.filter { lights.isLit($0) }.count) / Double(samples.count) : 0
            let crowd = streets ? samples.map(crowdLevel).reduce(0, +) / Double(samples.count) : 0
            let nearby = reports.filter { report in
                let here = CLLocation(latitude: report.lat, longitude: report.lng)
                return samples.contains { CLLocation(latitude: $0.latitude, longitude: $0.longitude).distance(from: here) <= 50 }
            }.count

            var score = trip.seconds / 60
            if preferences.avoidIncidents { score += Double(nearby) * 100 }
            if streets, preferences.avoidPoorLighting, lights.hasData { score += (1 - lit) * 50 }
            if streets, preferences.preferBusierStreets { score += (1 - crowd) * 30 }

            return SafeRoute(
                mode: mode, path: trip.path, meters: trip.meters, seconds: trip.seconds,
                litFraction: lit, crowdLevel: crowd, nearbyReports: nearby, score: score,
                maneuvers: trip.maneuvers, legs: trip.legs, summary: trip.summary, rides: trip.rides
            )
        }
        .sorted { $0.score < $1.score }
    }

    /// Distance along `path` (with `cumulative` distances) to the point on it nearest `point`.
    static func distanceAlong(_ path: [CLLocationCoordinate2D], cumulative: [Double], to point: CLLocationCoordinate2D) -> Double {
        var best = (along: 0.0, off: Double.greatestFiniteMagnitude)
        let mLat = 111_320.0, mLng = 111_320.0 * cos(point.latitude * .pi / 180)
        for i in 0..<(path.count - 1) {
            let ax = (path[i].longitude - point.longitude) * mLng, ay = (path[i].latitude - point.latitude) * mLat
            let bx = (path[i + 1].longitude - point.longitude) * mLng, by = (path[i + 1].latitude - point.latitude) * mLat
            let dx = bx - ax, dy = by - ay
            let lengthSquared = dx * dx + dy * dy
            let t = lengthSquared > 0 ? min(max(-(ax * dx + ay * dy) / lengthSquared, 0), 1) : 0
            let off = ((ax + t * dx) * (ax + t * dx) + (ay + t * dy) * (ay + t * dy)).squareRoot()
            if off < best.off { best = (cumulative[i] + t * (cumulative[i + 1] - cumulative[i]), off) }
        }
        return best.along
    }

    // MARK: - Valhalla

    private static func request(
        _ points: [CLLocationCoordinate2D],
        costing: String,
        mode: TravelMode,
        avoiding reports: [Report],
        preferLit: Bool
    ) async throws -> [Trip] {
        var body: [String: Any] = [
            // "break": the student stops at every stop, and each one is announced on arrival.
            "locations": points.map { ["lat": $0.latitude, "lon": $0.longitude, "type": "break"] },
            "costing": costing,
            "exclude_polygons": reports.map { square(around: $0.coordinate, halfSide: 40) },
            // Valhalla only offers alternatives for routes without stops along the way.
            "alternates": points.count == 2 ? 2 : 0,
            "units": "kilometers",
        ]
        if costing == "pedestrian" { body["costing_options"] = ["pedestrian": ["use_lit": preferLit ? 1.0 : 0.0]] }
        var urlRequest = URLRequest(url: AppConfig.valhallaURL.appendingPathComponent("route"))
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, _) = try await URLSession.shared.data(for: urlRequest)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        guard let trip = json["trip"] as? [String: Any] else {
            throw RouteError.noRoute(mode, json["error"] as? String ?? "")
        }
        let alternates = (json["alternates"] as? [[String: Any]] ?? []).compactMap { $0["trip"] as? [String: Any] }
        return ([trip] + alternates).compactMap(parse)
    }

    private static func parse(_ trip: [String: Any]) -> Trip? {
        guard let summary = trip["summary"] as? [String: Any],
              let km = summary["length"] as? Double,
              let seconds = summary["time"] as? Double,
              let legs = trip["legs"] as? [[String: Any]]
        else { return nil }
        // One leg per stop. Each leg's maneuvers index into that leg's shape, so shift them by
        // where the leg starts in the joined path.
        var path: [CLLocationCoordinate2D] = []
        var maneuvers: [Maneuver] = []
        var routeLegs: [RouteLeg] = []
        for leg in legs {
            let offset = path.count
            path += decodePolyline6(leg["shape"] as? String ?? "")
            maneuvers += (leg["maneuvers"] as? [[String: Any]] ?? []).compactMap { m -> Maneuver? in
                guard let type = m["type"] as? Int, let text = m["instruction"] as? String,
                      let begin = m["begin_shape_index"] as? Int else { return nil }
                return Maneuver(type: type, instruction: text, beginIndex: min(offset + begin, max(path.count - 1, 0)))
            }
            let legSeconds = (leg["summary"] as? [String: Any])?["time"] as? Double ?? 0
            routeLegs.append(RouteLeg(endIndex: max(path.count - 1, 0), seconds: legSeconds))
        }
        return Trip(path: path, meters: km * 1000, seconds: seconds, maneuvers: maneuvers, legs: routeLegs)
    }

    /// Closed lon/lat ring, as Valhalla's exclude_polygons expects.
    private static func square(around c: CLLocationCoordinate2D, halfSide meters: Double) -> [[Double]] {
        let dLat = meters / 111_320
        let dLng = meters / (111_320 * cos(c.latitude * .pi / 180))
        return [
            [c.longitude - dLng, c.latitude - dLat],
            [c.longitude + dLng, c.latitude - dLat],
            [c.longitude + dLng, c.latitude + dLat],
            [c.longitude - dLng, c.latitude + dLat],
            [c.longitude - dLng, c.latitude - dLat],
        ]
    }

    /// Decodes Valhalla's precision-6 encoded polyline.
    static func decodePolyline6(_ encoded: String) -> [CLLocationCoordinate2D] { decodePolyline(encoded, precision: 1e6) }

    /// Decodes an encoded polyline (Valhalla uses precision 1e6, Google 1e5).
    static func decodePolyline(_ encoded: String, precision: Double) -> [CLLocationCoordinate2D] {
        var coordinates: [CLLocationCoordinate2D] = []
        var index = encoded.unicodeScalars.startIndex
        let scalars = encoded.unicodeScalars
        var lat = 0
        var lng = 0

        func nextValue() -> Int? {
            var result = 0
            var shift = 0
            while index < scalars.endIndex {
                let byte = Int(scalars[index].value) - 63
                index = scalars.index(after: index)
                result |= (byte & 0x1F) << shift
                shift += 5
                if byte < 0x20 { return (result & 1) != 0 ? ~(result >> 1) : (result >> 1) }
            }
            return nil
        }

        while index < scalars.endIndex {
            guard let dLat = nextValue(), let dLng = nextValue() else { break }
            lat += dLat
            lng += dLng
            coordinates.append(.init(latitude: Double(lat) / precision, longitude: Double(lng) / precision))
        }
        return coordinates
    }

    /// Adds points so consecutive samples are at most `step` meters apart.
    static func densify(_ path: [CLLocationCoordinate2D], step: Double = 20) -> [CLLocationCoordinate2D] {
        guard var previous = path.first else { return [] }
        var result = [previous]
        for point in path.dropFirst() {
            let distance = CLLocation(latitude: previous.latitude, longitude: previous.longitude)
                .distance(from: CLLocation(latitude: point.latitude, longitude: point.longitude))
            let pieces = max(Int(distance / step), 1)
            for i in 1...pieces {
                let t = Double(i) / Double(pieces)
                result.append(.init(
                    latitude: previous.latitude + (point.latitude - previous.latitude) * t,
                    longitude: previous.longitude + (point.longitude - previous.longitude) * t
                ))
            }
            previous = point
        }
        return result
    }
}
