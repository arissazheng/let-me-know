import CoreLocation
import Foundation
import Observation
import Supabase

/// Live reports from the last 24 hours (F3), filing new ones (F4), and realtime inserts (F8).
@MainActor
@Observable
final class ReportsStore {
    private(set) var reports: [Report] = []
    /// The most recent report another student filed while the app was open.
    private(set) var latestLiveReport: Report?
    var errorMessage: String?

    private var channel: RealtimeChannelV2?
    /// Reports filed from this phone, so they don't notify their own reporter.
    private var ownReportIDs: Set<UUID> = []

    func load() async {
        do {
            let response = try await supabase.from("live_reports").select().execute()
            reports = try JSONDecoder().decode([Report].self, from: response.data)
        } catch {
            errorMessage = "Couldn't load reports: \(error.localizedDescription)"
        }
    }

    func listen() async {
        let channel = supabase.channel("reports")
        self.channel = channel
        let inserts = channel.postgresChange(InsertAction.self, schema: "public", table: "reports")
        do {
            try await channel.subscribeWithError()
        } catch {
            errorMessage = "Live updates unavailable: \(error.localizedDescription)"
            return
        }
        for await insert in inserts {
            guard let report = try? insert.decodeRecord(as: Report.self, decoder: JSONDecoder()) else { continue }
            if !reports.contains(where: { $0.id == report.id }) {
                reports.append(report)
            }
            latestLiveReport = report
            if UserDefaults.standard.bool(forKey: PreferenceKey.notifyNewReports), !ownReportIDs.contains(report.id) {
                Notifier.shared.notify(about: report)
            }
        }
    }

    /// F4: uploads any photos/videos, looks up the street, then files the report.
    /// A blank title is replaced by one an AI writes from the description.
    func submit(title: String, description: String, at coordinate: CLLocationCoordinate2D, media: [PickedMedia]) async throws {
        async let aiTitle = title.isEmpty ? Self.generateTitle(for: description) : nil
        let bucket = supabase.storage.from("report-media")
        var uploaded: [Report.MediaItem] = []
        for item in media {
            let path = "\(UUID().uuidString).\(item.fileExtension)"
            _ = try await bucket.upload(path, data: item.data, options: FileOptions(contentType: item.contentType))
            uploaded.append(.init(url: try bucket.getPublicURL(path: path), type: item.type))
        }
        let id = UUID()
        ownReportIDs.insert(id)
        let row = NewReport(
            id: id,
            lat: coordinate.latitude,
            lng: coordinate.longitude,
            title: title.isEmpty ? await aiTitle : title,
            description: description,
            media: uploaded,
            mediaURL: uploaded.first?.url.absoluteString,
            mediaType: uploaded.first?.type,
            placeName: await Self.streetName(at: coordinate)
        )
        try await supabase.from("reports").insert(row).execute()
    }

    /// Checks a report for slurs, hateful language, and profiling before it's posted
    /// (supabase/functions/check-report). Returns why it can't be posted, or nil if it can.
    /// If the check itself fails, the report goes through: a safety report shouldn't wait on it.
    static func check(title: String, description: String) async -> String? {
        struct Body: Encodable { let title: String; let description: String }
        struct Result: Decodable { let allowed: Bool; let reason: String? }
        let result: Result? = try? await supabase.functions.invoke(
            "check-report",
            options: FunctionInvokeOptions(body: Body(title: title, description: description))
        )
        guard let result, !result.allowed else { return nil }
        return result.reason ?? "This report has language that can't be posted. Please edit it."
    }

    /// A short title summarizing the description (supabase/functions/generate-title); nil if it fails.
    private static func generateTitle(for description: String) async -> String? {
        struct Body: Encodable { let description: String }
        struct Result: Decodable { let title: String? }
        let result: Result? = try? await supabase.functions.invoke(
            "generate-title",
            options: FunctionInvokeOptions(body: Body(description: description))
        )
        return result?.title
    }

    /// The street at a point, from OpenStreetMap (Nominatim); nil if the lookup fails.
    private static func streetName(at c: CLLocationCoordinate2D) async -> String? {
        var request = URLRequest(url: URL(string: "https://nominatim.openstreetmap.org/reverse?format=jsonv2&zoom=17&lat=\(c.latitude)&lon=\(c.longitude)")!)
        request.setValue("LetMeKnow/0.2 (UC Berkeley class prototype)", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let address = json["address"] as? [String: Any]
        else { return nil }
        return (address["road"] ?? address["pedestrian"] ?? address["footway"]) as? String
    }
}

struct PickedMedia {
    let data: Data
    let type: Report.MediaType
    let fileExtension: String
    let contentType: String
}
