import CoreAudio
import Foundation

struct RouteError: Error { let step: String, status: OSStatus }

private func check(_ status: OSStatus, _ step: String) throws {
    if status != noErr { throw RouteError(step: step, status: status) }
}

private struct TapRange: Equatable {
    let first: Int, count: Int, total: Int
}

/// What the IOProc needs. Only the IOProc changes `played`.
private struct RenderState {
    let tap: TapRange, fade: Int
    var played = 0
}

private func render(_ device: AudioObjectID, _ now: UnsafePointer<AudioTimeStamp>,
                    _ input: UnsafePointer<AudioBufferList>, _ inputTime: UnsafePointer<AudioTimeStamp>,
                    _ output: UnsafeMutablePointer<AudioBufferList>, _ outputTime: UnsafePointer<AudioTimeStamp>,
                    _ context: UnsafeMutableRawPointer?) -> OSStatus {
    let state = context!.assumingMemoryBound(to: RenderState.self), tap = state.pointee.tap
    // HAL supplies zeroed output. Never follow an old index into a changed layout.
    guard input.pointee.mNumberBuffers == tap.total else { return noErr }
    Route.copy(input, output, tapIndex: tap.first, tapBuffers: tap.count)
    if state.pointee.played < state.pointee.fade { state.pointee.played += Route.fade(output, from: state.pointee.played, over: state.pointee.fade) }
    return noErr
}

/// Sends the sound of some processes to one output. While it runs they are not heard on the Mac's output.
final class Route {
    let outputUID: String
    private(set) var processes: [AudioObjectID]
    private let uuid = UUID()
    private var tap: AudioObjectID = 0, device: AudioObjectID = 0
    private var proc: AudioDeviceIOProcID?
    private var context: UnsafeMutablePointer<RenderState>?
    private var watcher: Router.Listener?
    /// Called on the main thread when the private device is no longer laid out as at the start. The app is then muted
    /// while nothing is passed on, so stop this route at once.
    var onBroken: (() -> Void)?

    private func description(_ ids: [AudioObjectID]) throws -> CATapDescription {
        guard !ids.isEmpty, !ids.contains(0) else { throw RouteError(step: "Processes", status: kAudioHardwareBadObjectError) }
        let d = CATapDescription(stereoMixdownOfProcesses: ids)
        d.uuid = uuid
        d.isPrivate = true
        d.muteBehavior = .mutedWhenTapped
        return d
    }

    /// Starts at once. If it throws, nothing is left behind and the app is heard as usual.
    init(processes: [AudioObjectID], outputUID: String) throws {
        self.processes = processes; self.outputUID = outputUID
        guard let output = Audio.outputs().first(where: { $0.uid == outputUID }) else {
            throw RouteError(step: "Find output", status: kAudioHardwareBadDeviceError)
        }
        do {
            let d = try description(processes)
            try check(AudioHardwareCreateProcessTap(d, &tap), "Create tap")
            let composition: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Earshot",
                kAudioAggregateDeviceUIDKey: Rules.ownDevicePrefix + UUID().uuidString,
                kAudioAggregateDeviceIsPrivateKey: 1,
                kAudioAggregateDeviceIsStackedKey: 0,
                // The main sub-device supplies the clock. A separate clock device would override it.
                kAudioAggregateDeviceMainSubDeviceKey: outputUID,
                kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
                kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: uuid.uuidString, kAudioSubTapDriftCompensationKey: 1]],
                // Waiting for first audio in AudioDeviceStart could hang the menu for a quiet app.
                kAudioAggregateDeviceTapAutoStartKey: 0
            ]
            try check(AudioHardwareCreateAggregateDevice(composition as CFDictionary, &device), "Create device")
            // Before reading the layout, so that no change is missed.
            var known: (streams: TapRange, buffers: TapRange)?
            watcher = Router.Listener(device, [kAudioDevicePropertyStreamConfiguration, kAudioDevicePropertyStreams, kAudioDevicePropertyDeviceIsAlive], scope: kAudioObjectPropertyScopeWildcard) { [weak self] in
                guard let self, self.device != 0, let known else { return }
                if let now = try? self.layout(output.id), now == known { return }
                self.onBroken?()
            }
            if watcher == nil { throw RouteError(step: "Watch device", status: kAudioHardwareUnspecifiedError) }
            let (streams, buffers) = try layout(output.id)
            known = (streams, buffers)
            let p = UnsafeMutablePointer<RenderState>.allocate(capacity: 1)
            let rate = Audio.value(output.id, kAudioDevicePropertyNominalSampleRate, 0.0) ?? 0
            p.initialize(to: RenderState(tap: buffers, fade: Int((rate.isFinite && rate > 0 ? min(rate, 768_000) : 48_000) * Self.fadeSeconds)))
            context = p
            try check(AudioDeviceCreateIOProcID(device, render, p, &proc), "Create IOProc")
            guard let proc else { throw RouteError(step: "Create IOProc", status: kAudioHardwareUnspecifiedError) }
            if streams.count != streams.total { try disableInputs(proc, streams) }
            try check(AudioDeviceStart(device, proc), "Start sound")
        } catch {
            stop()
            throw error
        }
    }

    private func format(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) throws -> AudioStreamBasicDescription {
        guard let f = Audio.value(id, selector, AudioStreamBasicDescription()),
              f.mFormatID == kAudioFormatLinearPCM, f.mBitsPerChannel == 32,
              f.mFormatFlags & (kAudioFormatFlagIsFloat | kAudioFormatFlagIsBigEndian) == kAudioFormatFlagIsFloat,
              f.mChannelsPerFrame > 0,
              Int(f.mBytesPerFrame) == 4 * (f.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0 ? Int(f.mChannelsPerFrame) : 1)
        else { throw RouteError(step: "Float32 format", status: kAudioDeviceUnsupportedFormatError) }
        return f
    }

    private func layout(_ output: AudioObjectID) throws -> (streams: TapRange, buffers: TapRange) {
        let streams = kAudioDevicePropertyStreams, input = kAudioObjectPropertyScopeInput
        // A failed query must not look like an output with no microphone.
        var address = Audio.address(streams, input), size: UInt32 = 0
        try check(AudioObjectGetPropertyDataSize(output, &address, 0, nil, &size), "Read output's inputs")
        let microphones = Audio.list(output, streams, input)
        guard microphones.count * MemoryLayout<AudioObjectID>.size == size else {
            throw RouteError(step: "Read output's inputs", status: kAudioHardwareBadPropertySizeError)
        }
        let virtual = kAudioStreamPropertyVirtualFormat
        let physical = try microphones.map { try format($0, virtual).mChannelsPerFrame }
        // Wait briefly for both members and their streams, not just a device ID.
        let deadline = DispatchTime.now() + .milliseconds(80)
        repeat {
            let ins = Audio.list(device, streams, input)
            let outs = Audio.list(device, streams, kAudioObjectPropertyScopeOutput)
            if Audio.list(device, kAudioAggregateDevicePropertyActiveSubDeviceList).count == 1,
               Audio.list(device, kAudioAggregateDevicePropertySubTapList).count == 1,
               ins.count > physical.count, !outs.isEmpty {
                for id in outs { _ = try format(id, virtual) }
                let formats = try ins.map { try format($0, virtual) }
                let widths = formats.map(\.mChannelsPerFrame)
                let n = widths.count - physical.count
                // HAL doesn't promise the tap is last. Removing it must leave exactly
                // the output's input streams in order. Never guess between two matches.
                if try format(tap, kAudioTapPropertyFormat).mChannelsPerFrame == 2,
                   n == 1 || (n == 2 && !physical.contains(1)) {
                    let matches = (0...physical.count).filter { i in
                        widths[i..<(i+n)].reduce(0, +) == 2 &&
                        Array(widths.prefix(i) + widths.dropFirst(i+n)) == physical
                    }
                    if matches.count == 1 {
                        let i = matches[0]
                        // Stream usage counts streams. Planar PCM has one buffer per channel.
                        let planes = formats.map { $0.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0 ? 1 : Int($0.mChannelsPerFrame) }
                        return (TapRange(first: i, count: n, total: ins.count),
                                TapRange(first: planes.prefix(i).reduce(0, +), count: planes[i..<(i+n)].reduce(0, +),
                                         total: planes.reduce(0, +)))
                    }
                }
            }
            usleep(2000)
        } while DispatchTime.now() < deadline
        throw RouteError(step: "Identify tap streams", status: kAudioHardwareIllegalOperationError)
    }

    private func disableInputs(_ proc: AudioDeviceIOProcID, _ streams: TapRange) throws {
        // Disabled streams keep their slots, with nil data. Only request the tap.
        let size = MemoryLayout<AudioHardwareIOProcStreamUsage>.size + (streams.total - 1) * 4
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<AudioHardwareIOProcStreamUsage>.alignment)
        defer { raw.deallocate() }
        let usage = raw.bindMemory(to: AudioHardwareIOProcStreamUsage.self, capacity: 1)
        usage.initialize(to: AudioHardwareIOProcStreamUsage(mIOProc: unsafeBitCast(proc, to: UnsafeMutableRawPointer.self),
                                                           mNumberStreams: UInt32(streams.total), mStreamIsOn: 0))
        let flags = raw + MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn)!
        for i in 0..<streams.total {
            let on = i >= streams.first && i < streams.first + streams.count
            flags.storeBytes(of: UInt32(on ? 1 : 0), toByteOffset: 4 * i, as: UInt32.self)
        }
        var a = Audio.address(kAudioDevicePropertyIOProcStreamUsage, kAudioObjectPropertyScopeInput)
        try check(AudioObjectSetPropertyData(device, &a, 0, nil, UInt32(size), raw), "Disable microphone")
    }

    /// Changes what is tapped without stopping the sound.
    func setProcesses(_ new: [AudioObjectID]) throws {
        let d = try description(new)
        var a = Audio.address(kAudioTapPropertyDescription)
        try withExtendedLifetime(d) {
            var ref = Unmanaged.passUnretained(d)
            try check(AudioObjectSetPropertyData(tap, &a, 0, nil, UInt32(MemoryLayout.size(ofValue: ref)), &ref), "Change tap")
        }
        processes = new
    }

    /// Removes the tap and the private device. Can be called twice.
    func stop() {
        watcher = nil
        if let proc {
            AudioDeviceStop(device, proc)
            // If HAL still owns the callback, leaking its tiny context beats a dangling pointer.
            if AudioDeviceDestroyIOProcID(device, proc) != noErr { context = nil }
            self.proc = nil
        }
        context?.deallocate(); context = nil
        if device != 0 { AudioHardwareDestroyAggregateDevice(device); device = 0 }
        if tap != 0 { AudioHardwareDestroyProcessTap(tap); tap = 0 }
    }
    deinit { stop() }

    /// A new route starts silent and rises to the normal level, so that a loud output doesn't come as a shock.
    static let fadeSeconds = 1.0

    /// Turns down Float32 buffers that are `played` frames into a fade of `total` frames. Returns how many frames they have.
    static func fade(_ output: UnsafeMutablePointer<AudioBufferList>, from played: Int, over total: Int) -> Int {
        let offset = MemoryLayout<AudioBufferList>.size - MemoryLayout<AudioBuffer>.size
        let dst = (UnsafeMutableRawPointer(output) + offset).assumingMemoryBound(to: AudioBuffer.self)
        var longest = 0
        for i in 0..<Int(output.pointee.mNumberBuffers) {
            let width = Int(dst[i].mNumberChannels)
            guard width > 0, let data = dst[i].mData?.assumingMemoryBound(to: Float.self) else { continue }
            let frames = Int(dst[i].mDataByteSize) / (4 * width)
            for f in 0..<max(0, min(frames, total - played)) {
                let x = Float(played + f) / Float(total)
                for c in 0..<width { data[f * width + c] *= x * x }     // squared sounds more even than a straight line
            }
            longest = max(longest, frames)
        }
        return longest
    }

    /// Float32, disjoint lists. Starting at tapIndex, pass one stereo buffer or two
    /// mono buffers (tapBuffers = 2). Other inputs are ignored. Mono gets (L+R)/2.
    /// Output channels after the first two and frames past the input are cleared.
    static func copy(_ input: UnsafePointer<AudioBufferList>, _ output: UnsafeMutablePointer<AudioBufferList>,
                     tapIndex: Int = 0, tapBuffers: Int = 1) {
        // mBuffers is the trailing array. Keep Swift overlay metadata lookups off the IO thread.
        let offset = MemoryLayout<AudioBufferList>.size - MemoryLayout<AudioBuffer>.size
        let src = (UnsafeRawPointer(input) + offset).assumingMemoryBound(to: AudioBuffer.self)
        let dst = (UnsafeRawPointer(output) + offset).assumingMemoryBound(to: AudioBuffer.self)
        let outputs = Int(output.pointee.mNumberBuffers)
        var channels = 0
        for i in 0..<outputs {
            let b = dst[i]
            channels += Int(b.mNumberChannels)
            if let data = b.mData { memset(data, 0, Int(b.mDataByteSize)) }
        }
        guard tapIndex >= 0, tapBuffers == 1 || tapBuffers == 2, tapIndex <= Int(input.pointee.mNumberBuffers) - tapBuffers else { return }
        let l = src[tapIndex], r = src[tapIndex + tapBuffers - 1]
        let stride = 3 - tapBuffers
        guard l.mNumberChannels == stride, r.mNumberChannels == stride,
              let left = l.mData?.assumingMemoryBound(to: Float.self),
              let right = r.mData?.assumingMemoryBound(to: Float.self) else { return }
        let frames = Int(min(l.mDataByteSize, r.mDataByteSize)) / (4 * stride)
        var channel = 0
        for i in 0..<outputs {
            let b = dst[i], width = Int(b.mNumberChannels)
            if width == 0 { continue }
            if let out = b.mData?.assumingMemoryBound(to: Float.self) {
                let n = min(frames, Int(b.mDataByteSize) / (4 * width))
                for f in 0..<n {
                    let a = left[f * stride], b = right[f * stride + stride - 1]
                    if channels == 1 { out[f] = (a + b) * 0.5 }
                    else if channel == 1 { out[f * width] = b }
                    else {
                        out[f * width] = a
                        if width > 1 { out[f * width + 1] = b }
                    }
                }
            }
            channel += width
            if channel >= 2 { break }
        }
    }
}
