import Foundation
import Observation
import SectrCore
import ServiceManagement

@Observable
@MainActor
public final class MenuBarMonitor {
    public var volumeCapacity: VolumeCapacity?
    public var lastGrowthSummary: String?
    public var launchAtLogin: Bool {
        didSet {
            guard launchAtLogin != oldValue else { return }
            updateLaunchAtLogin(enabled: launchAtLogin)
        }
    }
    public var showFreeSpaceInMenuBar: Bool {
        didSet { UserDefaults.standard.set(showFreeSpaceInMenuBar, forKey: Keys.showFreeSpace) }
    }
    private var pollTimer: Timer?
    private weak var appModel: AppModel?

    private enum Keys {
        static let showFreeSpace = "sectr.menuBar.showFreeSpace"
        /// Settings of the daily background scan, which was removed: Sectr rescans only when it starts.
        static let retired = ["sectr.background.dailyEnabled", "sectr.background.acOnly"]
    }

    public init() {
        self.launchAtLogin = (SMAppService.mainApp.status == .enabled)
        self.showFreeSpaceInMenuBar = UserDefaults.standard.object(forKey: Keys.showFreeSpace) as? Bool ?? true
        Keys.retired.forEach(UserDefaults.standard.removeObject(forKey:))
        refreshCapacityFast()
        startFastPolling()
    }

    public func attach(appModel: AppModel) {
        self.appModel = appModel
    }

    /// Sub-millisecond `fstatfs` poll—never runs `volumeAvailableCapacityForImportantUsageKey` or disk scans.
    public func refreshCapacityFast() {
        volumeCapacity = AppModel.isDemo ? DemoDisk.capacity : VolumeTelemetry.statfsCapacity(path: "/")
    }

    public var menuBarTitle: String {
        guard showFreeSpaceInMenuBar, let cap = volumeCapacity else {
            return ""
        }
        return SizeFormatter.string(fromBytes: cap.availableBytes)
    }

    private func startFastPolling() {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 15.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshCapacityFast()
            }
        }
        // Let macOS coalesce wake-ups with other timers.
        pollTimer?.tolerance = 5.0
    }

    private func updateLaunchAtLogin(enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        }
    }
}
