import Foundation

/// A paired computer (port of SavedHost.kt). The raw collab link grants control of that computer's
/// agent, so it is never stored here: it lives in the Keychain under `id` (see `LinkStore`).
/// Everything in this struct is display metadata.
struct SavedHost: Codable, Hashable, Identifiable {
    /// Random UUID; also the Keychain account of the raw link.
    let id: String
    var name: String
    var relayHost: String
    var roomId: String
    var canWrite: Bool
    /// Epoch millis of the last successful connect, or nil if never connected.
    var lastConnectedMs: Int64?
    /// The agent session's title the last time it was seen (shown on Home instead of the relay host).
    var lastTitle: String?
}
