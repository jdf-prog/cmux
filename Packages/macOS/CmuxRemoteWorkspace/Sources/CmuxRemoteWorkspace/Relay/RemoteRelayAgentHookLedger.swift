public import Foundation
internal import os

/// Markers on a hook event the remote host kept while the relay was down and
/// is now sending again. They describe delivery only and grant nothing: the
/// event passes the same owner and contract checks as a live one.
public struct RemoteRelayAgentHookReplay: Equatable, Sendable {
    static let maximumMissedCount = 1_000_000

    /// The event was written to an earlier connection that never answered, so
    /// the app may already have it.
    public let isUncertain: Bool
    /// How many older events the remote host had to discard before this one.
    public let missedBefore: Int

    /// - Parameter parameters: Authorized request parameters.
    /// - Returns: `nil` for a live event.
    public init?(parameters: [String: Any]) {
        guard parameters["replayed"] as? Bool == true else { return nil }
        isUncertain = parameters["uncertain"] as? Bool == true
        missedBefore = min(max(parameters["missed_before"] as? Int ?? 0, 0), Self.maximumMissedCount)
    }
}

/// Remembers recently accepted relay hook events, so an event whose answer was
/// lost with the connection is not delivered twice.
///
/// Only events the remote host marks uncertain are compared. Two identical live
/// events (the same prompt sent twice) are both real and always pass.
public final class RemoteRelayAgentHookLedger: Sendable {
    private let capacity: Int
    private let accepted = OSAllocatedUnfairLock(initialState: [Int]())

    /// - Parameter capacity: How many accepted events to remember.
    public init(capacity: Int = 256) {
        self.capacity = capacity
    }

    /// Whether this is a repeat of an event the app already accepted.
    public func isRepeat(_ parameters: [String: Any]) -> Bool {
        guard RemoteRelayAgentHookReplay(parameters: parameters)?.isUncertain == true else { return false }
        let fingerprint = Self.fingerprint(parameters)
        return accepted.withLock { $0.contains(fingerprint) }
    }

    /// Records an event after the delivery queue took it.
    public func recordAccepted(_ parameters: [String: Any]) {
        let fingerprint = Self.fingerprint(parameters)
        accepted.withLock { accepted in
            accepted.append(fingerprint)
            if accepted.count > capacity { accepted.removeFirst(accepted.count - capacity) }
        }
    }

    private static func fingerprint(_ parameters: [String: Any]) -> Int {
        var hasher = Hasher()
        for key in ["workspace_id", "surface_id", "agent", "subcommand", "payload"] {
            hasher.combine(parameters[key] as? String)
        }
        return hasher.finalize()
    }
}
