import Foundation
import Supabase

/// Values injected from Config/Secrets.xcconfig through Info.plist.
enum AppConfig {
    static let googleMapsAPIKey = value("GoogleMapsAPIKey")
    static let supabaseURL = URL(string: value("SupabaseURL"))!
    static let supabaseAnonKey = value("SupabaseAnonKey")
    static let valhallaURL = URL(string: value("ValhallaURL"))!

    /// The web app, where a friend opens a shared route (…/?share=<id>): Vercel's address for the v3 branch.
    static let shareWebURL = URL(string: "https://let-me-know-git-v3-arissa-zhengs-projects.vercel.app/")!

    /// Must also be listed under Supabase → Authentication → URL Configuration → Redirect URLs.
    static let signInRedirect = URL(string: "letmeknow://login-callback")!

    private static func value(_ key: String) -> String {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String, !value.isEmpty else {
            fatalError("Missing \(key). Copy Config/Secrets.example.xcconfig to Config/Secrets.xcconfig and fill it in.")
        }
        return value
    }
}

let supabase = SupabaseClient(supabaseURL: AppConfig.supabaseURL, supabaseKey: AppConfig.supabaseAnonKey)
