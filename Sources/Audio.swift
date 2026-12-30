import CoreAudio
import Foundation

/// Reads Core Audio's objects: outputs, and the processes that use sound. Needs no permission.
enum Audio {
    struct Output: Equatable { let id: AudioObjectID, uid: String, name: String }
    /// A program that Core Audio knows, which is not always an app: browsers play sound in helper programs.
    struct Process: Equatable { let id: AudioObjectID, pid: pid_t, path: String, isPlaying: Bool }

    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: s, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    /// Only for plain values such as numbers.
    static func value<T: BitwiseCopyable>(_ id: AudioObjectID, _ s: AudioObjectPropertySelector, _ start: T) -> T? {
        var a = address(s), v = start, size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(id, &a, 0, nil, &size, &v) == noErr ? v : nil
    }
    static func text(_ id: AudioObjectID, _ s: AudioObjectPropertySelector) -> String? {
        var a = address(s), v: Unmanaged<CFString>?, size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &v) == noErr else { return nil }
        return v?.takeRetainedValue() as String?
    }
    static func list(_ id: AudioObjectID, _ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var a = address(s, scope), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var out = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &out) == noErr else { return [] }
        return Array(out.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))      // it can have become shorter
    }

    static func outputs() -> [Output] {
        list(system, kAudioHardwarePropertyDevices).compactMap { id in
            guard !list(id, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput).isEmpty, value(id, kAudioDevicePropertyIsHidden, UInt32(0)) != 1,
                  let uid = text(id, kAudioDevicePropertyDeviceUID), !uid.hasPrefix(Rules.ownDevicePrefix),
                  let name = text(id, kAudioObjectPropertyName) else { return nil }
            return Output(id: id, uid: uid, name: name)
        }
    }
    static func defaultOutput() -> AudioObjectID? { value(system, kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID(0)) }

    static func processes() -> [Process] {
        list(system, kAudioHardwarePropertyProcessObjectList).compactMap { id in
            guard let pid = value(id, kAudioProcessPropertyPID, pid_t(0)), pid > 0 else { return nil }
            var path = [CChar](repeating: 0, count: 4096)
            guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return nil }
            return Process(id: id, pid: pid, path: String(cString: path), isPlaying: value(id, kAudioProcessPropertyIsRunningOutput, UInt32(0)) == 1)
        }
    }
}
