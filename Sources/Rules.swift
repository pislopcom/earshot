import Foundation

/// The output the user chose for an app. Names are kept to show them while the app or the output is gone.
struct Choice: Codable, Equatable { let bundleID: String, appPath: String, outputUID: String, outputName: String }

/// Remembers the choices, one for each bundle identifier.
struct Choices {
    let defaults: UserDefaults
    var all: [String: Choice] {
        guard let data = defaults.data(forKey: "choices"),
              let choices = try? JSONDecoder().decode([String: Choice].self, from: data),
              choices.allSatisfy({ $0.key == $0.value.bundleID }) else { return [:] }
        return choices
    }
    private func save(_ choices: [String: Choice]) {
        if let data = try? JSONEncoder().encode(choices) { defaults.set(data, forKey: "choices") }
    }
    func set(_ c: Choice) {
        var choices = all
        choices[c.bundleID] = c
        save(choices)
    }
    func remove(_ bundleID: String) {
        var choices = all
        choices[bundleID] = nil
        save(choices)
    }
}

/// What has to be tapped for one app.
struct Wanted: Equatable { let bundleID: String, outputUID: String, processes: [AudioObjectIDValue] }
typealias AudioObjectIDValue = UInt32

/// Decisions that need no sound, so they can be checked.
enum Rules {
    /// Private devices that Earshot makes have a UID that starts with this. They are never shown or chosen.
    static let ownDevicePrefix = "com.pislop.earshot."

    /// One entry for each app that must be sent to another output than the Mac's. An app stays out, and is heard as usual, if it has
    /// no choice or no processes, if its output is missing, or if its output is the Mac's output already.
    static func wanted(choices: [String: Choice], apps: [SoundApp], bundleID: (SoundApp) -> String?, outputs: [Audio.Output], mainUID: String?) -> [String: Wanted] {
        guard let mainUID, !mainUID.isEmpty else { return [:] }
        let available = Set(outputs.map(\.uid))
        var processes: [String: Set<AudioObjectIDValue>] = [:]
        for app in apps {
            guard let id = bundleID(app), choices[id] != nil else { continue }
            processes[id, default: []].formUnion(app.processes.map(\.id))
        }
        var result: [String: Wanted] = [:]
        for (id, choice) in choices {
            let uid = choice.outputUID
            guard let ids = processes[id], !ids.isEmpty, uid != mainUID,
                  !uid.hasPrefix(ownDevicePrefix), available.contains(uid) else { continue }
            result[id] = Wanted(bundleID: id, outputUID: uid, processes: ids.sorted())
        }
        return result
    }

    /// The apps for the menu: those that play, and those with a choice even if quiet or not running (processes is then empty). Sorted by name.
    static func listed(choices: [String: Choice], apps: [SoundApp], bundleID: (SoundApp) -> String?) -> [SoundApp] {
        var running: [String: SoundApp] = [:], byPath: [String: SoundApp] = [:]
        for app in apps {
            guard let id = bundleID(app) else {
                if app.isPlaying { byPath[app.path] = app }
                continue
            }
            if let other = running[id] {
                running[id] = SoundApp(path: other.path, processes: other.processes + app.processes)
            } else {
                running[id] = app
            }
        }
        for (id, app) in running where app.isPlaying || choices[id] != nil { byPath[app.path] = app }
        for (id, choice) in choices where running[id] == nil && byPath[choice.appPath] == nil {
            byPath[choice.appPath] = SoundApp(path: choice.appPath, processes: [])
        }
        return byPath.values.sorted { ($0.name.lowercased(), $0.path) < ($1.name.lowercased(), $1.path) }
    }
}
