import Foundation

/// An app as the user knows it, with all of its programs that use sound.
struct SoundApp: Equatable {
    let path: String, processes: [Audio.Process]
    var name: String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension }
    var isPlaying: Bool { processes.contains(where: \.isPlaying) }

    /// The outermost app a program is in: Brave's helper is part of Brave. nil for programs outside of any app
    static func app(of path: String) -> String? {
        var out = ""
        for part in path.split(separator: "/") {
            out += "/" + part
            if part.hasSuffix(".app") { return out }
        }
        return nil
    }
    static func group(_ all: [Audio.Process]) -> [SoundApp] {
        let ownPID = getpid()
        return Dictionary(grouping: all.filter { $0.pid != ownPID && app(of: $0.path) != nil }) { app(of: $0.path)! }
            .map { SoundApp(path: $0.key, processes: $0.value) }
            .sorted { ($0.name.lowercased(), $0.path) < ($1.name.lowercased(), $1.path) }
    }
}
