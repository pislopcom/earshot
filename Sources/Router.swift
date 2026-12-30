import AppKit
import CoreAudio

/// Keeps the routes in step with the choices, the apps and the outputs. Used on the main thread only.
final class Router {
    /// Bundle identifiers of apps that should be routed but are not, with the reason. They are heard on the Mac's output.
    private(set) var problems: [String: String] = [:]
    let choices = Choices(defaults: .standard)

    private var routes: [String: Route] = [:]
    private var previous: [String: Inputs] = [:]
    private var failures: [String: (input: Inputs, count: Int)] = [:]
    private var asked = false, stopped = false
    private var pending: DispatchWorkItem?
    private var wake: NSObjectProtocol?, settings: NSObjectProtocol?
    private var system: [Listener] = []
    private var devices: [String: Listener] = [:]
    private let hush = Hush()

    /// Ignore list changes caused by our own taps, even when starting one failed.
    private struct Inputs: Equatable {
        let device: AudioObjectID, uid: String, rate: Double
        let pids: [AudioObjectID: pid_t]
        let permission: Permission.State, mainUID: String?
    }

    /// Keep the very same block for removal.
    final class Listener {
        let id: AudioObjectID
        private let block: AudioObjectPropertyListenerBlock
        private var addresses: [AudioObjectPropertyAddress] = []

        init?(_ id: AudioObjectID, _ selectors: [AudioObjectPropertySelector], scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, _ changed: @escaping () -> Void) {
            self.id = id
            block = { _, _ in changed() }
            for selector in selectors {
                var a = Audio.address(selector, scope)
                guard AudioObjectAddPropertyListenerBlock(id, &a, .main, block) == noErr else { return nil }
                addresses.append(a)
            }
        }

        deinit {
            for var a in addresses { AudioObjectRemovePropertyListenerBlock(id, &a, .main, block) }
        }
    }

    /// Starts to listen for changes, and routes what was chosen before.
    func start() {
        hush.isBusy = { [weak self] in self?.pending != nil }
        refresh()
    }

    /// Mutes for a moment. Not without the permission, as nothing is routed then.
    private func quiet(_ processes: [AudioObjectID]? = nil) {
        guard !stopped, Permission.state == .granted else { return }
        if let processes { hush.only(processes) } else { hush.everything() }
    }

    private func listen() -> Bool {
        if wake == nil {
            wake = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                self?.quiet()
                self?.reset()
                self?.schedule()
            }
        }
        // macOS doesn't say when the permission changes, but that is done in System Settings.
        if settings == nil {
            settings = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didDeactivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
                let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                if app?.bundleIdentifier == "com.apple.systempreferences" { self?.schedule() }
            }
        }
        if !system.isEmpty { return true }
        let lists = [kAudioHardwarePropertyProcessObjectList, kAudioHardwarePropertyDevices]
        guard let changes = Listener(Audio.system, lists, { [weak self] in self?.schedule() }),
              // macOS tells this after the switch, so mute at once: the routes take a moment.
              let output = Listener(Audio.system, [kAudioHardwarePropertyDefaultOutputDevice], { [weak self] in self?.quiet(); self?.schedule() }),
              let restart = Listener(Audio.system, [kAudioHardwarePropertyServiceRestarted], { [weak self] in
                  self?.system.removeAll()   // coreaudiod lost the listeners too
                  self?.hush.end()
                  self?.reset()
                  self?.schedule()
              }) else { return false }
        system = [changes, output, restart]
        return true
    }

    private func schedule(after delay: Double = 0.2) {
        guard !stopped, pending == nil else { return }
        let work = DispatchWorkItem { [weak self] in self?.refresh() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func reset() {
        devices.removeAll()
        previous.removeAll()
        failures.removeAll()
        for route in routes.values { route.stop() }
        routes.removeAll()
        problems.removeAll()
    }

    private func watch(_ output: Audio.Output) -> Double? {
        let id = output.id, uid = output.uid
        if devices[uid]?.id != id {
            devices[uid] = Listener(id, [kAudioDevicePropertyNominalSampleRate, kAudioDevicePropertyDeviceIsAlive]) { [weak self] in
                guard let self, self.devices[uid]?.id == id else { return }
                // It might already be back by the time the burst of notifications ends.
                if Audio.value(id, kAudioDevicePropertyDeviceIsAlive, UInt32(0)) != 1 {
                    self.quiet()
                    for (key, input) in self.previous where input.uid == uid {
                        self.routes.removeValue(forKey: key)?.stop()
                        self.previous[key] = nil
                    }
                }
                self.schedule()
            }
        }
        guard devices[uid] != nil, Audio.value(id, kAudioDevicePropertyDeviceIsAlive, UInt32(0)) == 1,
              let rate = Audio.value(id, kAudioDevicePropertyNominalSampleRate, 0.0), rate.isFinite, rate > 0 else { return nil }
        return rate
    }

    /// nil is the Mac's output: the choice is forgotten.
    func choose(_ output: Audio.Output?, for app: SoundApp) {
        guard !stopped, let key = Self.bundleID(app) else { return }
        if let output {
            choices.set(Choice(bundleID: key, appPath: app.path, outputUID: output.uid, outputName: output.name))
        } else {
            choices.remove(key)
        }
        // Choosing again is a way to try again.
        if routes[key] == nil { previous[key] = nil; failures[key] = nil }
        quiet(app.processes.map(\.id))
        refresh()
    }
    /// The app may be gone from the Mac, so by the choice itself.
    func forget(_ bundleID: String) {
        guard !stopped else { return }
        choices.remove(bundleID)
        if let route = routes[bundleID] { quiet(route.processes) }
        refresh()
    }

    /// Compares what should be with what is, and changes only the difference. Safe to call at any time.
    func refresh() {
        guard !stopped else { return }
        pending?.cancel()
        pending = nil
        let listening = listen()
        let outputs = Audio.outputs(), processes = Audio.processes(), main = Audio.defaultOutput()
        let mainUID = outputs.first { $0.id == main }?.uid
        let wanted = Rules.wanted(choices: choices.all, apps: SoundApp.group(processes), bundleID: Self.bundleID,
                                  outputs: outputs, mainUID: mainUID)
        let permission = Permission.state
        // Without the permission a tap could give silence, so only a clear yes will do.
        guard listening, permission == .granted else {
            reset()
            let reason = !listening ? "Couldn’t watch for audio changes."
                : permission == .unknown ? "Couldn’t read the permission for system audio." : "Allow system audio recording in System Settings."
            for key in wanted.keys { problems[key] = reason }
            if !listening { schedule(after: 5) }    // nothing else would call us
            if permission == .notAsked && !asked && !wanted.isEmpty {
                asked = true
                Permission.ask { [weak self] _ in self?.refresh() }
            }
            return
        }

        let uids = Set(wanted.values.map(\.outputUID))
        devices = devices.filter { uids.contains($0.key) }
        for key in routes.keys where wanted[key] == nil { routes.removeValue(forKey: key)?.stop() }
        problems = problems.filter { wanted[$0.key] != nil }
        var current: [String: Inputs] = [:]
        for (key, target) in wanted {
            let uid = target.outputUID
            guard let output = outputs.first(where: { $0.uid == uid }), let rate = watch(output) else {
                routes.removeValue(forKey: key)?.stop()
                problems[key] = "Output isn’t ready."
                continue
            }
            let id = output.id
            let ids = Set(target.processes)
            var pids: [AudioObjectID: pid_t] = [:]
            for p in processes where ids.contains(p.id) { pids[p.id] = p.pid }
            let input = Inputs(device: id, uid: uid, rate: rate, pids: pids, permission: permission, mainUID: mainUID)
            current[key] = input
            let old = previous[key]
            if input == old { continue }
            problems[key] = nil

            if let route = routes[key], let old, old.device == id, old.rate == rate, route.outputUID == uid,
               !ids.isDisjoint(with: old.pids.keys),
               old.pids.allSatisfy({ pids[$0.key] == nil || pids[$0.key] == $0.value }) {
                if old.pids == pids { continue }
                if (try? route.setProcesses(target.processes)) != nil { continue }
            }
            if let route = routes.removeValue(forKey: key) { quiet(target.processes); route.stop() }
            do {
                let route = try Route(processes: target.processes, outputUID: uid)
                route.onBroken = { [weak self, weak route] in
                    guard let self, let route, self.routes[key] === route else { return }
                    self.quiet(route.processes)
                    self.routes.removeValue(forKey: key)?.stop()
                    self.previous[key] = nil
                    self.schedule(after: 1)
                }
                routes[key] = route
                failures[key] = nil
            } catch {
                problems[key] = "Couldn’t send sound to \(output.name)."
                // An output that was just plugged in may need a moment. After three more tries, wait for a change.
                let count = failures[key]?.input == input ? failures[key]!.count + 1 : 1
                failures[key] = (input, count)
                if count <= 3 { current[key] = nil; schedule(after: 1) }
            }
        }
        previous = current
    }

    /// Stops all routes and listeners. Every app is heard as usual.
    func stopAll() {
        stopped = true
        pending?.cancel()
        pending = nil
        if let wake { NSWorkspace.shared.notificationCenter.removeObserver(wake) }
        if let settings { NSWorkspace.shared.notificationCenter.removeObserver(settings) }
        wake = nil; settings = nil
        system.removeAll()
        hush.end()
        reset()
    }

    static func bundleID(_ app: SoundApp) -> String? { Bundle(path: app.path)?.bundleIdentifier }
}
