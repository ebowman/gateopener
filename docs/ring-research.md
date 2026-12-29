# Can GateOpener ring? Desk-research verdict

Bead `gateopener-4u2.16`, written 2026-12-29. Desk research only: nothing here
was tested against the door, the Comelit cloud or any broker. Sources are the
research archive in the sibling `../comelit` repository (memory keys are quoted
as `key`, readable there with `bd recall <key>`), files in that repository, and
public web pages.

Two labels are used throughout:

- **Archive** means the fact was verified earlier and recorded in a memory or a
  capture file.
- **Inference** means it is my reasoning from those facts or from public
  documentation. It has not been tested.

"Ring" means: a visitor presses the gate button and GateOpener shows an incoming
call within a couple of seconds, including when the app is not running.

## Verdict

**Mac: works with hardware.** With software alone the Mac can only learn about a
ring after the call has ended, roughly 30 seconds late (Archive:
`comelit-ring-detection-measured-latency`). That is a "you missed a ring"
notice and not a ring. An instant ring needs a small listener board on the
intercom's two-wire bus, which then tells the Mac over the home network
(Archive: `comelit-instant-ring-detection-requires-local-bus`). Two cheap
owner-run checks (experiments 1 and 2 below) could still turn up a software
route, so "not possible without hardware" is a medium-confidence statement, not
a proven one. Confidence: medium.

**iOS: works with hardware plus a small push relay of our own; otherwise not
possible today.** iOS only wakes a closed app for a push notification, so
something must send that push at ring time. Comelit's cloud sends it to
Comelit's own app and to nobody else (Archive:
`comelit-doorbell-ring-wake-up-path-captured-2026`). The only software route is
for Comelit to agree to push to our app through its third-party programme, which
is a support conversation with an unknown outcome (Archive:
`comelit-official-third-party-sdk-fcm-apns-path`). Failing that, the bus
listener has to feed a relay that calls Apple's push service. Confidence: high
that there is no route without a push; medium on which push style is best.

**Both platforms, the honest summary:** nothing in the archive or in public
projects offers an instant ring for this installation without either new
hardware or Comelit's cooperation.

## Routes at a glance

| # | Route | Latency | What it needs | Works for other users? | Risk |
|---|---|---|---|---|---|
| A | Poll the cloud call history from the Mac | about 30 s (after the call ends) | Nothing new; the Python project already does it | Yes, any account | Low. Not a ring, only a late notice |
| B | Poll a different history type (`CALL_EVENT`) | Unknown, possibly seconds | One owner-run check (experiment 1) | Yes, if it works | Low. May well return nothing useful |
| C | Listener board on the intercom bus, to the Mac over the LAN | Under 1 s (Inference) | Board, access to the indoor unit's terminals, a Simplebus installation | Only users who fit a board | Medium: wiring on a live bus; bus type here is unconfirmed |
| D | Route C plus our own push relay, to the iPhone | 1 to 3 s (Inference) | C, plus an Apple push key on an always-on machine | Only users with a board and a relay | Medium: a signing key to protect, a relay to keep running |
| E | Comelit third-party programme pushes to our app | Instant (same path as the official app) | Comelit's approval and library access | Yes, the only route that generalises on iOS | High uncertainty: programme may refuse; licence may not suit an open-source app |
| F | Watch the indoor unit's network traffic at the router | About 1 s (Inference) | A router that can mirror or count one device's traffic | No, owner's home only | High: a guess from traffic volume, false alarms likely |
| G | Alexa skill announcement | Instant, to a person | Official skill and an Alexa device or the Alexa app | Yes, but outside GateOpener | Low. Cannot reach our software at all |
| H | Probe the door with video offers to see if it is busy | n/a | n/a | n/a | Rejected: it would block real calls (see question 4) |
| I | Local protocol on the indoor unit (ICONA Bridge) or a local MQTT broker | n/a | Higher-tier indoor unit or a home-automation hub | Not here | Ruled out for this installation |

## The seven questions

### 1. What happens between the button press and the official app ringing?

Confidence: high for the phone-side steps, low for the door-to-cloud step.

1. The visitor presses the button. On a Simplebus installation the entrance
   panel sends a short call message along the two-wire bus to the indoor units:
   two "ring" messages (code 48) and one "ring and end of call" message (code
   50), each carrying the apartment's address (public:
   https://github.com/plusvic/simplebus2-intercom). *Inference:* that this
   installation uses that bus. The archive never recorded the model numbers.
2. The Wi-Fi indoor unit tells Comelit's cloud. *Inference:* the archive shows
   that exactly one Comelit device is on the home network and that it is the
   bridge to the cloud (Archive: `comelit-icona-bridge-local-protocol-lead`),
   and that the device configuration names a cloud message broker (Archive:
   `comelit-cloud-webrtc-video-research-no-oss-client`). Nobody has observed
   what the unit actually sends at ring time.
3. The cloud asks Apple to deliver a VoIP push to the official app. Archive:
   the app was silent, then woke and sent its call offer a few log lines later,
   with nothing inbound on any connection the capture could read; Apple's push
   connection is certificate-pinned, so the push itself could not be read
   (`comelit-doorbell-ring-wake-up-path-captured-2026`,
   `../comelit/docs/ring-capture-2026-08-27/README.md` section 1).
4. If the official Alexa skill is linked, the cloud also reports a doorbell
   press to Amazon (Archive: `comelit-alexa-doorbell-notification-route`; this
   comes from Comelit's guide and was not captured).
5. The app wakes, gathers its network candidates and sends one video-call offer
   carrying a call number; the answer arrives about 1.2 s later and media flows
   about 2.5 s after the app woke (Archive: the capture README, section 2).
   *Inference:* the call number arrives in the push, because the on-demand
   "view door" request carries none (Archive:
   `comelit-on-demand-view-door-capture-2026-09`).
6. When the call ends the cloud writes a history record, about 26 s after the
   press (Archive: `comelit-ring-detection-measured-latency`).

Where a third party could watch:

| Point | Observable by us? |
|---|---|
| The bus wire (step 1) | Yes, with a listener board. Instant |
| Indoor unit to cloud (step 2) | Only traffic volume and timing, and only from the router (question 2) |
| Cloud to Apple (step 3) | No. Bound to Comelit's app and signing key. Open only through route E |
| Cloud to Amazon (step 4) | No. Third parties cannot subscribe to another vendor's device events (Archive: `comelit-alexa-cannot-forward-ring-to-own-backend`) |
| A cloud data channel | No. The one checked carried only sign-in messages (Archive: `comelit-firebase-is-not-a-ring-channel-checked`) |
| The history record (step 6) | Yes, about 30 s late |

### 2. Can a Mac on the home network see ring-time traffic passively?

Verdict: probably not in a useful way. Confidence: medium. Unknown until the
capture below is run.

- Archive: the indoor unit has no open ports, advertises nothing over Bonjour
  and is the only Comelit device on the network
  (`comelit-icona-bridge-local-protocol-lead`,
  `comelit-hub-mqtt-default-credentials-pointer`). So there is no local service
  to subscribe to.
- Inference: its ring-time traffic goes to the cloud, addressed to the router.
  A Mac that is merely another Wi-Fi client does not receive other devices'
  one-to-one traffic. It only receives broadcast and multicast packets.
- Archive gap: nobody has recorded whether the unit sends any broadcast or
  multicast packet when the bell is pressed. The ring capture was taken on the
  phone's traffic through a proxy, not on the network.
- Inference: even encrypted, the unit's traffic should show a burst at ring
  time. A router that can mirror one device's traffic, or report per-device
  counters, could turn that into a "probably a ring" signal (route F). It would
  also fire on firmware checks and on anyone opening the camera view, so it is
  a last resort.

**The one capture that settles it** (owner runs it; it only listens):

1. On the Mac, start a packet capture on the Wi-Fi interface limited to frames
   whose source is the indoor unit's hardware address, plus all broadcast and
   multicast frames.
2. Note the time, have someone press the gate button once, let it ring out
   without answering, wait one minute, stop.
3. Look for any frame from the indoor unit within two seconds of the press.

If there is none, passive detection from the Mac is dead and only the router
vantage remains. If there is one, it is a free ring signal for the Mac in this
home. If the router supports mirroring, repeat with the unit's full traffic to
judge whether route F has a clean signature. Keep the capture file out of the
repository: it contains home addresses.

### 3. Does the Comelit Hub MQTT channel carry doorbell events?

Verdict: no, and this installation does not have the hub anyway. Confidence:
high.

- The linked project lists lights, shutters, energy, climate, sensors,
  automations, scenarios and the alarm. It does not mention intercom, doorbell
  or ring events. The only door-related item is a scene that can trigger
  opening a door. It needs a Comelit Hub or Vedo alarm panel reachable by
  address, plus the hub's serial number
  (https://github.com/gicamm/homeassistant-comelit).
- Home Assistant's built-in Comelit integration covers the serial bridge and
  the Vedo alarm only, with no intercom entities
  (https://www.home-assistant.io/integrations/comelit/).
- Archive: that hub is a different product with its own local broker. This
  installation has no such hub: the only Comelit device on the network has the
  broker ports closed (`comelit-hub-mqtt-default-credentials-pointer`).
- Archive: the intercom's own configuration names a cloud broker with
  per-device token sign-in (`comelit-cloud-webrtc-video-research-no-oss-client`).
  Whether that cloud broker carries call events is unknown. The hub project's
  published default login belongs to a different product and must not be tried
  against it. The archive records the same decision.
- For completeness: the community project for the local intercom protocol only
  opens doors and has no ring detection, and this installation's indoor unit
  does not speak that protocol (Archive:
  `comelit-icona-bridge-local-protocol-lead`).

### 4. Can polling beat the 26-second record?

Verdict: one unexplored cheap candidate; everything else is either late or
harmful. Confidence: medium.

- **History polling (route A).** Works, about 30 s late, and polling faster than
  every 5 s gains nothing because the cloud writes the record only when the call
  ends. Each poll is one small read taking about 0.3 s (Archive:
  `comelit-ring-detection-via-messagecenter-call-events`,
  `comelit-ring-detection-measured-latency`; implementation in
  `../comelit/comelit/ring_poller.py`). It does not disturb calls. Only an
  always-on Mac can do it: iOS does not let a closed app poll on a schedule.
- **A second history type (route B).** The cloud's own error message lists
  `CALL_EVENT` as a valid type next to `CALL` (Archive:
  `comelit-ring-detection-via-messagecenter-call-events`). I found no record in
  the archive of anyone querying it. *Inference:* it may hold per-call events
  such as "call started", which could be written earlier. It may equally be
  empty. Cost: one read. See experiment 1.
- **Probing the door with a video offer (route H). Do not do this.** The door
  accepts one video session at a time and refuses others with an error for 10
  to 15 s afterwards (Archive, in this repository:
  `comelit-rtc-offer-500-means-door-busy`). A probe that is not refused starts
  a real camera session, so a polling loop would keep the door busy and could
  make the official app's answer to a real visitor fail. The same error also
  has a second, unrelated cause, so it is not a clean signal. And the official
  app's own offer is accepted while the door is ringing (Archive: the capture
  README), so it is not even established that a ringing door reports busy.
- **Other cheap reads.** About 25 guessed status paths all returned "not found"
  (Archive: `comelit-instant-ring-detection-requires-local-bus`). The device
  list is static description data with no state fields
  (`../comelit/docs/ring-capture-2026-08-27/discovery.json`).

### 5. The hardware route

Confidence: medium. The parts exist and are documented; fit to this
installation is unconfirmed.

What it needs:

- A listener wired in parallel with the indoor unit on the two bus terminals
  and powered from the bus. Two public designs exist: an ESPHome component with
  a small board the author also sells assembled, supporting Simplebus 1 and 2
  (https://github.com/mansellrace/comelit-esphome), and a separate bridge that
  publishes ring events over MQTT
  (https://github.com/Elektroarzt/simplebus2-mqtt-bridge). The protocol is
  documented at https://github.com/plusvic/simplebus2-intercom.
- A Simplebus installation. Neither project mentions Comelit's IP-based product
  line. **Unconfirmed for this home**: check the indoor unit's model label and
  terminals first (experiment 3).
- The apartment's bus address, so only this home's calls count.
- Caveats from the projects themselves: receive sensitivity has to suit the
  cable run, one project reported an audio buzz from Wi-Fi power saving (since
  fixed), and the MQTT bridge states it is use-at-your-own-risk. Neither
  page says anything about the intercom's warranty.

How the event reaches the Mac (Inference, from ESPHome's documentation):

- The board can serve a live event stream over plain HTTP on the home network
  (https://esphome.io/web-api/). The Mac app would hold that stream open and
  show the call panel when the "incoming call" sensor turns on. This needs no
  Home Assistant and no extra server.
- Alternatives: ESPHome's native protocol on its own port, with optional
  encryption (https://esphome.io/components/api/), or the MQTT bridge with a
  broker on the Mac.
- Cost in the Mac app: the local-network permission prompt, and a setting for
  the board's address.

How it reaches the iPhone:

- At home with the app open, the phone can use the same stream as the Mac.
- With the app closed or the phone away, a push is required (question 6). An
  always-on machine at home (the Mac, or a small computer) listens to the board
  and calls Apple's push service.
- Privacy cost: Apple learns that a notification was sent to this device at
  this time, which is true of every push. The relay stores the phone's push
  token and an Apple signing key. If the relay runs at home, no third party
  sees ring times. If the project hosted a shared relay for other users, the
  project would see every user's ring times and tokens, which is at odds with
  the app's privacy stance. Sending a contentless push and letting the app fill
  in the text keeps the payload empty either way.
- Existing push apps (for example Home Assistant's companion app, which the
  ESPHome project's blueprint uses) can notify the phone today with no work in
  GateOpener, but the notification belongs to that app, not ours.

### 6. What iOS requires to ring a closed app

Confidence: high on the platform rules (Apple documentation), medium on which
option App Review would accept for a doorbell.

| Option | What the user gets | App-side needs | Server-side needs |
|---|---|---|---|
| VoIP push with the system call screen | Full-screen incoming call, rings like a phone call, wakes a closed app | PushKit plus CallKit. Every VoIP push must be reported as a call | Apple push key or VoIP certificate; topic is the app identifier with `.voip`; set the push to expire immediately |
| Time-sensitive notification | Banner and sound that can break through Focus if the user allows it. Does not launch the app | Notification permission, time-sensitive capability | Apple push key; ordinary alert push at high priority |
| Critical alert | Sounds even when muted | Special entitlement Apple grants case by case | As above |
| Live Activity started by push | Lock Screen and Dynamic Island card with an "open" action; app is woken briefly | Live Activity support; iOS 17.2 or later for remote start | Apple push key (token sign-in), the device's start token, an alert in the payload; a per-hour budget applies |
| Local push on the home Wi-Fi | Call screen or notification with no Apple server involved, only on named Wi-Fi networks | Network extension; entitlement requested from Apple | A server on the home network holding a connection to the phone |

Sources:
https://developer.apple.com/documentation/pushkit/responding-to-voip-notifications-from-pushkit,
https://developer.apple.com/documentation/usernotifications/sending-notification-requests-to-apns,
https://developer.apple.com/documentation/usernotifications/unnotificationinterruptionlevel,
https://developer.apple.com/documentation/activitykit/starting-and-updating-live-activities-with-activitykit-push-notifications,
https://developer.apple.com/documentation/networkextension/local-push-connectivity.

Points that matter for the design:

- Apple states that an app that cannot support CallKit cannot use PushKit and
  should use ordinary notifications instead. A door call with two-way audio is
  a real call (the app already has Talk), so the call screen is defensible.
  *Inference:* a ring that only shows video with no audio would be a weaker
  case.
- Apple's guidance is to send one VoIP push and then talk to the app directly.
  A cancelled ring therefore needs the app to learn that the call ended, or the
  call screen needs a timeout of its own.
- Local push on the home Wi-Fi is the most private option, since the board or
  Mac talks straight to the phone. It only works on the home network and
  depends on Apple granting the entitlement, which is aimed at sites without
  internet access. *Inference:* approval for a home doorbell is uncertain.
- The Apple signing key can send pushes to every copy of the app. It can never
  ship inside the app or to other users' relays. This is the main obstacle to
  generalising route D (question 7).
- Recommended first step if hardware goes ahead: a time-sensitive notification
  with an "Open gate" action. It needs the least from Apple and from the
  server. Move to the call screen once the relay is proven.

### 7. What generalises to other users

Confidence: medium.

| Route | Other users? | Why |
|---|---|---|
| A, B (cloud history) | Yes | Uses only the user's own account. Mac only, since it needs an always-on poller. A is late; B is unproven |
| C (bus board to Mac) | Partly | Any Simplebus home where the user is willing to fit a board. A niche, but the app side is generic: "enter your board's address" |
| D (board plus relay to iPhone) | Hard | Each user needs a relay, and the relay needs the project's Apple key. Options: the project hosts a relay (cost, and it sees ring times), or users build the app under their own Apple account. Local push avoids the key but needs Apple's entitlement |
| E (Comelit programme) | Yes | The only route that would ring every user's iPhone with no hardware. Entirely in Comelit's hands. Their documentation describes a library in a restricted repository and credentials handed to Comelit support (Archive: `comelit-official-third-party-sdk-fcm-apns-path`). Whether its licence allows use in a public open-source app is unknown |
| F (router traffic) | No | Depends on the owner's router |
| G (Alexa) | Yes | Works for anyone with a supported indoor unit, but never reaches GateOpener |
| Local intercom protocol | Some other users | Higher-tier indoor units speak it, but the public implementation has no ring detection (https://github.com/nicolas-fricke/ha-component-comelit-intercom, as recorded in `comelit-icona-bridge-local-protocol-lead`). Would need new protocol research on hardware the owner does not have |

## Owner-run experiments, ranked by value

1. **Query the `CALL_EVENT` history type.** Highest value for lowest cost: one
   read-only request with the owner's own sign-in, the same request the Python
   poller makes with the event type changed. First run it cold to see whether
   it returns anything. If it does, have someone ring and repeat the read every
   two seconds for a minute, noting when the first new record appears relative
   to the press. A record within a few seconds makes route B a software ring
   for the Mac. Disturbs nothing.
2. **The passive capture in question 2.** One ring, listen only. Settles
   whether the Mac can see anything locally, and whether route F has a usable
   signature.
3. **Identify the hardware.** Read the model numbers on the indoor unit and the
   entrance panel and photograph the indoor unit's terminal block. This decides
   whether the bus-listener route applies at all, and resolves contradiction 1
   below. No network activity.
4. **Send the drafted enquiry to Comelit**
   (`../comelit/docs/comelit-support-enquiry.md`; the archive does not record
   whether it was sent). Ask additionally whether the library may be used in a
   freely distributed open-source app. Even a refusal closes route E.
5. **Only if 1 and 2 fail and 3 confirms Simplebus:** buy or build one listener
   board and confirm it sees the call message for this apartment.

Not recommended: any polling of the video-offer endpoint (question 4), and any
attempt to sign in to Comelit's cloud broker with another product's published
login.

## Contradictions and gaps in the archive

1. **Which device is on the network.** `comelit-icona-bridge-local-protocol-lead`
   says the single Comelit device on the home network is the indoor Wi-Fi
   monitor and explicitly corrects an earlier guess that it was the door
   station. The later `comelit-hub-mqtt-default-credentials-pointer` calls the
   same device the door station. The correction should win, but experiment 3
   settles it.
2. **Monitor tier.** `comelit-icona-bridge-local-protocol-lead` says the indoor
   unit is a lower-end model without the local protocol and names two model
   classes that do have it. `comelit-alexa-doorbell-notification-route` names
   one of those same classes as a requirement for Alexa and says the hardware
   "likely fits". Both cannot be fully right. The model label resolves it.
3. **"No cloud route" versus the third-party programme.**
   `comelit-instant-ring-detection-requires-local-bus` says the cloud cannot
   deliver an instant ring and the push is "not reproducible".
   `comelit-official-third-party-sdk-fcm-apns-path`, found the same day, says
   the push gap can be closed through Comelit support. They are compatible if
   the first is read as "not without Comelit's cooperation". This document
   reads it that way.
4. **Stale open lead.** `comelit-firebase-is-not-a-ring-channel-checked` says
   other history event types are "unexplored". That was superseded for `CALL`
   by `comelit-ring-detection-via-messagecenter-call-events`, but `CALL_EVENT`
   still appears to be untested.
5. **Bus type is assumed.** The local-bus memory treats the installation as
   Simplebus2. No memory or capture file records evidence for that.

## What could not be determined

- The exact models of the indoor unit and entrance panel, and therefore whether
  the bus is Simplebus.
- What the indoor unit sends to the cloud at ring time, and over which channel.
- Whether `CALL_EVENT` records exist and when they are written.
- Whether an unanswered ring that nobody picks up on any device produces its
  history record at the same 26 s mark. The archive reports a consistent 25 to
  30 s lag across 14 records but does not say which of them were unanswered.
- Whether the Comelit enquiry was sent, and Comelit's position on private or
  open-source integrations.
- Whether Apple would grant the local-push entitlement, or accept the call
  screen, for a doorbell app.

## Proposed follow-up beads (titles only; not created)

- **Owner check: query the CALL_EVENT history type during a ring.** One
  read-only request series; record first-appearance time relative to the press.
- **Owner check: passive capture of indoor-unit traffic during one ring.**
  Listen-only capture on the Mac, and at the router if it can mirror.
- **Owner check: record intercom model numbers and bus type.** Photo of labels
  and terminals; update the two conflicting memories.
- **Send the Comelit third-party enquiry and record the answer.** Add the
  open-source licence question.
- **Mac: late "missed ring" notice from the call history.** Port the Python
  poller's logic; clearly labelled as after-the-fact.
- **Spike: listener board on the bus, event stream to the Mac app.** Only after
  the bus type is confirmed.
- **Design: push relay for the iPhone ring.** Where the Apple key lives, what
  the relay stores, notification first and call screen second.
- **Decide: is a project-hosted relay acceptable under the privacy policy?**
  Needed before any ring feature is offered to other users.
