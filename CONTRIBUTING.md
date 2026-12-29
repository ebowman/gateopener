# Contributing to GateOpener

Thanks for your interest in GateOpener. This is a small, focused project —
please keep contributions similarly small and focused.

## Getting started

No Apple Developer account or paid certificate is required to build, run,
and test the app from source:

```bash
swift build
swift test
scripts/build-app.sh   # produces a real, launchable GateOpener.app
```

See the [README](README.md#build-from-source) for details on the build
script and what an ad-hoc-signed local build can and can't do.

To exercise the app's logic without ever touching a real Comelit account or
a real gate, run with the mock environment variables set:

```bash
GATEOPENER_MOCK=1 GATEOPENER_MOCK_SELFTEST=1 swift run GateOpener
```

This runs the full self-test — status-item click routing, hotkey
registration, the event log, and shortcut persistence — against mocked
Comelit calls, and exits with `SELFTEST PASS`. It is the same gate CI
runs, and it never contacts the real service or opens a real gate.

(consult the code for the current self-test invocation if this drifts —
`GATEOPENER_MOCK` and `GATEOPENER_MOCK_SELFTEST` are the load-bearing
variables).

The iOS and Apple Watch apps are developed in a separate private repository
and distributed through TestFlight and the App Store. This repository contains
the macOS app and the shared core library. iOS app code up to commit 34d344b
remains in this repository's history under the MIT license.

## Testing the update check

Automatic checks run only from an app bundle, and not in mock, self-test or
video-verification mode (`GATEOPENER_MOCK`, `GATEOPENER_MOCK_SELFTEST`,
`GATEOPENER_VERIFY_DOOR_VIDEO`), so `swift run` does not exercise them.

DEBUG builds read the manifest URL from `GATEOPENER_UPDATE_MANIFEST_URL`;
release builds, including what `scripts/build-app.sh` produces, ignore it. The
manifest must be served over HTTP(S): a `file://` URL fails the status check.

To try the flow without publishing a release, put a debug binary in a copy of
the bundle with a **different bundle identifier**. A second
`ie.boboco.GateOpener` bundle would make the single-instance guard terminate
the copy you already have running.

```bash
scripts/build-app.sh && swift build
dir="$(mktemp -d)"
app="$dir/GateOpenerUpdateTest.app"
cp -R build/GateOpener.app "$app"
cp "$(swift build --show-bin-path)/GateOpener" "$app/Contents/MacOS/GateOpener"
plutil -replace CFBundleIdentifier -string ie.boboco.GateOpener.updatetest "$app/Contents/Info.plist"
codesign --force --deep --sign - "$app"

mkdir "$dir/feed"
cat > "$dir/feed/appcast.json" <<'JSON'
{"latestVersion": "999.0.0", "notes": "Test", "dmgURL": "https://github.com/ebowman/gateopener/releases/download/v999.0.0/GateOpener-999.0.0.dmg", "dmgSHA256": "0000000000000000000000000000000000000000000000000000000000000000"}
JSON
python3 -m http.server 8000 --bind 127.0.0.1 --directory "$dir/feed" &
GATEOPENER_UPDATE_MANIFEST_URL=http://127.0.0.1:8000/appcast.json "$app/Contents/MacOS/GateOpener"
```

About a minute after launch the menu should read **Update Available: 999.0.0…**.
A notification appears only if the test copy has notification permission. Quit
the test copy and stop the server (`kill %1`) when done.

- **Do not sign in (or out) in the test copy.** It has its own settings, so it
  has no selected gate and Settings opens by itself with a sign-in form. The
  update test needs no account. The test copy shares your installed copy's
  Keychain items (macOS may ask for access): signing in overwrites the stored
  credentials, and if login, gate discovery or gate selection then fails, the
  credentials and tokens are deleted, which signs out your installed copy.
  Signing out deletes them too.
- A fresh test copy cannot open the gate unless someone signs in, which is the
  thing not to do.
- Never click through to install from the test copy. With the bundle name
  used here the test copy quits and the swap script then aborts, because the
  DMG holds `GateOpener.app`, not `GateOpenerUpdateTest.app`. If the test
  bundle were itself named `GateOpener.app`, the installed update would
  relaunch as the real `ie.boboco.GateOpener`, whose single-instance guard
  would terminate your running installed copy.
- This recipe as a whole was written from the code and has not been run exactly
  as written (a similar procedure with extra stubbing was used during
  development).
- Overriding the manifest does not relax verification: `UpdateInstaller.verify`
  still requires an HTTPS DMG on `github.com`, a matching SHA-256 and
  notarization. With the placeholder manifest above, **Install and Relaunch**
  fails and changes nothing.

## Before opening a pull request

- Run `swift build` and `swift test` locally; both must pass.
- Keep changes scoped to one concern per PR — this makes review tractable.
- If you're touching anything that talks to the Comelit API
  (`Sources/GateOpenerCore/ComelitAPI.swift`, `GateClient.swift`,
  `TokenManager.swift`), read [docs/PROTOCOL.md](docs/PROTOCOL.md) first.
  Several behaviors there (the Generic Actuator filtering, the retry rules,
  the never-send-`value:false` rule) were discovered the hard way against
  real hardware and are safety- or account-security-critical — please don't
  "simplify" them without understanding why they're there.
- Never commit real credentials, tokens, account identifiers (including a
  real `aptId`), or any other account-specific data. Test fixtures should
  use obviously fake values.
- Match the existing code style: doc comments on public types and any
  non-obvious behavior, `swift-testing` (`@Test`/`#expect`) rather than
  XCTest for new tests.

## Reporting issues

Please open a GitHub issue. Include macOS version, GateOpener version (from
Settings), and steps to reproduce. Do not include real credentials, tokens,
or account-identifying details in a public issue.

## What this project is not looking for

- New third-party dependencies — `Package.swift` currently has none, and
  that's deliberate.
- Features that require credentials or access this project's maintainer
  cannot verify against the real Comelit cloud (video-path changes
  especially — see `docs/PROTOCOL.md`'s note on the WebRTC layer).
