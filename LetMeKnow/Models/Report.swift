import CoreLocation
import Foundation

/// A student-filed safety report (F3, F4).
struct Report: Identifiable, Decodable, Equatable {
    let id: UUID
    let lat: Double
    let lng: Double
    let description: String
    let mediaURL: URL?
    let mediaType: MediaType?
    let createdAt: Date
    let isDemo: Bool
    /// v2: optional title, any number of photos/videos, and the street it's on.
    let title: String?
    let media: [MediaItem]
    let placeName: String?

    enum MediaType: String, Codable {
        case image, video
    }

    struct MediaItem: Codable, Equatable, Hashable {
        let url: URL
        let type: MediaType
    }

    /// All attachments, including a v1 report's single media_url.
    var attachments: [MediaItem] {
        if !media.isEmpty { return media }
        return mediaURL.map { [MediaItem(url: $0, type: mediaType ?? .image)] } ?? []
    }

    var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lng) }

    enum CodingKeys: String, CodingKey {
        case id, lat, lng, description
        case mediaURL = "media_url"
        case mediaType = "media_type"
        case createdAt = "created_at"
        case isDemo = "is_demo"
        case title, media
        case placeName = "place_name"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        lat = try c.decode(Double.self, forKey: .lat)
        lng = try c.decode(Double.self, forKey: .lng)
        description = try c.decode(String.self, forKey: .description)
        mediaURL = try c.decodeIfPresent(String.self, forKey: .mediaURL).flatMap(URL.init(string:))
        mediaType = try c.decodeIfPresent(MediaType.self, forKey: .mediaType)
        isDemo = try c.decodeIfPresent(Bool.self, forKey: .isDemo) ?? false
        title = try c.decodeIfPresent(String.self, forKey: .title)
        media = (try? c.decodeIfPresent([MediaItem].self, forKey: .media)) ?? []
        placeName = try c.decodeIfPresent(String.self, forKey: .placeName)
        // PostgREST and Realtime format timestamps slightly differently, so parse leniently.
        let raw = try c.decode(String.self, forKey: .createdAt)
        guard let date = Report.parseTimestamp(raw) else {
            throw DecodingError.dataCorruptedError(forKey: .createdAt, in: c, debugDescription: "Bad timestamp \(raw)")
        }
        createdAt = date
    }

    static func parseTimestamp(_ raw: String) -> Date? {
        var text = raw.replacingOccurrences(of: " ", with: "T")
        // Postgres may emit "+00" offsets; ISO 8601 wants "+00:00".
        if let range = text.range(of: #"[+-]\d{2}$"#, options: .regularExpression) {
            text.replaceSubrange(range, with: text[range] + ":00")
        }
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return withFraction.date(from: text) ?? plain.date(from: text)
    }
}

struct NewReport: Encodable {
    /// Chosen here so the app knows which live reports are its own.
    let id: UUID
    let lat: Double
    let lng: Double
    let title: String?
    let description: String
    let media: [Report.MediaItem]
    /// v1 apps read the first attachment from these columns.
    let mediaURL: String?
    let mediaType: Report.MediaType?
    let placeName: String?

    enum CodingKeys: String, CodingKey {
        case id, lat, lng, title, description, media
        case mediaURL = "media_url"
        case mediaType = "media_type"
        case placeName = "place_name"
    }
}

/// Reports that are probably about the same incident: filed within 150 m and an hour of another
/// report in the group. They share one pin on the map, and their details can be swiped through.
struct ReportGroup: Identifiable {
    /// Newest first.
    let reports: [Report]

    /// Changes whenever a report joins or leaves, so the map redraws the pin.
    var id: String { reports.map(\.id.uuidString).sorted().joined(separator: ",") }

    var coordinate: CLLocationCoordinate2D {
        .init(
            latitude: reports.map(\.lat).reduce(0, +) / Double(reports.count),
            longitude: reports.map(\.lng).reduce(0, +) / Double(reports.count)
        )
    }

    static let radius: CLLocationDistance = 150
    static let window: TimeInterval = 60 * 60

    static func group(_ reports: [Report]) -> [ReportGroup] {
        var groups: [[Report]] = []
        for report in reports.sorted(by: { $0.createdAt < $1.createdAt }) {
            let here = CLLocation(latitude: report.lat, longitude: report.lng)
            let match = groups.firstIndex { members in
                members.contains { other in
                    abs(other.createdAt.timeIntervalSince(report.createdAt)) <= window
                        && CLLocation(latitude: other.lat, longitude: other.lng).distance(from: here) <= radius
                }
            }
            if let match { groups[match].append(report) } else { groups.append([report]) }
        }
        return groups.map { ReportGroup(reports: $0.sorted { $0.createdAt > $1.createdAt }) }
    }
}
