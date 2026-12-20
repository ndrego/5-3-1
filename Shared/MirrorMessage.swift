import Foundation

/// Encoding for messages sent over a mirrored HKWorkoutSession
/// (`sendDataToRemoteWorkoutSession`). The payloads are the same dictionaries
/// the apps send over WatchConnectivity, so both routes share one handler.
///
/// The mirror channel keeps working while the watch app is in the background
/// with the screen off, which WatchConnectivity messages don't; it only exists
/// while the watch's workout session is running, so WatchConnectivity stays
/// the fallback (and application context the durable copy of the state).
enum MirrorMessage {
    /// HealthKit allows 100 KB per 10 s on this channel. Bigger messages
    /// (calibration recordings) go over WatchConnectivity instead.
    static let maxSize = 16 * 1024

    static func encode(_ message: [String: Any]) -> Data? {
        guard let data = try? PropertyListSerialization.data(fromPropertyList: message, format: .binary, options: 0),
              data.count <= maxSize else { return nil }
        return data
    }

    static func decode(_ data: Data) -> [String: Any]? {
        (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }
}
