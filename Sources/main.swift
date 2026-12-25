import AppKit

// One binary, five roles: the checks, the update check, the one-time shader warm-up, the panel, and the agent.
let arguments = CommandLine.arguments
if arguments.contains("--check") { exit(Check.run(Array(arguments.dropFirst()))) }
if arguments.contains("--gpu-context") { exit(Check.printGPUContext()) }
if arguments.contains("--update") { exit(Update.runChild(manual: arguments.contains("manual"))) }
if arguments.contains("--warm") { exit((try? Renderer()).map { $0.prepareAll(); return 0 } ?? 1) }
if arguments.contains("--panel") { PanelApp.run() }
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
