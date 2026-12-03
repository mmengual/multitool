import Foundation

/// Readable names for well-known launchd labels, and the agents that deserve a
/// warning before they are switched off (docs/startup-lot1-brief.md, 3.2 and 3.3).
enum StartupLabels {
    /// Label → readable name. Exact labels first, then prefixes (ending with ".").
    static let known: [String: String] = [
        // Google
        "com.google.keystone.agent": "Mise à jour Google",
        "com.google.keystone.xpcservice": "Mise à jour Google (service)",
        "com.google.keystone.daemon": "Mise à jour Google (système)",
        "com.google.keystone.system.agent": "Mise à jour Google",
        "com.google.keystone.user.xpcservice": "Mise à jour Google (service)",
        "com.google.GoogleUpdater.wake": "Mise à jour Google (réveil)",
        "com.google.GoogleUpdater.wake.system": "Mise à jour Google (réveil, système)",
        "com.google.GoogleDrive.FinderSyncAPIExtension": "Google Drive (Finder)",
        // Microsoft
        "com.microsoft.update.agent": "Microsoft AutoUpdate",
        "com.microsoft.autoupdate.helper": "Microsoft AutoUpdate (assistant)",
        "com.microsoft.OneDriveStandaloneUpdater": "Mise à jour OneDrive",
        "com.microsoft.OneDriveStandaloneUpdaterDaemon": "Mise à jour OneDrive (système)",
        "com.microsoft.OneDriveUpdaterDaemon": "Mise à jour OneDrive (service)",
        "com.microsoft.OneDriveLauncher": "Lancement de OneDrive",
        "com.microsoft.OneDriveMigrationLauncher": "Migration OneDrive",
        "com.microsoft.SyncReporter": "Rapports de synchronisation OneDrive",
        "com.microsoft.teams.TeamsUpdaterDaemon": "Mise à jour Microsoft Teams",
        "com.microsoft.teams2.agent": "Agent Microsoft Teams",
        "com.microsoft.teams2.respawn": "Relance de Microsoft Teams",
        "com.microsoft.office.licensingV3.helper": "Licence Microsoft Office",
        "com.microsoft.EdgeUpdater.wake": "Mise à jour Microsoft Edge",
        // Zoom
        "us.zoom.updater": "Mise à jour Zoom",
        "us.zoom.updater.login.check": "Mise à jour Zoom (à l'ouverture de session)",
        "us.zoom.ZoomDaemon": "Service Zoom",
        // Adobe
        "com.adobe.AdobeCreativeCloud": "Adobe Creative Cloud",
        "com.adobe.ccxprocess": "Adobe Creative Cloud (processus)",
        "com.adobe.GC.Invoker-1.0": "Contrôle des licences Adobe",
        "com.adobe.ARMDC.Communicator": "Mise à jour Adobe Acrobat",
        "com.adobe.ARMDC.SMJobBlessHelper": "Mise à jour Adobe Acrobat (assistant)",
        "com.adobe.acc.installer.v2": "Installeur Adobe Creative Cloud",
        "com.adobe.agsservice": "Contrôle des licences Adobe",
        // Others
        "com.dropbox.DropboxMacUpdate.agent": "Mise à jour Dropbox",
        "com.dropbox.dropboxmacupdate.xpcservice": "Mise à jour Dropbox (service)",
        "com.valvesoftware.steamclean": "Nettoyage de Steam",
        "com.docker.helper": "Assistant Docker",
        "com.docker.vmnetd": "Réseau Docker",
        "com.docker.socket": "Socket Docker",
        "com.oracle.java.Java-Updater": "Mise à jour Java",
        "com.oracle.java.Helper-Tool": "Assistant Java",
        "com.spotify.webhelper": "Spotify (assistant web)",
        "com.spotify.client.startuphelper": "Lancement de Spotify",
        "com.cylancePROTECT": "CylancePROTECT (interface)",
        "com.cylance.agent_service": "CylancePROTECT (service)",
        "com.cylance.cylancees": "CylancePROTECT (sécurité du système)",
        "com.paloaltonetworks.gp.pangpa": "GlobalProtect (agent)",
        "com.paloaltonetworks.gp.pangps": "GlobalProtect (service)",
        "com.paloaltonetworks.gp.pangpsd": "GlobalProtect (daemon)",
        "com.vmware.deem.MacUIEvents": "Workspace ONE Intelligence (événements)",
        "com.vmware.deemd": "Workspace ONE Intelligence",
        "com.vmware.vmwetlm": "Télémétrie VMware",
        "com.objective-see.blockblock": "BlockBlock",
        "com.teamviewer.Helper": "Assistant TeamViewer",
        "com.citrix.ctxworkspaceupdater": "Mise à jour Citrix Workspace",
        "com.citrix.ctxusbd": "USB Citrix",
        "com.bjango.istatmenus.agent": "iStat Menus (agent)",
        "com.bjango.istatmenus.status": "iStat Menus (barre des menus)",
        "com.openssh.ssh-agent": "Agent SSH",
    ]

    /// Readable name from the shipped dictionary, nil when the label is unknown.
    static func knownName(_ label: String) -> String? {
        if let name = known[label] { return name }
        // Adobe and Dropbox sometimes add a hash or version after the label.
        if label.hasPrefix("com.adobe.ARMDCHelper.") { return "Mise à jour Adobe Acrobat" }
        if label.hasPrefix("com.adobe.GC.") { return "Contrôle des licences Adobe" }
        return nil
    }

    /// "org.openvpn.client" → "Openvpn client",
    /// "io.sipapp.Sip-setapp-LaunchAtLoginHelper" → "Sipapp Sip setapp Launch At Login Helper".
    static func cleaned(_ label: String) -> String {
        var parts = label.split(separator: ".").map(String.init)
        // Drop the top-level domain, keep the vendor: "client" alone says nothing.
        let tlds: Set<String> = ["com", "org", "net", "io", "us", "de", "fr", "cc", "co", "app", "dev", "me", "studio", "ch", "uk"]
        if parts.count > 1, tlds.contains(parts[0].lowercased()) { parts.removeFirst() }
        let joined = parts.joined(separator: " ")
        // Split camelCase and separators into words.
        var words = ""
        var previous: Character?
        for character in joined {
            if character == "-" || character == "_" { words.append(" "); previous = " "; continue }
            if let previous, character.isUppercase, previous.isLowercase { words.append(" ") }
            words.append(character)
            previous = character
        }
        let squeezed = words.split(separator: " ").joined(separator: " ")
        guard let first = squeezed.first else { return label }
        return first.uppercased() + squeezed.dropFirst()
    }

    /// Known security and device-management agents: substring (lowercased,
    /// matched against the label and the program path) → product name.
    private static let security: [(String, String)] = [
        ("cylance", "Cylance"),
        ("paloaltonetworks", "GlobalProtect"),
        ("globalprotect", "GlobalProtect"),
        ("com.vmware.deem", "Workspace ONE"),
        ("com.vmware.vmwetlm", "Workspace ONE"),
        ("workspace one", "Workspace ONE"),
        ("airwatch", "Workspace ONE"),
        ("com.vmware.hub", "Workspace ONE"),
        ("sophos", "Sophos"),
        ("crowdstrike", "CrowdStrike"),
        ("sentinelone", "SentinelOne"),
        ("jamf", "Jamf"),
        ("intune", "Microsoft Intune"),
        ("objective-see.blockblock", "BlockBlock"),
        ("blockblock", "BlockBlock"),
        ("kandji", "Kandji"),
    ]

    static func securityProduct(label: String?, path: String?) -> String? {
        let haystack = [label, path].compactMap { $0?.lowercased() }.joined(separator: "\n")
        guard !haystack.isEmpty else { return nil }
        return security.first { haystack.contains($0.0) }?.1
    }
}
