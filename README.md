<p align="center">
  <img src="design/readme-icon.svg" alt="Callback app icon" width="240">
</p>

<h1 align="center">Callback for iPhone, iPad, Mac and Apple Vision Pro</h1>

<p align="center">
  <a href="https://github.com/ha-callback/ios/actions/workflows/build.yml"><img src="https://github.com/ha-callback/ios/actions/workflows/build.yml/badge.svg?branch=main" alt="Build"></a>
  <a href="https://github.com/ha-callback/ios/actions/workflows/build.yml"><img src="https://img.shields.io/endpoint?url=https%3A%2F%2Fraw.githubusercontent.com%2Fha-callback%2Fios%2Fbadges%2Fcoverage.json" alt="Coverage"></a>
  <a href="https://github.com/ha-callback/ios/releases/latest"><img src="https://img.shields.io/github/v/release/ha-callback/ios?label=version" alt="Latest version"></a>
  <img src="https://img.shields.io/badge/iOS-17%2B-black?logo=apple" alt="iOS 17+">
  <img src="https://img.shields.io/badge/macOS-14%2B-black?logo=apple" alt="macOS 14+">
  <img src="https://img.shields.io/badge/visionOS-1%2B-black?logo=apple" alt="visionOS 1+">
  <a href="LICENSE"><img src="https://img.shields.io/github/license/ha-callback/ios" alt="MIT licence"></a>
</p>

The Apple app for [Callback](https://github.com/ha-callback/integration):
Home Assistant calls you, speaks, and listens to your answer.

One multiplatform SwiftUI target (no Mac Catalyst):

| Platform | Minimum | How a call rings |
| --- | --- | --- |
| iPhone | iOS 17 | CallKit: the system call screen, including on the lock screen |
| iPad | iPadOS 17 | CallKit, same as iPhone. All orientations and multitasking. |
| Apple Vision Pro | visionOS 1 | CallKit |
| Mac (native) | macOS 14 | A time-sensitive notification with **Answer** / **Decline** buttons, plus the app's own call window. macOS has no CallKit or VoIP push. |

Sign-in: **Sign in with Home Assistant** opens Home Assistant's own login page
in the system sign-in sheet (OAuth with PKCE), so every login method it supports
works, including two-factor authentication, and the app never sees your
password. Needs the Callback integration 0.3.0 or newer.

**Talk to Home Assistant** starts a call to your Home Assistant's assistant from
the app (a CallKit outgoing call on iPhone, iPad and Vision Pro; the call window
on the Mac). Needs the Callback integration 0.5.0 or newer.

Implements the integration's protocol spec (`spec/openapi.yaml` and
`spec/asyncapi.yaml` in ha-callback/integration) and the relay API (ha-callback/relay).

## Build

```bash
brew install xcodegen
```

```bash
xcodegen
```

`project.yml` has the publisher's team ID (`DEVELOPMENT_TEAM`) and App ID
(`PRODUCT_BUNDLE_IDENTIFIER`, `com.sushant.ha-callback`). For your own build,
change both. The same App ID is used on every platform, so one purchase covers
iPhone, iPad, Mac and Vision Pro.

Swift package versions are pinned in `Package.resolved`; `xcodegen` copies it
into the project. After updating packages in Xcode, copy
`Callback.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`
back and commit it.

Firebase: Crashlytics (crash reports), Analytics (active users and
crash-free stats; iPhone, iPad and Mac) and Remote Config. No Performance
Monitoring. The repo has a
placeholder `Callback/GoogleService-Info.plist`, which leaves all of it off
(Settings > Debug > View debug log says "no Firebase config"). To turn it on,
add an iOS app with your bundle ID in the Firebase console, download its
`GoogleService-Info.plist` over the placeholder, and keep it out of commits:

```bash
git update-index --skip-worktree Callback/GoogleService-Info.plist
```

Release builds upload their symbols to Crashlytics (a build phase in
`project.yml`). To check crash reports end to end, use Settings > Debug >
Test crash reporting (not with Xcode's debugger attached), then open the app
again.

Remote Config parameters:

| Key | Type | Effect |
| --- | --- | --- |
| `relay_outage` | Boolean | `true`: an alert when the app opens ("Calls may not ring"), a badge on the Settings tab and the same message at the top of it. Open apps pick up changes within seconds. |

### Xcode Cloud

The Xcode project isn't in git, so `ci_scripts/ci_post_clone.sh` makes it with
XcodeGen right after Xcode Cloud clones the repo. To set up a workflow, run
`xcodegen`, open the project and choose Integrate > Create Workflow with the
`Callback` scheme. For Firebase (crash reports, analytics, remote config), add a secret environment variable
`GOOGLE_SERVICE_INFO_PLIST` to the workflow with the output of:

```bash
base64 < Callback/GoogleService-Info.plist | pbcopy
```

The app doesn't have a relay address built in: Home Assistant tells it which
relay to use. For a personal build, pick "My own build of the app" in the
integration, which then pushes with your APNs key itself. For an App Store
build, set "Push relay" in the integration's options to your deployed relay.

Push notifications don't work in the simulator. Test on real devices.
Xcode builds use the APNs sandbox and TestFlight/App Store builds use
production. The app detects which one it is from its provisioning profile.

### Apple developer portal

1. **Identifiers**: App ID with **Push Notifications** and **Time Sensitive
   Notifications** (the latter is used by the Mac app).
2. **Keys**: an APNs key (`.p8`) for the relay. One key covers all platforms.

## How calls work

- **iPhone, iPad, Vision Pro**: a PushKit VoIP push from the relay is reported
  to CallKit right away. iOS requires this for every VoIP push, including when
  signed out or busy (the call is then ended immediately). The app connects to
  Home Assistant while ringing, so the ringing stops ("answered elsewhere")
  when another device answers first.
- **Mac**: a time-sensitive notification. If the app is running it also rings
  and opens the call window. **Answer** launches the app if needed. A
  notification that arrives after the ring time (e.g. the Mac was asleep)
  is ignored.
- **Audio**: `AVAudioEngine` with voice processing (echo cancellation) and
  16 kHz mono PCM both ways over the call WebSocket.
- **Natural conversations** (Callback integration 0.8.0+): speech plays as
  it arrives instead of after the whole clip; with barge-in the microphone
  streams the whole call and Home Assistant can stop playback when you talk
  over it; the "your turn" beep only plays when Home Assistant asks for it,
  and comes with a short haptic tap while the app is on screen.
- **Debug log**: what's said on calls isn't logged, only how long each line
  was, unless you turn on **Full logging** in Settings > Debug for 30 minutes.

## App Store checklist

- **China**: Apple rejects apps that use CallKit in the China storefront.
  Remove China from availability in App Store Connect.
- **Review needs a working server**: a demo Home Assistant instance reachable from the
  internet with the integration installed, a test user, and a short video
  of a call. Explain in the review notes that the app needs Home Assistant.
- **VoIP background mode**: every VoIP push shows a call (see above).
- **Mac App Store**: the Mac build is sandboxed, with network client and
  microphone only.
- **Privacy**: you need a privacy policy URL. The relay receives push tokens and
  IP addresses. Audio never touches your servers.
- **Name and branding**: Home Assistant is a trademark of the Open Home
  Foundation. Don't present the app as official. Check their brand guidelines.

## License

[MIT](LICENSE)

Icons are [Material Design Icons](https://pictogrammers.com/library/mdi/) by
Pictogrammers, [Apache 2.0](https://github.com/Templarian/MaterialDesign/blob/master/LICENSE).
