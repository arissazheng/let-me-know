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

    private struct Row: Encodable {
        var id: UUID?
        var sharer_name: String?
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
    }

    /// Starts sharing (or refreshes the route of an existing share) and returns the link to send.
    func start(route: SafeRoute, stops: [SearchSheet.Destination], from location: CLLocationCoordinate2D?, secondsLeft: Double) async throws -> URL {
        if let link {
            await update(route: route, stops: stops)
            return link
        }
        let id = UUID()
        try await supabase.from("route_shares").insert(Row(
            id: id,
            sharer_name: Self.firstName(),
            stops: Self.encode(stops),
            path: Self.encode(route.path),
            lat: location?.latitude,
            lng: location?.longitude,
            eta: Date().addingTimeInterval(secondsLeft)
        )).execute()
        self.id = id
        lastSent = Date()
        var components = URLComponents(url: AppConfig.shareWebURL, resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "share", value: id.uuidString.lowercased())]
        let link = components.url!
        self.link = link
        return link
    }

    /// Sends the student's position and arrival time, at most every 5 seconds.
    func update(location: CLLocationCoordinate2D, secondsLeft: Double) async {
        guard let id, Date().timeIntervalSince(lastSent) >= 5 else { return }
        lastSent = Date()
        try? await supabase.from("route_shares")
            .update(Row(lat: location.latitude, lng: location.longitude, eta: Date().addingTimeInterval(secondsLeft)))
            .eq("id", value: id)
            .execute()
    }

    /// After a re-plan or a change of stops, so the friend sees the new route.
    func update(route: SafeRoute, stops: [SearchSheet.Destination]) async {
        guard let id else { return }
        try? await supabase.from("route_shares")
            .update(Row(stops: Self.encode(stops), path: Self.encode(route.path)))
            .eq("id", value: id)
            .execute()
    }

    func stop() async {
        guard let id else { return }
        self.id = nil
        link = nil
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

    private static func encode(_ stops: [SearchSheet.Destination]) -> [Stop] {
        stops.map { Stop(name: $0.name, lat: $0.coordinate.latitude, lng: $0.coordinate.longitude) }
    }

    /// Rounded to about a meter, which keeps the row small.
    private static func encode(_ path: [CLLocationCoordinate2D]) -> [[Double]] {
        path.map { [($0.latitude * 1e5).rounded() / 1e5, ($0.longitude * 1e5).rounded() / 1e5] }
    }
}
