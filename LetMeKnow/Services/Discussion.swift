import Foundation
import Observation
import Supabase

/// One report's upvotes and comment section (009_comments_and_votes.sql). Comments are anonymous
/// to other students, like reports, and are checked the same way before they're posted.
@MainActor
@Observable
final class Discussion {
    struct Comment: Decodable, Identifiable {
        let id: UUID
        let body: String
        let createdAt: String
        var votes: Int
        var voted: Bool
        let mine: Bool

        enum CodingKeys: String, CodingKey {
            case id, body, votes, voted, mine
            case createdAt = "created_at"
        }

        var date: Date { Report.parseTimestamp(createdAt) ?? Date() }
    }

    let reportID: UUID
    private(set) var votes = 0
    private(set) var voted = false
    private(set) var comments: [Comment] = []
    private(set) var isLoading = true
    var errorMessage: String?

    init(reportID: UUID) {
        self.reportID = reportID
    }

    func load() async {
        defer { isLoading = false }
        struct Count: Decodable { let votes: Int; let voted: Bool }
        do {
            let counts: [Count] = try await supabase.rpc("report_vote_counts", params: ["ids": [reportID]]).execute().value
            votes = counts.first?.votes ?? 0
            voted = counts.first?.voted ?? false
            comments = try await supabase.rpc("report_discussion", params: ["report": reportID]).execute().value
        } catch {
            errorMessage = "Couldn't load comments: \(error.localizedDescription)"
        }
    }

    /// Upvotes the report, or takes the upvote back.
    func toggleVote() async {
        let wasVoted = voted
        voted.toggle()
        votes += voted ? 1 : -1
        do {
            if wasVoted {
                try await supabase.from("report_votes").delete().eq("report_id", value: reportID).execute()
            } else {
                try await supabase.from("report_votes").insert(["report_id": reportID]).execute()
            }
        } catch {
            voted = wasVoted
            votes += wasVoted ? 1 : -1
            errorMessage = "Couldn't save your upvote."
        }
    }

    func toggleVote(on comment: Comment) async {
        guard let i = comments.firstIndex(where: { $0.id == comment.id }) else { return }
        let wasVoted = comments[i].voted
        comments[i].voted.toggle()
        comments[i].votes += wasVoted ? -1 : 1
        do {
            if wasVoted {
                try await supabase.from("comment_votes").delete().eq("comment_id", value: comment.id).execute()
            } else {
                try await supabase.from("comment_votes").insert(["comment_id": comment.id]).execute()
            }
        } catch {
            if let j = comments.firstIndex(where: { $0.id == comment.id }) {
                comments[j].voted = wasVoted
                comments[j].votes += wasVoted ? 1 : -1
            }
            errorMessage = "Couldn't save your upvote."
        }
    }

    /// Posts a comment after the same check reports get. Returns why it can't be posted, or nil once it is.
    func post(_ text: String) async throws -> String? {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return nil }
        if let reason = await ReportsStore.check(title: "", description: body) { return reason }
        struct Row: Encodable { let id: UUID; let report_id: UUID; let body: String }
        let id = UUID()
        try await supabase.from("report_comments").insert(Row(id: id, report_id: reportID, body: String(body.prefix(500)))).execute()
        comments.append(Comment(id: id, body: body, createdAt: ISO8601DateFormatter().string(from: Date()), votes: 0, voted: false, mine: true))
        return nil
    }

    func delete(_ comment: Comment) async {
        do {
            try await supabase.from("report_comments").delete().eq("id", value: comment.id).execute()
            comments.removeAll { $0.id == comment.id }
        } catch {
            errorMessage = "Couldn't delete your comment."
        }
    }
}
