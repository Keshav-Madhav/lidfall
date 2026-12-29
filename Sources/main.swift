import AppKit

// One binary, six roles: the checks, the update check, the one-time shader warm-up, the panel, Tidewall's live preview
// of it (the embed), and the agent.
let arguments = CommandLine.arguments
if arguments.contains("--check") { exit(Check.run(Array(arguments.dropFirst()))) }
if arguments.contains("--gpu-context") { exit(Check.printGPUContext()) }
if arguments.contains("--update") { exit(Update.runChild(manual: arguments.contains("manual"))) }
if arguments.contains("--warm") { exit(Warm.run()) }
if arguments.contains("--panel") { PanelApp.run() }
if let i = arguments.firstIndex(of: "--embed"), i + 1 < arguments.count { EmbedApp.run(arguments[i + 1]) }
if arguments.contains("--bare") {               // (--check resident: this binary as an empty AppKit app, the floor to measure against)
    NSApplication.shared.setActivationPolicy(.accessory)
    NSApp.run()
}

// the agent: one per user (a second copy opened by hand asks the first for its panel, and goes)
UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true])
if !Addon.isTestCopy, NSRunningApplication.runningApplications(withBundleIdentifier: "app.lidfall").contains(where: { $0.processIdentifier != getpid() }) {
    DistributedNotificationCenter.default().postNotificationName(Addon.Name.panelAction, object: nil, userInfo: ["id": Addon.id, "action": "open"],
                                                                 deliverImmediately: true)
    exit(0)
}
let app = NSApplication.shared
let agent = Agent()
app.delegate = agent
app.setActivationPolicy(.accessory)
app.run()
