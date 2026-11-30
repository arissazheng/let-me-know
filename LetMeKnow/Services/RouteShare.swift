import CoreLocation
import Foundation
import Observation
import Supabase

/// Shares the student's route and live position with a friend through a link
/// (see 007_route_shares.sql). The friend opens it on the web, with no account.
@MainActor
@Observable
final class RouteShare {
    private(set) var link: URL?
    var isSharing: Bool { link != nil }

    private var id: UUID?
    private var lastSent = Date.distantPast
    /// The route and stops being shared, to work out the time to each stop as the student moves.
    private var route: SafeRoute?
    private var stops: [SearchSheet.Destination] = []

    private struct Row: Encodable {
        var id: UUID?
        var sharer_name: String?
        var mode: String?
        var stops: [Stop]?
        var path: [[Double]]?
        var lat: Double?
        var lng: Double?
        var eta: Date?
        var ended_at: Date?
    }

    private struct Stop: Encodable {
        let name: String
        let lat: Double
        let lng: Double
        /// When the student should get there; nil once they have.
        let eta: Date?
        let arrived: Bool
    }

    /// Starts sharing (or refreshes the route of an existing share) and returns the link to send.
    func start(route: SafeRoute, stops: [SearchSheet.Destination], from location: CLLocationCoordinate2D?) async throws -> URL {
        if let link {
            await update(route: route, stops: stops, at: location)
            return link
        }
        self.route = route
        self.stops = stops
        let id = UUID()
        let encoded = encodeStops(at: location)
        try await supabase.from("route_shares").insert(Row(
            id: id,
            sharer_name: Self.firstName(),
            mode: route.mode.rawValue,
            stops: encoded,
            path: Self.encode(route.path),
            lat: location?.latitude,
            lng: location?.longitude,
            eta: encoded.last?.eta
        )).execute()
        self.id = id
        lastSent = Date()
        var components = URLComponents(url: AppConfig.shareWebURL, resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "share", value: id.uuidString.lowercased())]
        let link = components.url!
        self.link = link
        return link
    }

    /// Sends the student's position and the time to each stop, at most every 5 seconds.
    func update(location: CLLocationCoordinate2D) async {
        guard let id, Date().timeIntervalSince(lastSent) >= 5 else { return }
        lastSent = Date()
        let encoded = encodeStops(at: location)
        try? await supabase.from("route_shares")
            .update(Row(stops: encoded, lat: location.latitude, lng: location.longitude, eta: encoded.last?.eta))
            .eq("id", value: id)
            .execute()
    }

    /// After a re-plan, a change of stops, or a new travel mode, so the friend sees the new route.
    func update(route: SafeRoute, stops: [SearchSheet.Destination], at location: CLLocationCoordinate2D?) async {
        guard let id else { return }
        self.route = route
        self.stops = stops
        let encoded = encodeStops(at: location)
        try? await supabase.from("route_shares")
            .update(Row(mode: route.mode.rawValue, stops: encoded, path: Self.encode(route.path), eta: encoded.last?.eta))
            .eq("id", value: id)
            .execute()
    }

    func stop() async {
        guard let id else { return }
        self.id = nil
        link = nil
        route = nil
        try? await supabase.from("route_shares").update(Row(ended_at: Date())).eq("id", value: id).execute()
    }

    /// "Arissa" from the Google account's name, or the start of the email address.
    private static func firstName() -> String? {
        let user = supabase.auth.currentUser
        if let full = user?.userMetadata["full_name"]?.stringValue, let first = full.split(separator: " ").first {
            return String(first)
        }
        return user?.email?.split(separator: "@").first.map(String.init)
    }

    /// Each stop with when the student should reach it, from where they are now.
    private func encodeStops(at location: CLLocationCoordinate2D?) -> [Stop] {
        let seconds = location.flatMap { route?.secondsToStops(from: $0) }
        var elapsed = 0.0
        return stops.enumerated().map { i, stop in
            let left: Double?
            if let seconds, i < seconds.count {
                left = seconds[i]
            } else {
                elapsed += route?.legs[safe: i]?.seconds ?? 0
                left = elapsed
            }
            return Stop(
                name: stop.name, lat: stop.coordinate.latitude, lng: stop.coordinate.longitude,
                eta: left.map { Date().addingTimeInterval($0) }, arrived: left == nil
            )
        }
    }

    /// Rounded to about a meter, which keeps the row small.
    private static func encode(_ path: [CLLocationCoordinate2D]) -> [[Double]] {
        path.map { [($0.latitude * 1e5).rounded() / 1e5, ($0.longitude * 1e5).rounded() / 1e5] }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
