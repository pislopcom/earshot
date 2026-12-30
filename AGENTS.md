# AGENTS.md

This file provides guidance to coding agents working with code in this repository.

Earshot is a macOS menu bar app that sends the sound of each app to an output of its own. `README.md` says what it does, what works so far and what is planned; read it first.

## Commands
- `scripts/build.sh` builds, runs the checks, then **quits the running app, replaces the one in `~/Applications`** and starts it again if it was running, or on first install. If a check fails, nothing is installed.
- `scripts/build.sh --no-install` stops after the checks and leaves `build/Earshot.app`. Delete it when done, or macOS may open that copy at login.
- Quick loop without a bundle:
  ```sh
  mkdir -p build/dev && swiftc -O -wmo -swift-version 5 -target arm64-apple-macos14.2 Sources/*.swift -o build/dev/Earshot
  build/dev/Earshot --check | grep -v '^ok'
  ```
- `--list` prints the outputs and the apps that use sound; `*` marks the Mac's output and what is playing.

There is no Xcode project, Swift package, linter or XCTest. Only the Command Line Tools are needed, so `@State` can't be used in SwiftUI: its macro comes with Xcode. Use `@StateObject` with a small class.

## How it fits together
- `Audio.swift` reads Core Audio's objects: outputs, and processes that use sound.
- `Apps.swift` groups those processes by app, without asking macOS anything, so it can be checked. Browsers play sound in helper programs inside their own bundle.
- `Rules.swift` decides which app goes to which output and what the menu lists, and stores the choices. No sound in it, so it can be checked.
- `Route.swift` is one app to one output. `Router.swift` keeps the routes in step with the choices, apps and outputs.
- `Hush.swift` mutes apps for a moment while sound moves, with `.muted` taps that nobody reads. `Router.quiet` calls it before a route stops or changes.
- `Permission.swift` reads and asks for the permission with the private TCC framework, as there is no public way.
- `AppIcon.swift` draws the Finder icon during the build.
- `main.swift` has the menu, which is read when it opens.

## Routing
Built from Apple's headers. What is heard can only be tested by hand; the README says what hasn't been tested yet.
- For each app with an output other than the Mac's: a private process tap of all its processes, with `.mutedWhenTapped`, so the app is heard normally again if Earshot stops. A private aggregate device has the chosen output, which gives the clock, and the tap with drift compensation. An IOProc copies the sound.
- The IOProc runs on a real-time thread: no locks, allocation, logging or Objective-C in it.
- An output can have a microphone, whose streams are then inputs of the aggregate too. They are switched off for the IOProc and never copied. If the tap's stream can't be told from them, `Route` throws.
- While a tap is read its app is muted. Anything that stops the copying must stop the route: `onBroken` does that when the aggregate changes. Without a clear permission there is no tap.
- Router uses listeners, not a timer. Making a route fires them too, so `refresh()` changes only differences, and a failed route gets three more tries.
- Remember outputs by UID, never by `AudioObjectID`, which changes. Earshot's own devices have a UID that starts with `Rules.ownDevicePrefix`.
- Open question: Safari plays sound in a WebKit process outside of its bundle, which `SoundApp.app(of:)` doesn't find.
- The permission (`NSAudioCaptureUsageDescription`) belongs to the signed app, so test with the installed app and not from a terminal.

## Keep it this way
- The app stays in the App Sandbox (`scripts/Earshot.entitlements`). Never add a `com.apple.security.network.*` entitlement. The binary of the quick loop is not in the sandbox, so try anything new that touches the system with the signed app. Its settings are in `~/Library/Containers/com.pislop.earshot`. Never start the quick loop's binary without `--check`, `--list` or `--permission`: its lock file is elsewhere, so it would run next to the installed app.
- Sound is passed on and never recorded or stored. Nothing is sent anywhere.
- When Earshot quits, crashes or loses an output, every app must be heard again. Silence while sound moves ends after `Hush.longest` at most.
- One running copy (`isOnlyCopy`), and one `Earshot.app` on the Mac.
- No GitHub Actions, CI, or builds on push.

## Changes
- Add a check to `Checks.swift` for each change in behavior. What is heard can only be tested by hand.
- The version is `CFBundleShortVersionString` in `scripts/build.sh`. Raise it for anything a user would notice.
- Update `README.md` when behavior changes.
