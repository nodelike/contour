import Foundation

/// On-disk layout of `profiles.json`.
struct ProfileDocument: Codable {
    static let currentVersion = 1

    var version: Int
    var profiles: [EQProfile]
    var deviceBindings: [String: UUID]
}
