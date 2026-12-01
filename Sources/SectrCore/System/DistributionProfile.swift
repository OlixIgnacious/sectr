import Foundation
import os

public enum DistributionChannel: String, Sendable {
    case direct
    case appStore
}

/// Process-wide distribution mode configured once at launch (`AppModel` / `SectrApp`).
/// Keeps `SectrCore` testable via SwiftPM while letting App Store builds enforce sandbox-safe behavior.
public enum DistributionProfile {
    private static let channelLock = OSAllocatedUnfairLock<DistributionChannel>(initialState: .direct)

    public static var current: DistributionChannel {
        channelLock.withLock { $0 }
    }

    public static var isAppStore: Bool {
        current == .appStore
    }

    public static func configure(_ channel: DistributionChannel) {
        channelLock.withLock { $0 = channel }
    }
}
