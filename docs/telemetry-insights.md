# Telemetry insights guide

How to answer the usage and reliability questions from the signals described in
[telemetry.md](telemetry.md). Read [Reading the data](#reading-the-data)
before drawing conclusions.

## Building an insight

In the TelemetryDeck dashboard an insight can count signals or users, be
restricted to one signal type, be filtered by parameter values (all filters
must match), be broken down by one parameter (a "TopN" query), and be grouped
by hour, day, week or month. See
[Insights](https://telemetrydeck.com/docs/articles/insights/) and
[Filters](https://telemetrydeck.com/docs/articles/set-up-filters-insights/).
Grouping by several dimensions needs a custom query of type
[groupBy](https://docs.telemetrydeck.com/tql/query-types/groupBy/).

These recipes have not been tried against live data.

Below, "A / B" means: build two single-number insights and divide them.

| Question | Signal and parameters | How to build it |
|---|---|---|
| Opens per user per day (distribution) | `GateOpener.gate.open`, `outcome` | Custom groupBy query: granularity `day`, dimension `clientUser`, count events, filter `outcome` = `success`. Export the table and make the histogram (users with 1, 2, 3... opens in a day) in a spreadsheet. |
| Share of users using video | `GateOpener.video.session`, `trigger` | Count users of this signal / count users of any signal, per month. On the Mac, add `trigger` = `manual` to count only deliberate viewing. |
| Share of users using calls | `GateOpener.call.session` | Count users of this signal / count users with `TelemetryDeck.Device.operatingSystem` = `iOS` (calls are iPhone only). |
| Share of opens per source | `GateOpener.gate.open`, `source` | Count signals, break down by `source`, donut chart. |
| Open failure rate by category | `GateOpener.gate.open`, `outcome`, `errorCategory` | Count signals broken down by `outcome`. Rate = `failure` / (`success` + `failure`); leave out `cancelled`. Second insight: filter `outcome` = `failure`, break down by `errorCategory`. |
| Video first-attempt failure rate | `GateOpener.video.session`, `attempt`, `end`, `firstFrame`, `errorCategory` | Filter `attempt` = `1`. Failure rate = (`end` = `failed`) / all. A wider measure, "never saw a picture", is (`firstFrame` = `none`) / all, which includes people who closed early. Break failures down by `errorCategory`. |
| Time to first frame by network | `GateOpener.video.session`, `firstFrame`, `network` | One insight per `network` value: filter on it and break down by `firstFrame` (or one groupBy over `network` and `firstFrame`). Show `none` separately. |
| Call audio success rate | `GateOpener.call.session`, `audioIn`, `audioOut` | (`audioIn` = `yes` and `audioOut` = `yes`) / all call sessions, leaving out those where either is `unknown`; track the `unknown` share too. Also look at each direction alone, broken down by `muted`, `micPermission` and `network`. |
| Active users per platform and version | any signal, `TelemetryDeck.Device.operatingSystem`, `TelemetryDeck.AppInfo.version` | Count users, break down by one of the two, granularity day, week or month; filter by operating system to see versions per platform. |

## Reading the data

General:

- A phone and a watch belonging to one person count as two users.
- A press from a widget or control is sent when the app next runs, so its time
  (and the hour and day parameters) is that of sending, not of pressing. At
  most 50 are held; older ones are dropped. Per-day counts are therefore
  approximate.
- The watch sends nothing until it has received the phone's settings; signals
  before that are dropped, not queued.
- Filter out test builds (test mode) and, if wanted, TestFlight builds
  (`TelemetryDeck.RunContext.isTestFlight`).

Gate opens:

- `attempts` = `0` means no request was sent (for example offline or signed
  out).
- The Mac Settings **Test** button counts as `macMenu`.
- The iPhone widget and the Control Center control are both `widget`.
- Siri (and Action button) opens on the watch record `watch`.
- `network` is `unknown` on the Mac and the watch.

Video and calls:

- `streamed`, and the 25-second threshold that turns a stall into `doorEnded`,
  run until the session is torn down, so they include the roughly 6 seconds it
  takes to detect a stall. About 19 seconds of real video can report
  `doorEnded`.
- A pinned call that renews sends one `call.session` per session, not one per
  call.
- A call with audio but no picture reports `connect` = `none` and `video` =
  `no`.
- `audioIn` or `audioOut` = `unknown` means no audio statistics sample arrived.
- Any microphone error reported by the page, including a busy or missing
  microphone, gives `errorCategory` = `permissionDenied`. Read it together with
  `micPermission`.
- `attempt` is one counter for the whole app process, so consecutive failures
  mix `manual` and `gateOpen` sessions.
- Mac limits: `network` is always `unknown`; `pair` is known only when no video
  arrived; negotiation failures report `other`; nothing is sent if the app
  quits during a session.
- On the Mac, `cooldownWait` records the wait before connecting when video is
  reopened shortly after a session ended (within 15 seconds); otherwise it is
  `none`.

Updates (Mac):

- `installed` is recorded at the first launch of a version different from the
  one launched before (including a downgrade or a manual install).
- Not detected: a first install; the first version that has this check (there
  is no earlier version on record); replacing the app with the same version
  number; an update that is never launched. A swap that fails after the app has
  quit is not reported as `installFailed`.
- While sharing is off, the new version is still remembered, so the install is
  never reported later.
