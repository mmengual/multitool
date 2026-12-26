import Combine
import Foundation
import IOKit.ps
import IOKit.pwr_mgt

/// Keeps the Mac awake and its screen on while the switch is on, so long tasks (Claude
/// Code sessions) go on without the user. Two power assertions, the mechanism of
/// `caffeinate`: no administrator rights, no setting of macOS changed, and macOS drops
/// them by itself when the app quits or crashes. They only hold back the idle sleep:
/// closing the lid still puts the Mac to sleep.
@MainActor
final class KeepAwake: ObservableObject {
    static let shared = KeepAwake()

    enum State: Equatable {
        case off
        case active
        /// Switched on, but the battery is low: the Mac sleeps as usual until it is plugged in.
        case pausedLowBattery
        /// macOS refused an assertion.
        case failed
    }

    /// On battery, the Mac gets its normal sleep back at this charge.
    nonisolated static let minimumCharge = 20

    @Published private(set) var state: State = .off
    @Published private(set) var power = PowerSource.current()

    private var enabled = false
    private var assertions: [IOPMAssertionID] = []
    private var powerSource: CFRunLoopSource?
    private var subscription: AnyCancellable?

    private init() {}

    func start() {
        guard subscription == nil else { return }
        observePower()
        subscription = Settings.shared.$keepAwakeEnabled
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] enabled in
                MainActor.assumeIsolated {
                    self?.enabled = enabled
                    self?.refresh()
                }
            }
    }

    /// What the switch and the power source ask for.
    nonisolated static func wanted(enabled: Bool, power: PowerSource) -> State {
        guard enabled else { return .off }
        // An unreadable charge doesn't stop the sessions.
        if power.onBattery, let charge = power.charge, charge <= minimumCharge { return .pausedLowBattery }
        return .active
    }

    private func refresh() {
        var next = Self.wanted(enabled: enabled, power: power)
        if next == .active {
            if !hold() { next = .failed }
        } else {
            release()
        }
        guard next != state else { return }
        state = next
        Log.keepAwake.notice("""
            keep awake: \(String(describing: next), privacy: .public), \
            on battery \(self.power.onBattery), charge \(self.power.charge ?? -1)
            """)
    }

    // MARK: Assertions

    /// Both or none.
    private func hold() -> Bool {
        guard assertions.isEmpty else { return true }
        // The screen one also holds back the screen saver, and the lock that follows it.
        for type in [kIOPMAssertPreventUserIdleSystemSleep, kIOPMAssertPreventUserIdleDisplaySleep] {
            var id = IOPMAssertionID(0)
            let result = IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                     "Multitool, anti-veille" as CFString, &id)
            guard result == kIOReturnSuccess else {
                Log.keepAwake.error("keep awake: \(type, privacy: .public) refused, code \(result)")
                release()
                return false
            }
            assertions.append(id)
        }
        return true
    }

    private func release() {
        for id in assertions { IOPMAssertionRelease(id) }
        assertions = []
    }

    // MARK: Power source

    /// macOS calls back when the Mac is plugged in or unplugged and when the charge changes.
    private func observePower() {
        let callback: IOPowerSourceCallbackType = { _ in
            // The source is on the main run loop.
            MainActor.assumeIsolated { KeepAwake.shared.powerChanged() }
        }
        guard let source = IOPSNotificationCreateRunLoopSource(callback, nil)?.takeRetainedValue() else {
            Log.keepAwake.error("keep awake: power source changes not observed")
            return
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        powerSource = source
    }

    private func powerChanged() {
        let current = PowerSource.current()
        guard current != power else { return }
        power = current
        refresh()
    }

    // MARK: Demo

    /// `--keep-awake-demo`: goes through the switch and simulated power sources, without
    /// writing the settings, and checks each time the assertions macOS lists for this process.
    func runDemo() {
        let real = (enabled, power)
        let steps: [(String, Bool, PowerSource, State)] = [
            ("switched off", false, .init(onBattery: false, charge: 100), .off),
            ("on, plugged in", true, .init(onBattery: false, charge: 100), .active),
            ("unplugged at 50 %", true, .init(onBattery: true, charge: 50), .active),
            ("battery at 21 %", true, .init(onBattery: true, charge: 21), .active),
            ("battery at 20 %", true, .init(onBattery: true, charge: 20), .pausedLowBattery),
            ("battery at 5 %", true, .init(onBattery: true, charge: 5), .pausedLowBattery),
            ("plugged in at 5 %", true, .init(onBattery: false, charge: 5), .active),
            ("on battery, unreadable charge", true, .init(onBattery: true, charge: nil), .active),
            ("switched off again", false, .init(onBattery: false, charge: 100), .off),
        ]
        var failed = 0
        for (name, on, source, expected) in steps {
            enabled = on
            power = source
            refresh()
            let listed = Self.listedAssertions()
            let ok = state == expected && listed == (expected == .active ? 2 : 0)
            if !ok { failed += 1 }
            Log.keepAwake.notice("""
                keep awake demo: \(ok ? "PASS" : "FAIL", privacy: .public) \(name, privacy: .public): \
                \(String(describing: self.state), privacy: .public), \(listed) assertion(s) listed by macOS
                """)
        }
        (enabled, power) = real
        refresh()
        Log.keepAwake.notice("keep awake demo: \(steps.count - failed) passed, \(failed) failed")
    }

    private static func listedAssertions() -> Int {
        var result: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&result) == kIOReturnSuccess,
              let all = result?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return -1 }
        let ours = all[NSNumber(value: getpid())] ?? []
        return ours.filter { $0[kIOPMAssertionNameKey] as? String == "Multitool, anti-veille" }.count
    }
}
