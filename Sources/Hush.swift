import CoreAudio
import Foundation

/// Keeps apps silent for a moment while sound moves to another output, so that nothing is heard on the wrong one.
/// The taps are private: macOS removes them if Earshot ends, also after a crash. Used on the main thread only.
final class Hush {
    /// Silence after the last change, and the longest silence in a row. An app must never stay muted.
    static let pause = 0.6, longest = 4.0
    /// After the longest silence the sound stays on for this long, so a route that keeps failing can't mute its app again and again.
    static let rest = 10.0
    static func mayStart(ended: Date?, now: Date) -> Bool { ended.map { !(0..<rest).contains(now.timeIntervalSince($0)) } ?? true }

    /// When to look again whether the sound can come back, or nil if it must come back now.
    static func wait(since start: Date, now: Date, busy: Bool) -> Double? {
        let left = longest - now.timeIntervalSince(start)
        return busy && left > 0 && left <= longest ? min(pause, left) : nil
    }

    /// Whether routes are still being made or tried again.
    var isBusy: () -> Bool = { false }
    private var taps: [AudioObjectID] = [], covered: Set<AudioObjectID> = [], all = false
    private var start: Date?, timer: Timer?, limited: Date?

    /// Every app except Earshot, whose own sound is that of the apps it already sends to the right output.
    func everything() {
        guard Self.mayStart(ended: limited, now: Date()) else { return }
        if !all {
            let own = Audio.processes().filter { $0.pid == getpid() }.map(\.id)
            all = add(CATapDescription(stereoGlobalTapButExcludeProcesses: own))
        }
        extend()
    }
    func only(_ processes: [AudioObjectID]) {
        guard Self.mayStart(ended: limited, now: Date()) else { return }
        let new = Set(processes).subtracting(covered).subtracting([0])
        if !all, !new.isEmpty, add(CATapDescription(stereoMixdownOfProcesses: new.sorted())) { covered.formUnion(new) }
        extend()
    }

    private func add(_ d: CATapDescription) -> Bool {
        var tap: AudioObjectID = 0
        d.isPrivate = true
        d.muteBehavior = .muted     // also while nobody reads the tap
        guard AudioHardwareCreateProcessTap(d, &tap) == noErr, tap != 0 else { return false }
        taps.append(tap)
        return true
    }
    private func extend() {
        guard !taps.isEmpty else { return }
        let begun = start ?? Date()
        start = begun
        let left = Self.longest - Date().timeIntervalSince(begun)
        again(after: max(0, min(Self.pause, left)))
    }
    private func again(after delay: Double) {
        timer?.invalidate()
        let t = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            guard let self else { return }
            if let start = self.start, let more = Self.wait(since: start, now: Date(), busy: self.isBusy()) { self.again(after: more); return }
            if let start = self.start, Date().timeIntervalSince(start) >= Self.longest - 0.01 { self.limited = Date() }
            self.end()
        }
        RunLoop.main.add(t, forMode: .common)   // also while a menu is open
        timer = t
    }
    /// The apps are heard again.
    func end() {
        timer?.invalidate(); timer = nil; start = nil
        for tap in taps { AudioHardwareDestroyProcessTap(tap) }
        taps = []; covered = []; all = false
    }
    deinit { end() }
}
