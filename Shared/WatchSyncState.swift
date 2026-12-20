import Foundation

/// Complete snapshot of what the watch should be showing, sent from the phone.
///
/// The phone is the single source of truth. Every change sends the whole
/// snapshot (never a delta), both as a live message and as the WatchConnectivity
/// application context, so a watch that missed messages, relaunched or was out
/// of range converges on the phone's state the next time it hears anything.
/// Timers are expressed as wall-clock deadlines so both devices count down to
/// the same instant without per-second messages.
struct WatchSyncState: Equatable, Sendable {
    /// Identifies one workout. Changes only when the phone starts a new workout.
    var workoutID: String
    var isActive: Bool
    /// Increases with every snapshot the phone sends; older snapshots are ignored.
    var sequence: Int = 0
    var sentAt: Date = .now

    // Current set
    var exerciseName: String = ""
    /// `CompletedSet.id` of the set the watch is showing, so "Done" on the watch
    /// completes exactly that set and never a different one.
    var setID: String = ""
    var setNumber: Int = 0
    var totalSets: Int = 0
    var setsCompleted: Int = 0
    var weight: Double = 0
    var targetReps: Int = 0
    var isAMRAP: Bool = false
    var isTimed: Bool = false
    var setType: String = "main"
    var repCountingEnabled: Bool = false

    // Rest timer
    var restEndsAt: Date?
    var restTotalSeconds: Int = 0
    var recoveryHR: Int?

    // Exercise timer (timed exercises such as planks)
    var exerciseTimerEndsAt: Date?

    /// Effort score (Apple's 1–10 scale) to save with the watch's HealthKit
    /// workout; only set on the final, inactive snapshot.
    var averageEffort: Double?

    static let messageType = "state"

    /// A snapshot that claims a workout is active but has not been refreshed for
    /// this long is treated as abandoned (for example, the phone app was killed
    /// mid-workout), so the watch does not stay stuck in a dead workout.
    static let staleAfter: TimeInterval = 4 * 60 * 60

    func isStale(now: Date = .now) -> Bool {
        isActive && now.timeIntervalSince(sentAt) > Self.staleAfter
    }

    /// Whether `incoming` should replace `current` on the watch.
    /// A different workout always wins; within a workout only newer sequences do.
    static func shouldApply(_ incoming: WatchSyncState, over current: WatchSyncState?) -> Bool {
        guard let current else { return true }
        if incoming.workoutID != current.workoutID { return incoming.sentAt >= current.sentAt }
        return incoming.sequence > current.sequence
    }

    // MARK: - Dictionary coding (WatchConnectivity only carries property-list types)

    func toDictionary() -> [String: Any] {
        var d: [String: Any] = [
            "type": Self.messageType,
            "workoutID": workoutID,
            "isActive": isActive,
            "sequence": sequence,
            "sentAt": sentAt.timeIntervalSince1970,
            "exerciseName": exerciseName,
            "setID": setID,
            "setNumber": setNumber,
            "totalSets": totalSets,
            "setsCompleted": setsCompleted,
            "weight": weight,
            "targetReps": targetReps,
            "isAMRAP": isAMRAP,
            "isTimed": isTimed,
            "setType": setType,
            "repCountingEnabled": repCountingEnabled,
            "restTotalSeconds": restTotalSeconds,
            // Understood by watch builds from before snapshot sync, so an
            // out-of-date watch app still starts/stops with the phone.
            "workoutActive": isActive && !isStale(),
        ]
        if let restEndsAt { d["restEndsAt"] = restEndsAt.timeIntervalSince1970 }
        if let recoveryHR { d["recoveryHR"] = recoveryHR }
        if let exerciseTimerEndsAt { d["exerciseTimerEndsAt"] = exerciseTimerEndsAt.timeIntervalSince1970 }
        if let averageEffort { d["averageEffort"] = averageEffort }
        return d
    }

    init(workoutID: String, isActive: Bool) {
        self.workoutID = workoutID
        self.isActive = isActive
    }

    init?(dictionary d: [String: Any]) {
        guard d["type"] as? String == Self.messageType,
              let workoutID = d["workoutID"] as? String,
              let isActive = d["isActive"] as? Bool,
              let sequence = d["sequence"] as? Int,
              let sentAt = d["sentAt"] as? Double
        else { return nil }
        self.workoutID = workoutID
        self.isActive = isActive
        self.sequence = sequence
        self.sentAt = Date(timeIntervalSince1970: sentAt)
        exerciseName = d["exerciseName"] as? String ?? ""
        setID = d["setID"] as? String ?? ""
        setNumber = d["setNumber"] as? Int ?? 0
        totalSets = d["totalSets"] as? Int ?? 0
        setsCompleted = d["setsCompleted"] as? Int ?? 0
        weight = d["weight"] as? Double ?? 0
        targetReps = d["targetReps"] as? Int ?? 0
        isAMRAP = d["isAMRAP"] as? Bool ?? false
        isTimed = d["isTimed"] as? Bool ?? false
        setType = d["setType"] as? String ?? "main"
        repCountingEnabled = d["repCountingEnabled"] as? Bool ?? false
        restEndsAt = (d["restEndsAt"] as? Double).map(Date.init(timeIntervalSince1970:))
        restTotalSeconds = d["restTotalSeconds"] as? Int ?? 0
        recoveryHR = d["recoveryHR"] as? Int
        exerciseTimerEndsAt = (d["exerciseTimerEndsAt"] as? Double).map(Date.init(timeIntervalSince1970:))
        averageEffort = d["averageEffort"] as? Double
    }
}
