import AppKit

/// The permission for system audio recording, which taps need.
enum Permission {
    enum State { case granted, denied, notAsked, unknown }

    // There is no public preflight for system audio. Keep TCC loaded for the callback.
    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int32
    private typealias Request = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void
    private static let service = "kTCCServiceAudioCapture" as CFString
    private static let tcc: (preflight: Preflight, request: Request)? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/TCC.framework/TCC", RTLD_LAZY),
              let preflight = dlsym(handle, "TCCAccessPreflight"),
              let request = dlsym(handle, "TCCAccessRequest") else { return nil }
        return (unsafeBitCast(preflight, to: Preflight.self), unsafeBitCast(request, to: Request.self))
    }()

    static var state: State {
        switch tcc?.preflight(service, nil) {
        case 0: return .granted
        case 1: return .denied
        case 2: return .notAsked
        default: return .unknown
        }
    }
    /// Asks the user. `done` is called on the main thread.
    static func ask(_ done: @escaping (Bool) -> Void) {
        guard let tcc else { DispatchQueue.main.async { done(false) }; return }
        tcc.request(service, nil) { granted in DispatchQueue.main.async { done(granted) } }
    }
    static func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AudioCapture")!)
    }
}
