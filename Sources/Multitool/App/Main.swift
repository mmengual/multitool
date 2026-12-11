import AppKit

@main
enum Main {
    static func main() {
        // `--menubar-dump`: prints the menu bar inventory and exits, without starting the app.
        if CommandLine.arguments.contains("--menubar-dump") {
            let (items, indicator) = MenuBarInventory.scan()
            for item in items {
                let x = String(format: "%7.1f", item.frame.minX)
                let width = String(format: "%6.1f", item.frame.width)
                print("\(x)  \(width)  \(item.appName)  \(item.label)\(item.isSystem ? "  [système]" : "")")
            }
            print("indicateur natif: \(indicator == nil ? "absent" : "présent"), total: \(items.count)")
            if !Permissions.accessibility { print("Accessibilité : absente") }
            exit(0)
        }
        // `--startup-dump`: prints the startup inventory (third-party items) and exits, without starting the app.
        if CommandLine.arguments.contains("--startup-dump") {
            StartupInventory.dump()
            exit(0)
        }
        // `--menubar-toggle`: opens or closes the native overflow by AXPress, without starting the app.
        if CommandLine.arguments.contains("--menubar-toggle") {
            if let cause = MenuBarOverflow.toggleSync() {
                print("toggle: \(cause)")
                exit(1)
            }
            print("toggle: ok")
            exit(0)
        }
        // `--activation-thief <seconds>`: started by `--capture-share-test --steal-activation`,
        // a 2nd process that takes the activation as another app would, without any window,
        // then quits. Nothing of the app starts.
        if let i = CommandLine.arguments.firstIndex(of: "--activation-thief") {
            let seconds = CommandLine.arguments.indices.contains(i + 1) ? Double(CommandLine.arguments[i + 1]) ?? 3 : 3
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            DispatchQueue.main.async { app.activate(ignoringOtherApps: true) }
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { exit(0) }
            app.run()
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
