import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var status: NSStatusItem?
    private let router = Router()
    private var signals: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ n: Notification) {
        let s = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength), m = NSMenu()
        s.button?.image = NSImage(systemSymbolName: "hifispeaker.and.homepod", accessibilityDescription: "Earshot") ?? NSImage(systemSymbolName: "speaker.wave.2", accessibilityDescription: "Earshot")
        m.delegate = self; m.autoenablesItems = false
        s.menu = m; status = s
        for number in [SIGTERM, SIGINT, SIGHUP] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            signals.append(source)
            source.resume()
        }
        router.start()
    }

    // Both Quit and the signal handlers terminate through AppKit.
    func applicationWillTerminate(_ n: Notification) { router.stopAll() }

    func menuNeedsUpdate(_ m: NSMenu) {
        m.removeAllItems()
        router.refresh()    // the permission can have been given since, and macOS doesn't say so
        if Permission.state == .denied {
            m.addItem(withTitle: "Earshot may not pass on sound", action: nil, keyEquivalent: "").isEnabled = false
            m.addItem(withTitle: "Open System Settings…", action: #selector(openSettings), keyEquivalent: "").target = self
            m.addItem(.separator())
        }

        let main = Audio.defaultOutput(), outputs = Audio.outputs().filter { !$0.uid.hasPrefix(Rules.ownDevicePrefix) }
        m.addItem(.sectionHeader(title: "Outputs"))
        for o in outputs {
            let i = m.addItem(withTitle: o.name, action: nil, keyEquivalent: "")
            i.state = o.id == main ? .on : .off; i.isEnabled = false
        }

        let choices = router.choices.all
        let apps = Rules.listed(choices: choices, apps: SoundApp.group(Audio.processes()), bundleID: Router.bundleID)
        m.addItem(.sectionHeader(title: "Apps"))
        if apps.isEmpty { m.addItem(withTitle: "Nothing", action: nil, keyEquivalent: "").isEnabled = false }
        for app in apps {
            let i = m.addItem(withTitle: app.name, action: nil, keyEquivalent: "")
            i.image = NSWorkspace.shared.icon(forFile: app.path)
            i.image?.size = NSSize(width: 16, height: 16)
            guard let id = Router.bundleID(app) ?? choices.values.first(where: { $0.appPath == app.path })?.bundleID, !id.isEmpty else { i.isEnabled = false; continue }
            let sub = NSMenu(), choice = choices[id]
            sub.autoenablesItems = false; i.submenu = sub
            func option(_ name: String, _ output: Audio.Output?) {
                let item = sub.addItem(withTitle: name, action: #selector(choose(_:)), keyEquivalent: "")
                item.target = self; item.representedObject = (id, app, output)
                if choice?.outputUID == output?.uid { item.state = .on }
            }
            option("Mac's output", nil)
            for o in outputs { option(o.name, o) }

            var details: [String] = []
            if let choice {
                if let output = outputs.first(where: { $0.uid == choice.outputUID }) {
                    details.append(output.name)
                } else {
                    let name = choice.outputName + " (not connected)"
                    let missing = sub.addItem(withTitle: name, action: nil, keyEquivalent: "")
                    missing.state = .on; missing.isEnabled = false
                    details.append(name)
                }
            }
            if let problem = router.problems[id] { details.append(problem) }
            if !details.isEmpty {
                let text = details.joined(separator: " — ")
                if #available(macOS 14.4, *) { i.subtitle = text }
                else { i.title += " — " + text }
            }
        }
        m.addItem(.separator())
        m.addItem(withTitle: "Quit Earshot", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    @objc private func openSettings() { Permission.openSettings() }
    @objc private func choose(_ item: NSMenuItem) {
        guard let (id, app, output) = item.representedObject as? (String, SoundApp, Audio.Output?) else { return }
        if let output { router.choose(output, for: app) } else { router.forget(id) }
    }
}

if CommandLine.arguments.contains("--check") { runChecks() }
// Used by the build, before the app is signed: the sandbox would refuse the folder.
if let i = CommandLine.arguments.firstIndex(of: "--render-app-icon"), i + 1 < CommandLine.arguments.count {
    try renderAppIcon(to: CommandLine.arguments[i + 1])
    exit(0)
}
if CommandLine.arguments.contains("--list") {
    let main = Audio.defaultOutput()
    print("Outputs"); for o in Audio.outputs() { print(o.id == main ? "  *" : "   ", o.name) }
    print("Apps"); for a in SoundApp.group(Audio.processes()) { print(a.isPlaying ? "  *" : "   ", a.name) }
    exit(0)
}

if CommandLine.arguments.contains("--permission") { print(Permission.state); exit(0) }

/// Held until the app ends, also after a crash. False if another copy has it.
func isOnlyCopy() -> Bool {
    let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Earshot")
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let lock = open(folder.appendingPathComponent("running.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    return lock < 0 || flock(lock, LOCK_EX | LOCK_NB) == 0 || errno != EWOULDBLOCK
}
if !isOnlyCopy() { exit(0) }
let app = NSApplication.shared, delegate = AppDelegate()
app.setActivationPolicy(.accessory)
app.delegate = delegate
app.run()
