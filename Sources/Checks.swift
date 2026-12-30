import CoreAudio
import Foundation

func runChecks() -> Never {
    var failed = 0
    func expect(_ ok: Bool, _ what: String) { print(ok ? "ok   " : "FAIL ", what); if !ok { failed += 1 } }

    let brave = "/Applications/Brave Browser.app", helper = brave + "/Contents/Frameworks/X.framework/Helpers/Brave Browser Helper.app/Contents/MacOS/Brave Browser Helper"
    expect(SoundApp.app(of: helper) == brave, "a helper belongs to the app around it")
    expect(SoundApp.app(of: "/usr/sbin/systemsoundserverd") == nil, "a program outside of any app")
    func process(_ id: UInt32, _ path: String, _ playing: Bool) -> Audio.Process { .init(id: id, pid: getpid() + pid_t(id), path: path, isPlaying: playing) }
    let apps = SoundApp.group([process(1, "/Applications/Spotify.app/Contents/MacOS/Spotify", false), process(2, helper, true), process(3, brave + "/Contents/MacOS/Brave Browser", false), process(4, "/usr/sbin/x", true)])
    expect(apps.map(\.name) == ["Brave Browser", "Spotify"] && apps[0].processes.map(\.id) == [2, 3], "programs are grouped by app, sorted by name")
    expect(apps.map(\.isPlaying) == [true, false], "an app plays if one of its programs does")

    let own = Audio.Process(id: 99, pid: getpid(), path: "/Applications/Earshot.app/Contents/MacOS/Earshot", isPlaying: true)
    expect(SoundApp.group([own, process(2, helper, true)]) == [SoundApp(path: brave, processes: [process(2, helper, true)])], "Earshot stays out of the menu and taps")

    let pods = Audio.Output(id: 10, uid: "pods", name: "EarPods"), speakers = Audio.Output(id: 11, uid: "speakers", name: "Speakers")
    let back = Audio.Output(id: 12, uid: pods.uid, name: pods.name)
    let other = "/Users/me/Brave.app"
    func bundleID(_ app: SoundApp) -> String? {
        switch app.path {
        case brave, other: return "browser"
        case "/Applications/Spotify.app": return "music"
        default: return nil
        }
    }
    func browser(_ output: Audio.Output) -> Choice {
        Choice(bundleID: "browser", appPath: brave, outputUID: output.uid, outputName: output.name)
    }
    let music = Choice(bundleID: "music", appPath: "/Applications/Spotify.app", outputUID: speakers.uid, outputName: speakers.name)
    let choices = ["browser": browser(pods), "music": music]
    func wanted(_ devices: [Audio.Output], main: String = "speakers", running: [SoundApp] = apps) -> [String: Wanted] {
        Rules.wanted(choices: choices, apps: running, bundleID: bundleID, outputs: devices, mainUID: main)
    }
    let route = ["browser": Wanted(bundleID: "browser", outputUID: pods.uid, processes: [2, 3])]
    expect(wanted([speakers, pods]) == route, "the tap includes quiet processes")
    expect(wanted([speakers]).isEmpty, "a missing output leaves the app alone")
    expect(wanted([speakers, back]) == route, "the output comes back with another object ID")
    expect(wanted([speakers, back], main: pods.uid) == ["music": Wanted(bundleID: "music", outputUID: speakers.uid, processes: [1])], "when the Mac switches to EarPods only quiet Spotify needs a tap")
    expect(wanted([speakers, back]) == route, "switching back restores the browser tap")
    expect(Rules.wanted(choices: choices, apps: apps, bundleID: bundleID, outputs: [pods, speakers], mainUID: nil).isEmpty, "no tap until the Mac's output is known")
    let copy = SoundApp(path: other, processes: [process(6, other, false)])
    let joined = SoundApp.group([process(5, helper, true), process(3, brave, false), process(2, helper, true), process(5, helper, true)])
    expect(wanted([speakers, pods], running: [copy] + joined)["browser"]?.processes == [2, 3, 5, 6], "a new helper and another copy join in stable order without duplicates")
    expect(wanted([speakers, pods], running: [SoundApp(path: brave, processes: [])]).isEmpty, "no tap without processes")
    let device = Audio.Output(id: 13, uid: Rules.ownDevicePrefix + "test", name: "Private")
    expect(Rules.wanted(choices: ["browser": browser(device)], apps: apps, bundleID: bundleID, outputs: [device], mainUID: speakers.uid).isEmpty, "Earshot never routes to its private devices")

    let unknown = SoundApp(path: "/Apps/alpha.app", processes: [process(7, "/Apps/alpha.app", true)])
    let quiet = SoundApp(path: "/Apps/Quiet.app", processes: [process(8, "/Apps/Quiet.app", false)])
    let all = apps + [unknown, quiet]
    expect(Rules.wanted(choices: [:], apps: all, bundleID: bundleID, outputs: [pods], mainUID: speakers.uid).isEmpty, "no tap without a choice")
    expect(wanted([pods, speakers], running: [unknown]).isEmpty, "no tap without a bundle identifier")
    expect(Rules.listed(choices: [:], apps: all, bundleID: bundleID) == [unknown] + apps.filter(\.isPlaying), "without choices only playing apps appear, even without an identifier")
    expect(Rules.listed(choices: choices, apps: all, bundleID: bundleID) == [unknown] + apps, "chosen apps stay listed while quiet, sorted by name")
    let listed = Rules.listed(choices: choices, apps: [copy] + apps.filter(\.isPlaying), bundleID: bundleID)
    expect(listed.count == 2 && listed.first?.processes.map(\.id).sorted() == [2, 3, 6] && listed.last == SoundApp(path: music.appPath, processes: []), "one entry for both copies and a saved path for the absent app")

    let suite = "Earshot.check." + UUID().uuidString
    if let defaults = UserDefaults(suiteName: suite) {
        defer { defaults.removePersistentDomain(forName: suite) }
        let saved = Choices(defaults: defaults)
        expect(saved.all.isEmpty, "no choices to start")
        saved.set(browser(speakers))
        saved.set(music)
        saved.set(browser(pods))
        expect(Choices(defaults: defaults).all == choices, "choices survive a round trip and replacing one keeps the other")
        saved.remove("browser")
        expect(saved.all == ["music": music], "forget just one choice")
        defaults.set(Data("garbage".utf8), forKey: "choices")
        expect(saved.all.isEmpty, "unreadable choices are ignored")
    } else { expect(false, "create a temporary defaults suite") }

    func copied(_ input: [(UInt32, [Float]?)], to channels: [UInt32] = [2], frames: Int = 2,
                tapIndex: Int = 0, tapBuffers: Int = 1) -> [[Float]] {
        let src = AudioBufferList.allocate(maximumBuffers: input.count)
        let dst = AudioBufferList.allocate(maximumBuffers: channels.count)
        defer {
            for list in [src, dst] {
                for b in list { b.mData?.deallocate() }
                list.unsafeMutablePointer.deallocate()
            }
        }
        func buffer(_ width: UInt32, _ samples: [Float]?) -> AudioBuffer {
            guard let samples else { return AudioBuffer(mNumberChannels: width, mDataByteSize: 0, mData: nil) }
            let data = UnsafeMutablePointer<Float>.allocate(capacity: samples.count)
            data.initialize(from: samples, count: samples.count)
            return AudioBuffer(mNumberChannels: width, mDataByteSize: UInt32(samples.count * 4), mData: data)
        }
        for (i, (width, samples)) in input.enumerated() { src[i] = buffer(width, samples) }
        // Keep room for both input frames even when only one may be written.
        for (i, width) in channels.enumerated() {
            dst[i] = buffer(width, Array(repeating: 99, count: max(2, frames) * Int(width)))
            dst[i].mDataByteSize = UInt32(frames * 4) * width
        }
        Route.copy(src.unsafeMutablePointer, dst.unsafeMutablePointer, tapIndex: tapIndex, tapBuffers: tapBuffers)
        return zip(dst, channels).map { b, width in
            Array(UnsafeBufferPointer(start: b.mData!.assumingMemoryBound(to: Float.self), count: max(2, frames) * Int(width)))
        }
    }
    let stereo: [Float] = [1, 4, -2, 6], mic: [Float] = [7, 8, 9, 10]
    expect(copied([(2, stereo)]) == [stereo], "interleaved stereo replaces the old samples")
    expect(copied([(2, stereo)], to: [1, 1]) == [[1, -2], [4, 6]], "left and right go to separate buffers")
    expect(copied([(1, [1, -2]), (1, [4, 6])], tapBuffers: 2) == [stereo], "two mono tap buffers make stereo")
    expect(copied([(2, stereo)], to: [1]) == [[2.5, 2]], "mono gets the mean of left and right")
    expect(copied([(2, stereo)], to: [4]) == [[1, 4, 0, 0, -2, 6, 0, 0]], "channels after the first two are silent")
    expect(copied([(2, stereo)], frames: 3) == [[1, 4, -2, 6, 0, 0]], "a longer output ends in silence")
    expect(copied([(2, stereo)], frames: 1) == [[1, 4, 99, 99]], "nothing is written past the end of a shorter output")
    expect(copied([(2, mic), (2, stereo)], tapIndex: 1) == [stereo], "only the tap is heard when the microphone comes first")
    expect(copied([(2, mic), (2, nil)], tapIndex: 1) == [[0, 0, 0, 0]], "missing tap data gives silence even with a live microphone")
    expect(copied([(2, mic)], tapIndex: 1) == [[0, 0, 0, 0]], "a tap index past the inputs gives silence")
    expect(copied([(2, mic)], tapIndex: -1) == [[0, 0, 0, 0]], "a negative tap index gives silence")

    func faded(_ channels: [UInt32], frames: Int, from played: Int, over total: Int) -> ([[Float]], Int) {
        let list = AudioBufferList.allocate(maximumBuffers: channels.count)
        defer { for b in list { b.mData?.deallocate() }; list.unsafeMutablePointer.deallocate() }
        for (i, width) in channels.enumerated() {
            let n = frames * Int(width), data = UnsafeMutablePointer<Float>.allocate(capacity: n)
            data.initialize(repeating: 1, count: n)
            list[i] = AudioBuffer(mNumberChannels: width, mDataByteSize: UInt32(n * 4), mData: data)
        }
        let done = Route.fade(list.unsafeMutablePointer, from: played, over: total)
        return (zip(list, channels).map { b, w in Array(UnsafeBufferPointer(start: b.mData!.assumingMemoryBound(to: Float.self), count: frames * Int(w))) }, done)
    }
    expect(faded([2], frames: 2, from: 0, over: 4) == ([[0, 0, 0.0625, 0.0625]], 2), "a new route starts silent and rises")
    expect(faded([1, 1], frames: 2, from: 2, over: 4) == ([[0.25, 0.5625], [0.25, 0.5625]], 2), "the fade goes on in the next buffer, for each channel")
    expect(faded([1], frames: 3, from: 3, over: 4) == ([[0.5625, 1, 1]], 3), "after the fade the sound isn't changed")

    let begun = Date(timeIntervalSince1970: 1000)
    func wait(_ after: Double, _ busy: Bool) -> Double? { Hush.wait(since: begun, now: begun.addingTimeInterval(after), busy: busy) }
    expect(wait(0.6, false) == nil, "apps are heard again once the routes are ready")
    expect(wait(0.6, true) == Hush.pause && wait(3.75, true) == 0.25, "apps stay silent while a route is tried again")
    expect(wait(4, true) == nil && wait(-60, true) == nil, "but never longer than the limit, also if the clock is changed")

    expect(Hush.mayStart(ended: nil, now: begun) && !Hush.mayStart(ended: begun, now: begun.addingTimeInterval(1))
        && Hush.mayStart(ended: begun, now: begun.addingTimeInterval(Hush.rest)), "after the longest silence the sound stays on for a while")

    // Only the signed app is in the sandbox. Without it these are refused by the Mac itself, or work, and nothing leaves the Mac either way.
    if Bundle.main.bundleIdentifier == "com.pislop.earshot" {
        func denied(_ port: UInt16, _ call: (Int32, UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Bool {
            let s = socket(AF_INET, SOCK_STREAM, 0), size = socklen_t(MemoryLayout<sockaddr_in>.size)
            if s < 0 { return errno == EPERM }
            defer { close(s) }
            var a = sockaddr_in()
            a.sin_len = UInt8(size); a.sin_family = sa_family_t(AF_INET); a.sin_port = port.bigEndian; a.sin_addr.s_addr = inet_addr("127.0.0.1")
            return withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { call(s, $0, size) } } == -1 && errno == EPERM
        }
        expect(denied(9, connect), "macOS doesn't let Earshot connect to the network")
        expect(denied(0, bind), "macOS doesn't let Earshot take connections")
    }

    let outputs = Audio.outputs()
    expect(outputs.allSatisfy { !$0.uid.hasPrefix(Rules.ownDevicePrefix) }, "private devices stay out of the outputs")
    expect(outputs.allSatisfy { !$0.uid.isEmpty && !$0.name.isEmpty } && Set(outputs.map(\.uid)).count == outputs.count, "each output has a name and an identifier of its own")
    if let d = Audio.defaultOutput(), d != 0 { expect(outputs.contains { $0.id == d }, "the Mac's output is among them") }
    print(failed == 0 ? "All passed" : "\(failed) failed")
    exit(failed == 0 ? 0 : 1)
}
