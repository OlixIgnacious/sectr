import os

/// Unified-logging channels for Sectr. Watch live with:
///
///     log stream --level info --predicate 'subsystem == "com.olixstudios.Sectr"'
///
/// Paths are logged `.public` so they are readable in Console without a profile; logs stay on this Mac.
public enum SectrLog {
    public static let subsystem = "com.olixstudios.Sectr"

    /// Full scans: start, permission preflight, completion and duration.
    public static let scan = Logger(subsystem: subsystem, category: "scan")
    /// FSEvents batches: what changed, what was ignored, what was rescanned.
    public static let fsevents = Logger(subsystem: subsystem, category: "fsevents")
    /// Overlay maintenance: idle compaction and snapshot persistence.
    public static let overlay = Logger(subsystem: subsystem, category: "overlay")
    /// Dev & AI Bloat refreshes.
    public static let devBloat = Logger(subsystem: subsystem, category: "devbloat")
    /// Review List and Trash actions, including blocked items.
    public static let trash = Logger(subsystem: subsystem, category: "trash")

    /// Milliseconds elapsed since `start` (a `ContinuousClock` instant).
    public static func elapsedMs(since start: ContinuousClock.Instant) -> Int {
        let d = ContinuousClock.now - start
        return Int(d.components.seconds * 1_000 + d.components.attoseconds / 1_000_000_000_000_000)
    }
}
