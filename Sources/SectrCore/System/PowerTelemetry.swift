import Foundation
import IOKit.ps

public enum PowerTelemetry {
    /// Returns true if the Mac is currently connected to external AC power (or is a desktop Mac without battery).
    public static func isOnACPower() -> Bool {
        if let details = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any],
           !details.isEmpty {
            return true
        }
        // Desktop Macs without an internal battery also return no adapter details; check battery presence.
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef],
              !list.isEmpty else {
            return true
        }
        for ps in list {
            if let desc = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
               let sourceState = desc[kIOPSPowerSourceStateKey as String] as? String {
                if sourceState == kIOPSACPowerValue as String {
                    return true
                }
            }
        }
        return false
    }
}
