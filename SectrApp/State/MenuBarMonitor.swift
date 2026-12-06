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
    public var backgroundDailyScanEnabled: Bool {
        didSet {
            UserDefaults.standard.set(backgroundDailyScanEnabled, forKey: Keys.bgEnabled)
            configureBackgroundScheduler()
        }
    }
    public var backgroundACOnly: Bool {
        didSet { UserDefaults.standard.set(backgroundACOnly, forKey: Keys.bgACOnly) }
    }

    private var pollTimer: Timer?
    private var scheduler: NSBackgroundActivityScheduler?
    private weak var appModel: AppModel?

    private enum Keys {
        static let showFreeSpace = "sectr.menuBar.showFreeSpace"
        static let bgEnabled = "sectr.background.dailyEnabled"
        static let bgACOnly = "sectr.background.acOnly"
    }

    public init() {
        self.launchAtLogin = (SMAppService.mainApp.status == .enabled)
        self.showFreeSpaceInMenuBar = UserDefaults.standard.object(forKey: Keys.showFreeSpace) as? Bool ?? true
        self.backgroundDailyScanEnabled = UserDefaults.standard.object(forKey: Keys.bgEnabled) as? Bool ?? false
        self.backgroundACOnly = UserDefaults.standard.object(forKey: Keys.bgACOnly) as? Bool ?? true
        refreshCapacityFast()
        startFastPolling()
    }

    public func attach(appModel: AppModel) {
        self.appModel = appModel
        configureBackgroundScheduler()
    }

    /// Sub-millisecond `fstatfs` poll—never runs `volumeAvailableCapacityForImportantUsageKey` or disk scans.
    public func refreshCapacityFast() {
        volumeCapacity = VolumeTelemetry.statfsCapacity(path: "/")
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

    private func configureBackgroundScheduler() {
        scheduler?.invalidate()
        scheduler = nil
        guard backgroundDailyScanEnabled else { return }

        let bg = NSBackgroundActivityScheduler(identifier: "com.olixstudios.Sectr.dailyBackgroundScan")
        bg.repeats = true
        bg.interval = 86_400
        bg.tolerance = 3_600
        bg.qualityOfService = .background
        bg.schedule { [weak self] completion in
            Task { @MainActor in
                guard let self, let model = self.appModel else {
                    completion(.finished)
                    return
                }
                if self.backgroundACOnly && !PowerTelemetry.isOnACPower() {
                    completion(.deferred)
                    return
                }
                // Awaits the whole scan, so completion is reported only when it's really done.
                await model.runBackgroundIncrementalOrFullScan()
                completion(.finished)
            }
        }
        self.scheduler = bg
    }
}
