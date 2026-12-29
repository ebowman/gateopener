# What GateOpener collects

This page describes the anonymous usage data the GateOpener apps for Mac,
iPhone and Apple Watch send to [TelemetryDeck](https://telemetrydeck.com/), an
analytics service. You can turn it off; see [Opting out](#opting-out).

## What is collected and why

To find out whether the app works (does the gate open, does the video arrive,
how long does it take, what fails) and which features are used, the app sends
a small "signal" when certain things happen. Data comes from two places:

1. **GateOpener's own signals**, listed below. Every value is one of a fixed
   list written into the app. Times and counts are sent only as ranges.
2. **What the TelemetryDeck software kit (SDK) adds by itself**, such as the
   app version, device model and session statistics. See
   [below](#what-the-telemetrydeck-sdk-adds).

## GateOpener's signals

Recurring values:

- **Duration ranges:** `<0.5s`, `0.5-1s`, `1-2s`, `2-4s`, `4-8s`, `8-15s`,
  `15-30s`, `>30s`, `unknown`.
- **Count ranges:** `0`, `1`, `2`, `3`, `4-5`, `6-10`, `>10`, `unknown`.
- **Error categories:** `none`, `offline`, `timeout`, `auth`, `http4xx`,
  `http5xx`, `doorBusy`, `noFirstFrame`, `mediaStall`, `iceFailed`,
  `stunTimeout`, `signalingFailed`, `permissionDenied`, `other`. These are
  categories only; no error message or server response is sent.

### `GateOpener.gate.open`

One for each time you ask for the gate to open. Mac, iPhone and Apple Watch.

| Parameter | Meaning | Possible values |
|---|---|---|
| `source` | Where you pressed | `appButton`, `widget` (iPhone widgets and Control Center control), `watch` (watch app, and Siri or the Action button on the watch), `watchComplication` (Smart Stack and watch control), `shortcut` (Siri and Shortcuts on iPhone), `macMenu`, `macHotkey`, `notificationRetry` |
| `outcome` | How it ended | `success`, `failure`, `cancelled` |
| `errorCategory` | Why it failed (`none` unless it failed) | Error categories |
| `attempts` | Requests sent to open the gate | Count ranges |
| `duration` | Time from press to result | Duration ranges |
| `network` | Kind of connection | `wifi`, `cellular`, `wired`, `other`, `unknown` |

A press made from a widget or control is held on the device and sent the next
time the app itself runs (at most 50 are held).

### `GateOpener.video.session`

One for each time the live door camera is viewed. Mac and iPhone.

| Parameter | Meaning | Possible values |
|---|---|---|
| `mode` | Kind of session | `view` |
| `trigger` | Mac only (not sent from iPhone): why it was shown | `gateOpen`, `manual` |
| `firstFrame` | Time until the first picture | Duration ranges, or `none` if no picture arrived |
| `end` | Why it ended | `userClosed`, `hardTimeout`, `doorEnded`, `failed`, `superseded` |
| `errorCategory` | Why it failed (`none` unless it failed) | Error categories |
| `streamed` | How long video played | Duration ranges, or `none` |
| `pair` | How the video travelled | `relay`, `host`, `srflx`, `prflx`, `unknown` |
| `network` | Kind of connection | `wifi`, `cellular`, `wired`, `other`, `unknown` |
| `attempt` | Tries since the last one that showed a picture | Count ranges |
| `cooldownWait` | Time spent waiting before connecting, when a session started soon after the previous one ended | Duration ranges, or `none` |
| `stun` | Where a network setting used to set up video came from | `fresh`, `cached`, `none` |

### `GateOpener.call.session`

One for each call session (two-way audio with the door). iPhone only.

| Parameter | Meaning | Possible values |
|---|---|---|
| `connect` | Time until the first picture | Duration ranges, or `none` |
| `end` | Why it ended | `userClosed`, `hardTimeout`, `doorEnded`, `failed`, `superseded` |
| `errorCategory` | Why it failed | Error categories |
| `duration` | Length of the session | Duration ranges |
| `audioIn` | Whether any sound arrived from the door | `yes`, `no`, `unknown` |
| `audioOut` | Whether any sound was sent to the door | `yes`, `no`, `unknown` |
| `video` | Whether a picture arrived | `yes`, `no` |
| `micPermission` | Microphone permission | `granted`, `denied`, `undetermined` |
| `muted` | Whether you muted the microphone | `yes`, `no` |
| `pair` | How the call travelled | `relay`, `host`, `srflx`, `prflx`, `unknown` |
| `network` | Kind of connection | `wifi`, `cellular`, `wired`, `other`, `unknown` |
| `cooldownWait` | Time spent waiting before connecting, when a session started soon after the previous one ended | Duration ranges, or `none` |

No audio or video is ever sent to TelemetryDeck.

### `GateOpener.auth.signIn`

After a sign-in attempt. Mac and iPhone.

| Parameter | Meaning | Possible values |
|---|---|---|
| `outcome` | Result | `success`, `failure`, `cancelled` |
| `errorCategory` | Why it failed | Error categories |

### `GateOpener.auth.signOut`

After signing out. Mac and iPhone.

| Parameter | Meaning | Possible values |
|---|---|---|
| `reason` | Why | `user`, `tokenRejected` (defined, not currently sent) |

### `GateOpener.update.check`

After a check for a new version. Mac only.

| Parameter | Meaning | Possible values |
|---|---|---|
| `trigger` | Who asked | `automatic`, `manual` |
| `outcome` | Result | `upToDate`, `available`, `failed`, `skipped` |

### `GateOpener.update.install`

When a new version is first run, or installing an update fails. Mac only.

| Parameter | Meaning | Possible values |
|---|---|---|
| `outcome` | Result | `installed`, `installFailed` |

### `GateOpener.settings.changed`

When one of these settings is changed. On iPhone only `telemetry` is reported.

| Parameter | Meaning | Possible values |
|---|---|---|
| `setting` | Which setting | `telemetry`, `launchAtLogin`, `automaticUpdateChecks`, `globalHotkey` (whether one is set, not which keys) |
| `value` | New state | `on`, `off` |

## What the TelemetryDeck SDK adds

GateOpener uses TelemetryDeck's SwiftSDK 2.14.3 with its default settings.

**Signals it sends by itself:**

- `TelemetryDeck.Session.started`: when the SDK starts, and on iPhone and
  watch when you return to the app after more than five minutes away.
- `TelemetryDeck.Acquisition.newInstallDetected`: the first time it runs on a
  device, with the date. It can be sent again after long disuse: the SDK
  drops session history older than 90 days, and if none is left when the app
  starts, it also resets the date of first use.

**With every signal (GateOpener's and its own):**

| Group | What is in it |
|---|---|
| Envelope | TelemetryDeck app id, signal name, the hashed user identifier, a random session id, the time (to the second), whether it is a test build |
| App | Version, build number, SDK name and version |
| Device | Model, processor architecture, operating system and its version, platform, screen size and scale, orientation, time zone (as an offset from UTC) |
| How it is running | Simulator, debug, TestFlight or App Store build; target environment |
| Language and region | Locale, region, app language, preferred language, layout direction |
| Appearance and accessibility | Light or dark appearance. iPhone: reduce motion, bold text, invert colours, increased contrast, reduce transparency, differentiate without colour, preferred text size. Mac: reduce motion, invert colours |
| Calendar | Day of week, month and year, week, month, quarter, weekend or not, hour of the day |
| Usage history | Date of first use, number of sessions, number of days used (in total and in the last month), and the **length in seconds of your previous session and your average session** |

Several of these are sent twice, under an older and a newer name. The session
lengths are exact numbers of seconds that the app was in use, unlike the
ranges in GateOpener's own signals.

## What is never collected

The parameters of GateOpener's own signals never contain: your name, e-mail
address, password or sign-in tokens; apartment, gate or door ids or names; IP
addresses or host names; web addresses; network connection details used to set
up video; error messages or server responses; exact times or durations (only
ranges); audio, pictures or video; your location; or which keys your shortcut
uses.

That is about the parameters. Every signal, GateOpener's own included, is also
sent with the time it was recorded, to the second. TelemetryDeck says in its
[privacy FAQ](https://telemetrydeck.com/faq/analytics-data-privacy/) that its
servers store that time rounded to the hour. The SDK additions above also
include exact session lengths in seconds, and your region, language and time
zone, but no location reading. As with any internet connection, the server sees
your IP address when a signal arrives; TelemetryDeck says it does not read or
store it for signals from apps.

## The anonymous identifier

Each installation has an identifier: on the Mac, a random one the SDK generates
and stores with the app's preferences; on iPhone and Apple Watch, the
identifier Apple gives an app maker for that device. Nothing about your Comelit
account goes into it. The SDK hashes it on the device before sending, without
any salt specific to this app. TelemetryDeck's servers then add their own salt
and hash it again
([Anonymization of user data](https://telemetrydeck.com/docs/articles/anonymization-how-it-works/)).
Because a phone and a watch are separate devices, they count separately.

## Opting out

Sharing is on until you turn it off with **Share anonymous usage data**:

- **Mac:** in Settings.
- **iPhone:** in Settings, under Privacy; also on the sign-in screen.
- **Apple Watch:** it has no switch of its own and follows the iPhone. The
  watch sends nothing until it has received your choice from the phone. A
  later change takes effect when the watch receives it, which may not be until
  the watch app next runs. While the iPhone is signed out, the choice is not
  sent to the watch.

Turning it off sends one last signal recording that it was turned off, then
stops the SDK and discards presses still waiting to be sent. That last signal
is best effort: it may be lost, for example if you are offline. Your choice is
kept when you sign out.

## Where the data goes

Signals are sent over HTTPS to `nom.telemetrydeck.com`
([App Privacy Report](https://telemetrydeck.com/docs/articles/app-privacy-report/)).
TelemetryDeck says, in its
[compliance FAQ](https://telemetrydeck.com/faq/compliance/), that since April
2026 it stores data with Hetzner in Falkenstein, Germany and Helsinki,
Finland. (The same page also has an older answer naming other hosting
providers.)

TelemetryDeck's [privacy FAQ](https://telemetrydeck.com/faq/analytics-data-privacy/)
also says that it does not read or store IP addresses for signals from apps,
that it stores signal times rounded to the hour, that it uses aggregated device
and system-version figures for its own public surveys, and that it cannot
delete the data of one user or installation.

## Maintainer notes

- No app-specific salt is configured for the identifier hash, by decision: the
  Mac app's source is public, so a salt written into it would be public too.
- A test (`TelemetryDocCoverageTests`) fails if a signal or parameter in the
  code is missing from this page. It does not check the values.
- The Mac app has no `PrivacyInfo.xcprivacy`: although Apple says collected
  data is to be declared on all platforms, it ties enforcement of
  [privacy manifests](https://developer.apple.com/documentation/bundleresources/privacy-manifest-files)
  to App Store Connect submissions and does not list one as a requirement for
  notarised Developer ID distribution (checked 2026-12-29).
