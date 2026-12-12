import Foundation

/// How long ago something changed, in buckets a legend can name. The charts color by bucket, not by
/// a continuous scale, so "what does this color mean" always has a one-line answer.
public enum AgeBucket: Int, CaseIterable, Sendable {
    case week, month, halfYear, year, threeYears, older, unknown

    public static func bucket(modTime: UInt32, now: UInt32) -> AgeBucket {
        // No date recorded: say so instead of pretending it is old or new.
        guard modTime > 0 else { return .unknown }
        guard now > modTime else { return .week }
        let days = Double(now - modTime) / 86_400.0
        switch days {
        case ..<7: return .week
        case ..<30: return .month
        case ..<180: return .halfYear
        case ..<365: return .year
        case ..<1095: return .threeYears
        default: return .older
        }
    }

    public var label: String {
        switch self {
        case .week: "This week"
        case .month: "This month"
        case .halfYear: "Last 6 months"
        case .year: "Last year"
        case .threeYears: "1 to 3 years"
        case .older: "3+ years"
        case .unknown: "Unknown date"
        }
    }
}

/// What state an item is in. One category per item, chosen by a fixed precedence, so a folder that
/// is both compressed and protected always reads the same way.
public enum StatusCategory: Int, CaseIterable, Sendable {
    case cloudOnly, protected, compressed, duplicate, normal

    public static func category(flags: NodeFlags) -> StatusCategory {
        if flags.contains(.isDataless) || flags.contains(.isDatalessDir) { return .cloudOnly }
        if flags.contains(.isInaccessible) { return .protected }
        if flags.contains(.isCompressed) { return .compressed }
        if flags.contains(.isHardLinkDup) { return .duplicate }
        return .normal
    }

    public var label: String {
        switch self {
        case .cloudOnly: "Cloud only"
        case .protected: "Protected or skipped"
        case .compressed: "Compressed"
        case .duplicate: "Hard-link duplicate"
        case .normal: "Everything else"
        }
    }

    /// An SF Symbol that goes with the label wherever the category is named, so color is never alone.
    public var symbolName: String {
        switch self {
        case .cloudOnly: "icloud"
        case .protected: "lock.fill"
        case .compressed: "arrow.down.right.and.arrow.up.left"
        case .duplicate: "link"
        case .normal: "circle.fill"
        }
    }
}
