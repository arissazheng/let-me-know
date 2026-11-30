import CoreLocation
import Foundation

/// Bus and train routes from Google's Routes API (computeRoutes with travelMode TRANSIT), which
/// knows the schedules. Uses the same Google key as the map; the Routes API must be enabled on it.
enum TransitService {
    /// Routes from the first point through each of the rest. Transit can't take stops along the
    /// way, so each stop is its own request and the pieces are joined.
    static func routes(_ points: [CLLocationCoordinate2D], mode: TravelMode) async throws -> [Trip] {
        guard points.count >= 2 else { return [] }
        if points.count == 2 { return try await request(points[0], points[1], mode: mode, alternatives: true) }

        var joined: Trip?
        var departure = Date()
        for i in 0..<(points.count - 1) {
            guard let piece = try await request(points[i], points[i + 1], mode: mode, alternatives: false, departure: departure).first else {
                throw RouteError.noRoute(mode, "")
            }
            departure = departure.addingTimeInterval(piece.seconds)
            joined = joined.map { join($0, piece) } ?? piece
        }
        return joined.map { [$0] } ?? []
    }

    private static func join(_ a: Trip, _ b: Trip) -> Trip {
        let offset = a.path.count
        return Trip(
            path: a.path + b.path,
            meters: a.meters + b.meters,
            seconds: a.seconds + b.seconds,
            maneuvers: a.maneuvers + b.maneuvers.map { Maneuver(type: $0.type, instruction: $0.instruction, beginIndex: $0.beginIndex + offset) },
            legs: a.legs + b.legs.map { RouteLeg(endIndex: $0.endIndex + offset, seconds: $0.seconds) },
            summary: a.summary ?? b.summary,
            rides: a.rides + b.rides.map {
                Ride(key: $0.key, name: $0.name, headsign: $0.headsign, stopName: $0.stopName, stop: $0.stop,
                     departure: $0.departure, maneuverIndex: $0.maneuverIndex + a.maneuvers.count)
            }
        )
    }

    // MARK: - Routes API

    private struct Response: Decodable {
        var routes: [Route]?
        var error: APIError?
        struct APIError: Decodable { var message: String? }
        struct Route: Decodable {
            var duration: String?
            var distanceMeters: Double?
            var legs: [Leg]?
        }
        struct Leg: Decodable {
            var duration: String?
            var steps: [Step]?
        }
        struct Step: Decodable {
            var polyline: Polyline?
            var travelMode: String?
            var navigationInstruction: Instruction?
            var transitDetails: TransitDetails?
        }
        struct Polyline: Decodable { var encodedPolyline: String? }
        struct Instruction: Decodable { var maneuver: String?; var instructions: String? }
        struct TransitDetails: Decodable {
            var stopDetails: StopDetails?
            var transitLine: Line?
            var headsign: String?
            var stopCount: Int?
        }
        struct StopDetails: Decodable {
            var departureStop: Stop?
            var arrivalStop: Stop?
            var departureTime: String?
        }
        struct Stop: Decodable {
            var name: String?
            var location: Location?
        }
        struct Location: Decodable { var latLng: LatLng? }
        struct LatLng: Decodable { var latitude: Double?; var longitude: Double? }
        struct Line: Decodable {
            var name: String?
            var nameShort: String?
            var vehicle: Vehicle?
        }
        struct Vehicle: Decodable {
            var type: String?
            var name: Text?
        }
        struct Text: Decodable { var text: String? }
    }

    private static func request(
        _ from: CLLocationCoordinate2D,
        _ to: CLLocationCoordinate2D,
        mode: TravelMode,
        alternatives: Bool,
        departure: Date = Date()
    ) async throws -> [Trip] {
        let body: [String: Any] = [
            "origin": ["location": ["latLng": ["latitude": from.latitude, "longitude": from.longitude]]],
            "destination": ["location": ["latLng": ["latitude": to.latitude, "longitude": to.longitude]]],
            "travelMode": "TRANSIT",
            "departureTime": ISO8601DateFormatter().string(from: departure),
            "computeAlternativeRoutes": alternatives,
            "transitPreferences": ["allowedTravelModes": mode == .bus ? ["BUS"] : ["TRAIN", "SUBWAY", "LIGHT_RAIL", "RAIL"]],
        ]
        var request = URLRequest(url: URL(string: "https://routes.googleapis.com/directions/v2:computeRoutes")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(AppConfig.googleMapsAPIKey, forHTTPHeaderField: "X-Goog-Api-Key")
        // An iOS-restricted key only answers requests that name the app.
        request.setValue(Bundle.main.bundleIdentifier, forHTTPHeaderField: "X-Ios-Bundle-Identifier")
        request.setValue("routes.duration,routes.distanceMeters,routes.legs.duration,routes.legs.steps", forHTTPHeaderField: "X-Goog-FieldMask")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, _) = try await URLSession.shared.data(for: request)
        let response = try JSONDecoder().decode(Response.self, from: data)
        if let message = response.error?.message { throw RouteError.noRoute(mode, message) }
        let trips = (response.routes ?? []).compactMap { parse($0, mode: mode) }
        if trips.isEmpty { throw RouteError.noRoute(mode, "") }
        return trips
    }

    private static func parse(_ route: Response.Route, mode: TravelMode) -> Trip? {
        var path: [CLLocationCoordinate2D] = []
        var maneuvers: [Maneuver] = []
        var legs: [RouteLeg] = []
        var rides: [Ride] = []
        var summary: String?
        for leg in route.legs ?? [] {
            for step in leg.steps ?? [] {
                let begin = path.count
                path += RouteService.decodePolyline(step.polyline?.encodedPolyline ?? "", precision: 1e5)
                if let transit = step.transitDetails {
                    let ride = ride(transit)
                    summary = summary ?? ride.summary
                    let stop = transit.stopDetails?.departureStop
                    rides.append(Ride(
                        key: "\(transit.transitLine?.vehicle?.type ?? "TRANSIT"):\(transit.transitLine?.nameShort ?? transit.transitLine?.name ?? "")",
                        name: ride.line,
                        headsign: transit.headsign,
                        stopName: stop?.name ?? "the stop",
                        stop: stop?.location?.latLng.flatMap { ll in
                            ll.latitude.flatMap { lat in ll.longitude.map { CLLocationCoordinate2D(latitude: lat, longitude: $0) } }
                        },
                        departure: transit.stopDetails?.departureTime.flatMap(date),
                        maneuverIndex: maneuvers.count
                    ))
                    maneuvers.append(Maneuver(type: ride.isBus ? 100 : 101, instruction: ride.instruction, beginIndex: begin))
                } else if let text = step.navigationInstruction?.instructions {
                    maneuvers.append(Maneuver(type: type(of: step.navigationInstruction?.maneuver), instruction: text, beginIndex: begin))
                }
            }
            legs.append(RouteLeg(endIndex: max(path.count - 1, 0), seconds: seconds(leg.duration)))
        }
        guard path.count > 1 else { return nil }
        maneuvers.append(Maneuver(type: 4, instruction: "You have arrived.", beginIndex: path.count - 1))
        // Google answers with a walk when that beats waiting for a ride.
        if summary == nil { summary = "Walking is quicker than \(mode == .bus ? "the bus" : "the train") here" }
        return Trip(path: path, meters: route.distanceMeters ?? 0, seconds: seconds(route.duration), maneuvers: maneuvers, legs: legs, summary: summary, rides: rides)
    }

    /// "Take Bus 51B toward Rockridge BART at Telegraph & Durant (6:45 PM). Get off at College & Ashby, 6 stops."
    private static func ride(_ t: Response.TransitDetails) -> (instruction: String, summary: String, line: String, isBus: Bool) {
        let vehicle = t.transitLine?.vehicle?.name?.text ?? "Transit"
        let line = [vehicle, t.transitLine?.nameShort ?? t.transitLine?.name].compactMap { $0 }.joined(separator: " ")
        let from = t.stopDetails?.departureStop?.name ?? "the stop"
        let time = t.stopDetails?.departureTime.flatMap(date).map { $0.formatted(date: .omitted, time: .shortened) }
        var instruction = "Take \(line)"
        if let headsign = t.headsign { instruction += " toward \(headsign)" }
        instruction += " at \(from)"
        if let time { instruction += " (\(time))" }
        if let stop = t.stopDetails?.arrivalStop?.name {
            instruction += ". Get off at \(stop)"
            if let count = t.stopCount { instruction += ", \(count) stop\(count == 1 ? "" : "s")" }
        }
        let summary = [line, time.map { "leaves \($0) from \(from)" }].compactMap { $0 }.joined(separator: " · ")
        return (instruction + ".", summary, line, t.transitLine?.vehicle?.type == "BUS")
    }

    /// Google's maneuver names as the Valhalla types the turn arrows use.
    private static func type(of maneuver: String?) -> Int {
        switch maneuver {
        case "TURN_RIGHT": 10
        case "TURN_SHARP_RIGHT": 11
        case "TURN_SLIGHT_RIGHT", "RAMP_RIGHT", "FORK_RIGHT": 9
        case "TURN_LEFT": 15
        case "TURN_SHARP_LEFT": 14
        case "TURN_SLIGHT_LEFT", "RAMP_LEFT", "FORK_LEFT": 16
        case "UTURN_LEFT", "UTURN_RIGHT": 12
        default: 8
        }
    }

    /// Google's RFC 3339 times, with or without fractional seconds.
    private static func date(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text)
    }

    /// "754s" → 754.
    private static func seconds(_ duration: String?) -> Double {
        Double(duration?.trimmingCharacters(in: CharacterSet(charactersIn: "s")) ?? "") ?? 0
    }
}
