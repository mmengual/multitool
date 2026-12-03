import Foundation

/// The service the privileged helper offers to Multitool over XPC. Most of it
/// only reads: counters that macOS keeps for every process and that a normal
/// user cannot read for root's, and the background items list (`sfltool dumpbtm`).
/// The only changes it makes are switching a third-party launchd daemon off or
/// back on, behind an Authorization Services token for `HelperIdentity.daemonsRight`.
/// The app sends a label and that token, never a path: the helper finds the
/// daemon's plist and program itself, and refuses Apple's services.
@objc public protocol MonitorHelperProtocol {
    /// Protocol version and the helper's executable modification date, so the
    /// app can tell an old helper still running after an update.
    func identity(reply: @escaping (Int, Double) -> Void)

    /// One sample of every process, JSON-encoded `ProcessSnapshot`.
    func snapshot(reply: @escaping (Data) -> Void)

    /// Raw UTF-8 output of `/usr/bin/sfltool dumpbtm` (background task
    /// management records), empty on failure. Needs root, read only, no argument.
    func backgroundItems(reply: @escaping (Data) -> Void)

    /// Switches the third-party daemon `label` off (`launchctl disable`), then
    /// stops it if it is loaded. `authorization` is the 32-byte external form
    /// of an authorization holding `daemonsRight`. `reply(ok, message)`: `ok`
    /// says the launchd switch changed, `message` is empty when everything
    /// worked, else a French error (`ok == false`) or warning (`ok == true`).
    func disableDaemon(_ label: String, authorization: Data, reply: @escaping (Bool, String) -> Void)

    /// Switches the third-party daemon `label` back on (`launchctl enable`),
    /// then loads it when `bootstrap` is true, it has a plist and isn't loaded.
    /// Same token and reply as `disableDaemon`.
    func enableDaemon(_ label: String, bootstrap: Bool, authorization: Data, reply: @escaping (Bool, String) -> Void)

    /// Asks the helper to exit, so launchd starts the up-to-date binary on the
    /// next request. Used after an update.
    func exitForUpdate()
}

public enum HelperIdentity {
    public static let protocolVersion = 3
    public static let label = "com.mmengual.multitool.helper"
    public static let machService = "com.mmengual.multitool.helper"
    public static let plistName = "com.mmengual.multitool.helper.plist"
    public static let teamID = "UGUP3H993V"

    /// Multitool's own right in the macOS authorization database, registered by
    /// the helper: an administrator authenticates, valid 300 s, not shared.
    public static let daemonsRight = "com.mmengual.multitool.startup.daemons"

    /// Only Multitool, signed with this team's certificate, may connect to the helper.
    public static let clientRequirement =
        "identifier \"com.mmengual.multitool\" and anchor apple generic and certificate leaf[subject.OU] = \"\(teamID)\""

    /// And the app only talks to a helper signed the same way.
    public static let helperRequirement =
        "identifier \"\(label)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(teamID)\""
}
