import Foundation
import IOKit.ps

/// Where the Mac draws its power from, as macOS reports it.
struct PowerSource: Equatable {
    var onBattery: Bool
    /// Charge of the internal battery, 0 to 100. nil: no battery, or not readable.
    var charge: Int?

    /// Plugged in when macOS says nothing: a Mac without a battery reports no source.
    static func current() -> PowerSource {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else {
            return PowerSource(onBattery: false, charge: nil)
        }
        let providing = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?
        let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] ?? []
        let charge = list.lazy.compactMap { source -> Int? in
            guard let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let now = d[kIOPSCurrentCapacityKey] as? Int,
                  let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { return nil }
            return Int((Double(now) / Double(max) * 100).rounded())
        }.first
        return PowerSource(onBattery: providing == kIOPSBatteryPowerValue, charge: charge)
    }
}
