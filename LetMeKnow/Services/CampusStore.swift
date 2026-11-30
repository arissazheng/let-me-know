import Foundation
import Observation
import Supabase

/// The signed-in student's campus: its name, center, police line, and safety resources. A campus
/// seen for the first time is looked up by the campus-info Edge Function; this waits for it.
@MainActor
@Observable
final class CampusStore {
    private(set) var campus: Campus?
    private(set) var errorMessage: String?
    /// Goes up each time the campus's streetlights are loaded, so the map redraws its glow.
    private(set) var streetlightsVersion = 0

    var isSettingUp: Bool { campus.map { $0.status == .pending || $0.status == .generating } ?? true }

    func load(for email: String?) async {
        guard let domain = Campus.domain(of: email) else { return }
        var askedForLookup = false
        // A new campus takes about a minute; check every few seconds for up to five minutes.
        for _ in 0..<60 {
            do {
                let rows: [Campus] = try await supabase.from("campuses").select().eq("domain", value: domain).execute().value
                campus = rows.first
                errorMessage = nil
            } catch {
                errorMessage = "Couldn't load your campus: \(error.localizedDescription)"
            }
            if campus?.status == .ready {
                await loadStreetlights(domain: domain)
                return
            }
            if campus?.status == .failed && askedForLookup { return }
            if !askedForLookup, campus?.status != .generating {
                askedForLookup = true
                _ = try? await supabase.functions.invoke("campus-info")
                continue
            }
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
        }
    }

    /// The campus's own streetlights: bundled for UC Berkeley, downloaded for everyone else once
    /// campus-streetlights has found them (asking it to look the first time).
    private func loadStreetlights(domain: String) async {
        if domain == "berkeley.edu" { return }
        StreetlightIndex.shared.replace(with: [])
        streetlightsVersion += 1
        var askedForLookup = false
        for _ in 0..<60 {
            switch campus?.streetlightsStatus {
            case .ready:
                let url = AppConfig.supabaseURL.appending(path: "storage/v1/object/public/streetlights/\(domain).json")
                if let (data, _) = try? await URLSession.shared.data(from: url),
                   let rows = try? JSONDecoder().decode([[Double]].self, from: data) {
                    StreetlightIndex.shared.replace(with: rows)
                    streetlightsVersion += 1
                }
                return
            case .none?, nil:
                return
            case .failed? where askedForLookup:
                return
            default:
                break
            }
            if !askedForLookup, campus?.streetlightsStatus != .generating {
                askedForLookup = true
                _ = try? await supabase.functions.invoke("campus-streetlights")
            } else {
                try? await Task.sleep(for: .seconds(5))
            }
            guard !Task.isCancelled else { return }
            let rows: [Campus]? = try? await supabase.from("campuses").select().eq("domain", value: domain).execute().value
            if let row = rows?.first { campus = row }
        }
    }
}
