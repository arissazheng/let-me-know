import CoreLocation
import Foundation
import Observation
import Supabase

/// What students say about bus and train lines, and where riders' buses are right now
/// (008_modes_and_streetlights.sql: transit_ratings, transit_pings).
@MainActor
@Observable
final class TransitInfo {
    struct Scores: Decodable {
        let lineKey: String
        /// 1 (empty) … 5 (packed)
        let crowdedness: Double
        /// 1 (dirty) … 5 (spotless)
        let cleanliness: Double
        let ratings: Int

        enum CodingKeys: String, CodingKey {
            case crowdedness, cleanliness, ratings
            case lineKey = "line_key"
        }
    }

    /// Average scores by line key, for lines shown on route cards.
    private(set) var scores: [String: Scores] = [:]
    /// Seconds until a rider-reported vehicle reaches a ride's stop, by ride.
    private(set) var liveSeconds: [Ride: Double] = [:]

    func loadScores(for rides: [Ride]) async {
        let keys = Array(Set(rides.map(\.key)).subtracting(scores.keys))
        guard !keys.isEmpty else { return }
        let rows: [Scores]? = try? await supabase.rpc("transit_line_scores", params: ["keys": keys]).execute().value
        for row in rows ?? [] { scores[row.lineKey] = row }
    }

    /// Estimates when the next rider-reported vehicle on this line reaches the ride's stop.
    func loadLive(for ride: Ride) async {
        guard let stop = ride.stop else { return }
        struct Ping: Decodable {
            let rideID: UUID
            let lat: Double
            let lng: Double
            let createdAt: String
            enum CodingKeys: String, CodingKey {
                case lat, lng
                case rideID = "ride_id"
                case createdAt = "created_at"
            }
        }
        struct Params: Encodable { let key: String; let toward: String? }
        let pings: [Ping]? = try? await supabase.rpc("live_vehicles", params: Params(key: ride.key, toward: ride.headsign)).execute().value
        let stopLocation = CLLocation(latitude: stop.latitude, longitude: stop.longitude)
        var best: Double?
        for (_, trail) in Dictionary(grouping: pings ?? [], by: \.rideID) {
            let fixes = trail.compactMap { ping in
                Report.parseTimestamp(ping.createdAt).map { (CLLocation(latitude: ping.lat, longitude: ping.lng), $0) }
            }
            guard let last = fixes.last else { continue }
            let distance = last.0.distance(from: stopLocation)
            // Moving toward the stop, at the speed it has been going (or a typical bus speed).
            var speed = 5.0
            if fixes.count > 1 {
                let previous = fixes[fixes.count - 2]
                let closer = previous.0.distance(from: stopLocation) - distance
                let seconds = last.1.timeIntervalSince(previous.1)
                if closer < -30 { continue } // heading away: already past this stop
                if seconds > 0, closer > 0 { speed = min(max(closer / seconds, 2), 15) }
            }
            if distance > 8000 { continue }
            let eta = max(distance * 1.3 / speed - Date().timeIntervalSince(last.1), 0)
            best = min(best ?? eta, eta)
        }
        liveSeconds[ride] = best
    }

    func rate(_ ride: Ride, crowdedness: Int, cleanliness: Int) async throws {
        struct Row: Encodable {
            let line_key: String
            let line_name: String
            let crowdedness: Int
            let cleanliness: Int
        }
        try await supabase.from("transit_ratings")
            .insert(Row(line_key: ride.key, line_name: ride.name, crowdedness: crowdedness, cleanliness: cleanliness))
            .execute()
        scores[ride.key] = nil
    }

    /// Where a rider's bus or train is, sent anonymously with a random id for this ride.
    func ping(_ ride: Ride, rideID: UUID, at location: CLLocationCoordinate2D) async {
        struct Row: Encodable {
            let ride_id: UUID
            let line_key: String
            let headsign: String?
            let lat: Double
            let lng: Double
        }
        _ = try? await supabase.from("transit_pings")
            .insert(Row(ride_id: rideID, line_key: ride.key, headsign: ride.headsign, lat: location.latitude, lng: location.longitude))
            .execute()
    }
}
