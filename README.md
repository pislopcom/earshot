<img src="docs/slop-seal.png" width="130" align="right" alt="PiSlop seal: 100% certified slop, open source">
<img src="docs/icon.png" width="128" alt="Earshot icon">

# Earshot

A menu bar app for the Mac that sends the sound of each app to the output you choose: music to the speakers, a call to
your headphones. macOS itself has one output for all apps.

`scripts/build.sh` builds and checks the app, moves it to `~/Applications`, and starts it on first install or if it was
running. Needs macOS 14.2 or later and only the Command Line Tools. `scripts/uninstall.sh` removes it.

> [!CAUTION]
> **Protect your ears and your speakers.** Earshot moves live sound between outputs, and each output has its own volume, so
> an app can suddenly be much louder than you expect. Earshot mutes and fades while sound moves, but can't know how loud an output is.
> - Before you choose an output, turn its volume down and take your headphones off. Then turn it up slowly.
> - The volume keys normally change the Mac's output, not the one you chose for an app.
> - If an output is unplugged, or Earshot quits or crashes, its apps continue on the Mac's output, at the volume set there. That can be
>   the speakers, where others hear it too.
>
> This is an early version, and [some of it hasn't been tested yet](#known-limits). Don't rely on it where a sudden loud sound or
> silence could do harm, such as on stage or for alarms. It comes without any warranty.

## Use
- The menu shows the outputs, with the Mac's own one marked, and the apps that are playing. Choose an output in the submenu
  of an app. Apps without a choice stay on the Mac's output.
- The choice is remembered, and used again when the app or the output comes back. If the output is unplugged, the app goes
  to the Mac's output.
- macOS asks for the permission to record system audio the first time. Without it, Earshot leaves all apps on the Mac's
  output and says so in the menu.
- When Earshot quits, every app is heard on the Mac's output again.
- When you choose an output for an app, that app is silent for about half a second. When the Mac's output changes, a chosen output is
  unplugged or the Mac wakes up, all apps on the Mac's output are. Nothing is then heard on the wrong output while the sound moves.
  If an output isn't ready at once, the silence lasts up to 4 seconds. This needs the permission for system audio.
- On an output you chose for it, an app starts silent and rises to its normal level within a second.
- Without a signing certificate, macOS forgets the permission with each new build. `scripts/make-certificate.sh`, run once
  before building, makes one in your login keychain that is only for signing code on this Mac.

## Privacy
- Sound is only passed on. It is never stored, and nothing is sent anywhere.
- Earshot has no access to the internet or the local network. It runs in Apple's App Sandbox without the network
  entitlements, so macOS blocks every connection. The build tests this and stops if a connection is possible. To see for
  yourself, `codesign -d --entitlements - ~/Applications/Earshot.app` must show the sandbox and nothing about `network`.
- While an app is sent to another output, macOS shows a purple dot in the menu bar: Earshot is capturing that app's sound to
  pass it on. It doesn't use the microphone, which would show an orange dot.

## How it works
- For each app with another output, Earshot makes a Core Audio process tap, which mutes the app on its usual output, and a
  private device that plays the sound on the chosen one. Only Earshot can see that device.
- It waits for macOS to report changes in apps and outputs, and doesn't use a timer to look for them.
- macOS has no public way to read the state of the permission, so Earshot uses the private TCC framework for that. A new
  version of macOS may break it; apps then stay on the Mac's output.

## Known limits
- Not tested enough yet: long playback, 44.1 and 48 kHz together, unplugging an output while it plays, a crash of Earshot,
  whether the microphone of a headset really stays off, and the muting while sound moves.
- Safari isn't supported: it plays sound in a process outside of its own app.
- macOS tells about a new output only after the switch, so a very short sound can still slip through before the mute.
- There is no volume for each app, and no setting to open at login.
- Outputs with a stereo microphone are refused, since its stream looks like the app's sound. The app stays on the Mac's output.
- Outputs with more than two channels get the sound on the first two.
- All windows and profiles of a browser share one output.

## Checks
`~/Applications/Earshot.app/Contents/MacOS/Earshot` with:
- `--check` tests the grouping of apps, the rules, the saved choices, the copying of sound and the network block. The build runs it too.
- `--list` prints the outputs and the apps that use sound; `*` marks the Mac's output and what is playing.
- `--permission` prints the state of the permission for whatever started it, so in a terminal that is the terminal's.

## Bugs and ideas
Open an issue. Pull requests are turned off.

## License
[MIT](LICENSE)

<p align="center"><a href="https://github.com/pislopcom"><img src="docs/pislop-banner.gif" width="468" height="60" alt="Welcome to PiSlop: free Mac apps, 100% open source, 100% slop"></a></p>
