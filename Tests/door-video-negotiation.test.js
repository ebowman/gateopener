#!/usr/bin/env node
"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

class FakeClock {
  constructor() {
    this.now = 0;
    this.nextId = 1;
    this.timers = new Map();
  }

  setTimeout(callback, delay) {
    const id = this.nextId++;
    this.timers.set(id, { at: this.now + delay, callback });
    return id;
  }

  clearTimeout(id) {
    this.timers.delete(id);
  }

  advance(ms) {
    const target = this.now + ms;
    while (true) {
      const due = [...this.timers.entries()]
        .filter(([, timer]) => timer.at <= target)
        .sort((a, b) => a[1].at - b[1].at)[0];
      if (!due) break;
      this.now = due[1].at;
      this.timers.delete(due[0]);
      due[1].callback();
    }
    this.now = target;
  }
}

class FakePeerConnection {
  constructor() {
    this.iceGatheringState = FakePeerConnection.initialGatheringState;
    this.connectionState = "new";
    this.signalingState = "stable";
    this.localDescription = null;
    this.remoteDescription = null;
    this.listeners = new Map();
    // Records addTransceiver()/createDataChannel() calls IN ORDER, so tests
    // can assert m-line order (audio/video/datachannel) and the audio
    // transceiver's direction/track (bead gateopener-1pm.3: call mode vs.
    // view mode).
    this.transceivers = [];
    FakePeerConnection.instances.push(this);
  }

  addEventListener(name, callback) {
    if (!this.listeners.has(name)) this.listeners.set(name, new Set());
    this.listeners.get(name).add(callback);
  }

  removeEventListener(name, callback) {
    this.listeners.get(name)?.delete(callback);
  }

  dispatch(name) {
    for (const callback of [...(this.listeners.get(name) || [])]) callback();
    const propertyHandler = this["on" + name];
    if (propertyHandler) propertyHandler();
  }

  listenerCount() {
    return [...this.listeners.values()].reduce((sum, entries) => sum + entries.size, 0);
  }

  addTransceiver(trackOrKind, init) {
    const isTrack = trackOrKind && typeof trackOrKind === "object";
    this.transceivers.push({
      kind: isTrack ? trackOrKind.kind : trackOrKind,
      direction: init && init.direction,
      track: isTrack ? trackOrKind : null,
    });
  }
  createDataChannel(label) {
    this.transceivers.push({ kind: "datachannel", label });
  }
  async createOffer() { return { type: "offer", sdp: "initial" }; }
  async setLocalDescription() {
    this.localDescription = { type: "offer", sdp: FakePeerConnection.initialSdp };
  }
  async setRemoteDescription(desc) {
    this.remoteDescription = desc;
  }
  close() {
    this.connectionState = "closed";
    this.signalingState = "closed";
    this.dispatch("connectionstatechange");
    this.dispatch("signalingstatechange");
  }
}
FakePeerConnection.instances = [];
FakePeerConnection.initialGatheringState = "gathering";
FakePeerConnection.initialSdp = "v=0\r\na=candidate:host 1 udp 1 192.0.2.1 40000 typ host\r\n";

function makeElement() {
  return {
    addEventListener() {},
    getContext() { return {}; },
    play() { return Promise.resolve(); },
    paused: true,
    readyState: 0,
    srcObject: null,
    videoWidth: 0,
    videoHeight: 0,
  };
}

// Fake mic track/stream for call-mode tests (bead gateopener-1pm.3).
// track.stop()/track.enabled are recorded so a future test could assert on
// them; only `kind`/`label` are read by door-video.html itself today.
function makeFakeMicTrack(label = "Fake Mic") {
  return {
    kind: "audio",
    label,
    enabled: true,
    muted: false,
    readyState: "live",
    stopped: false,
    stop() { this.stopped = true; },
  };
}

function makeFakeMicStream(track) {
  return {
    getAudioTracks: () => [track],
    getTracks: () => [track],
  };
}

// `options.getUserMedia`, when provided, replaces the default
// navigator.mediaDevices.getUserMedia fake entirely (e.g. to simulate a
// rejection). Default: resolves with a stream wrapping `options.micTrack`
// (or a fresh fake track).
function loadPage(options = {}) {
  const clock = new FakeClock();
  FakePeerConnection.instances = [];
  FakePeerConnection.initialGatheringState = "gathering";
  FakePeerConnection.initialSdp = "v=0\r\na=candidate:host 1 udp 1 192.0.2.1 40000 typ host\r\n";
  const htmlPath = path.join(__dirname, "..", "Resources", "door-video.html");
  const html = fs.readFileSync(htmlPath, "utf8");
  const script = html.match(/<script>([\s\S]*)<\/script>/)[1];
  const elements = { v: makeElement(), c: makeElement(), a: makeElement() };
  class FakeDate extends Date {
    constructor(...args) {
      super(...(args.length ? args : [clock.now]));
    }
    static now() { return clock.now; }
  }
  const micTrack = options.micTrack || makeFakeMicTrack();
  const getUserMedia = options.getUserMedia || (async () => makeFakeMicStream(micTrack));
  const context = {
    console: { log() {} },
    Date: FakeDate,
    document: { getElementById: (id) => elements[id] },
    MediaStream: class {},
    RTCPeerConnection: FakePeerConnection,
    navigator: { mediaDevices: { getUserMedia: (constraints) => getUserMedia(constraints) } },
    setTimeout: clock.setTimeout.bind(clock),
    clearTimeout: clock.clearTimeout.bind(clock),
    setInterval: () => 1,
    clearInterval() {},
  };
  context.window = context;
  vm.createContext(context);
  vm.runInContext(script, context, { filename: "Resources/door-video.html" });
  return { context, clock, micTrack };
}

async function beginNegotiation(context) {
  const result = context.startNegotiation();
  for (let i = 0; i < 5; i++) await Promise.resolve();
  return { result, pc: FakePeerConnection.instances[0] };
}

function setSdp(pc, candidateLines) {
  pc.localDescription.sdp = "v=0\r\n" + candidateLines.join("\r\n") + "\r\n";
}

function validCandidate(type = "srflx", address = "203.0.113.1") {
  return `a=candidate:qualified 1 udp 2122260223 ${address} 40000 typ ${type}`;
}

async function expectRejectsWithCode(promise, code) {
  try {
    await promise;
    assert.fail("expected negotiation to reject");
  } catch (error) {
    assert.equal(error.code, code);
  }
}

async function lateCompletionAfterEightSecondsUsesFinalSdp() {
  const { context, clock } = loadPage();
  const { result, pc } = await beginNegotiation(context);
  clock.advance(10500);
  assert.equal(context.__state.offerReady, false);
  pc.localDescription.sdp += validCandidate() + "\r\n";
  pc.iceGatheringState = "complete";
  pc.dispatch("icegatheringstatechange");

  const sdp = await result;
  assert.match(sdp, /typ srflx/);
  assert.equal(context.__state.offerReady, true);
  assert.equal(pc.listenerCount(), 0);
  assert.equal(clock.timers.size, 0);
}

async function quickCompletionIsUnchanged() {
  const { context } = loadPage();
  FakePeerConnection.initialGatheringState = "complete";
  const result = context.startNegotiation();
  for (let i = 0; i < 5; i++) await Promise.resolve();
  const pc = FakePeerConnection.instances[0];
  const sdp = await result;
  assert.equal(sdp, pc.localDescription.sdp);
  assert.equal(context.__state.offerReady, true);
  assert.equal(pc.listenerCount(), 0);
}

async function stuckGatheringWithEarlySrflxPublishesOneDeadlineSnapshot() {
  const { context, clock } = loadPage();
  const { result, pc } = await beginNegotiation(context);
  clock.advance(1100);
  setSdp(pc, [
    "a=candidate:host 1 udp 1 192.0.2.1 40000 typ host",
    validCandidate(),
  ]);
  const expectedSnapshot = pc.localDescription.sdp;
  assert.equal(context.__state.offerReady, false);
  clock.advance(13899);
  assert.equal(context.__state.offerReady, false);
  clock.advance(1);
  const sdp = await result;
  assert.equal(sdp, expectedSnapshot);
  assert.equal(context.__state.offerSdp, expectedSnapshot);
  assert.equal(context.__state.offerReady, true);
  pc.localDescription.sdp += validCandidate("relay", "198.51.100.2") + "\r\n";
  pc.iceGatheringState = "complete";
  pc.dispatch("icegatheringstatechange");
  assert.equal(context.__state.offerSdp, expectedSnapshot);
  assert.ok(context.__diag.some((line) =>
    line.includes("ICE snapshot published: deadline with gathered candidate")
  ));
  assert.equal(pc.listenerCount(), 0);
  assert.equal(clock.timers.size, 0);
}

async function stuckGatheringWithRelayPublishesAtDeadline() {
  const { context, clock } = loadPage();
  const { result, pc } = await beginNegotiation(context);
  setSdp(pc, [validCandidate("relay", "198.51.100.2")]);
  clock.advance(15000);
  assert.equal(await result, pc.localDescription.sdp);
}

async function validIPv6SrflxPublishesAtDeadline() {
  const { context, clock } = loadPage();
  const { result, pc } = await beginNegotiation(context);
  setSdp(pc, [validCandidate("srflx", "64:ff9b::cb00:7101")]);
  clock.advance(15000);
  assert.equal(await result, pc.localDescription.sdp);
}

async function validCandidateExtensionsAndMappedIPv6PublishAtDeadline() {
  for (const candidate of [
    validCandidate() +
      " raddr 192.0.2.1 rport 3478 generation 0 network-cost 999 ufrag abc",
    validCandidate("srflx", "::ffff:203.0.113.1") +
      " raddr :: rport 0 generation 0 network-cost 999 ufrag abc",
  ]) {
    const { context, clock } = loadPage();
    const { result, pc } = await beginNegotiation(context);
    setSdp(pc, [candidate]);
    clock.advance(15000);
    assert.equal(await result, pc.localDescription.sdp);
  }
}

async function timeoutCaseRejects(candidateLines) {
  const { context, clock } = loadPage();
  const { result, pc } = await beginNegotiation(context);
  if (candidateLines !== null) setSdp(pc, candidateLines);
  if (candidateLines === null) pc.localDescription = null;
  clock.advance(15000);
  await expectRejectsWithCode(result, "ice-gathering-timeout");
  assert.equal(context.__state.offerReady, false);
  assert.equal(context.__state.offerSdp, null);
  assert.equal(pc.listenerCount(), 0);
  assert.equal(clock.timers.size, 0);
}

async function candidateEventWithoutActualSdpRejects() {
  const { context, clock } = loadPage();
  const { result, pc } = await beginNegotiation(context);
  pc.onicecandidate({
    candidate: { candidate: validCandidate().substring(2) },
  });
  clock.advance(15000);
  await expectRejectsWithCode(result, "ice-gathering-timeout");
  assert.equal(context.__state.offerReady, false);
}

async function malformedHostOnlyAndMissingSdpReject() {
  await timeoutCaseRejects([
    "a=candidate:host 1 udp 1 192.0.2.1 40000 typ host",
  ]);
  await timeoutCaseRejects([
    "a=candidate:bad typ srflx",
    "a=x:typ srflx",
    "a=candidate:bad 1 tcp 1 203.0.113.1 40000 typ relay",
    "a=candidate:bad 0 udp 1 203.0.113.1 40000 typ srflx",
    "a=candidate:bad 1 udp 1 not-an-ip 40000 typ srflx",
  ]);
  await timeoutCaseRejects([
    "a=candidate:bad 1e0 udp 1 203.0.113.1 40000 typ srflx",
    "a=candidate:bad 1 udp 1e0 203.0.113.1 40000 typ srflx",
    "a=candidate:bad 1 udp 1 203.0.113.1 4e4 typ srflx",
    "a=candidate:bad 1 udp 1 203.0.113.1:: 40000 typ srflx",
    "a=candidate:bad 1 udp 1 203.0.113.1 40000 typ srflx raddr invalid",
    "a=candidate:bad 1 udp 1 203.0.113.1 40000 typ srflx rport 1e0",
    "a=candidate:bad 1 udp 1 203.0.113.1 40000 typ srflx rport 65536",
    "a=candidate:bad 1 udp 1 203.0.113.1 40000 typ srflx generation",
  ]);
  await timeoutCaseRejects([]);
  await timeoutCaseRejects(null);
}

async function closeDuringGatheringRejectsAndCleansUp() {
  const { context, clock } = loadPage();
  const { result, pc } = await beginNegotiation(context);
  context.closeSession();
  await expectRejectsWithCode(result, "ice-gathering-closed");
  assert.equal(context.__state.offerReady, false);
  assert.ok(context.__diag.some((line) => line.includes("negotiation failed: ice-gathering-closed")));
  assert.equal(pc.listenerCount(), 0);
  assert.equal(clock.timers.size, 0);
}

async function closeAfterGatheringBeforePublicationRejectsWithDiagnostic() {
  const { context } = loadPage();
  const { result, pc } = await beginNegotiation(context);
  pc.iceGatheringState = "complete";
  pc.dispatch("icegatheringstatechange");
  pc.close();

  await expectRejectsWithCode(result, "ice-gathering-closed");
  assert.equal(context.__state.offerReady, false);
  assert.equal(context.__state.offerSdp, null);
  assert.ok(context.__diag.some((line) => line.includes("negotiation failed: ice-gathering-closed")));
}

async function replacementAfterGatheringBeforePublicationRejectsWithDiagnostic() {
  const { context } = loadPage();
  const { result, pc } = await beginNegotiation(context);
  pc.iceGatheringState = "complete";
  pc.dispatch("icegatheringstatechange");
  context.__state.pc = new FakePeerConnection();

  await expectRejectsWithCode(result, "ice-gathering-closed");
  assert.equal(context.__state.offerReady, false);
  assert.equal(context.__state.offerSdp, null);
  assert.ok(context.__diag.some((line) => line.includes("negotiation failed: ice-gathering-closed")));
}

async function finalPublicationLosesQualifyingCandidateRejects() {
  const { context, clock } = loadPage();
  const { result, pc } = await beginNegotiation(context);
  setSdp(pc, [validCandidate()]);
  clock.advance(15000);
  setSdp(pc, ["a=candidate:host 1 udp 1 192.0.2.1 40000 typ host"]);

  await expectRejectsWithCode(result, "ice-gathering-timeout");
  assert.equal(context.__state.offerReady, false);
  assert.equal(context.__state.offerSdp, null);
}

async function closeAfterDeadlineFallbackBeforePublicationRejects() {
  const { context, clock } = loadPage();
  const { result, pc } = await beginNegotiation(context);
  setSdp(pc, [validCandidate()]);
  clock.advance(15000);
  pc.close();

  await expectRejectsWithCode(result, "ice-gathering-closed");
  assert.equal(context.__state.offerReady, false);
  assert.ok(context.__diag.some((line) =>
    line.includes("negotiation failed: ice-gathering-closed")
  ));
}

async function replacementAfterDeadlineFallbackBeforePublicationRejects() {
  const { context, clock } = loadPage();
  const { result } = await beginNegotiation(context);
  const pc = FakePeerConnection.instances[0];
  setSdp(pc, [validCandidate()]);
  clock.advance(15000);
  context.__state.pc = new FakePeerConnection();

  await expectRejectsWithCode(result, "ice-gathering-closed");
  assert.equal(context.__state.offerReady, false);
  assert.ok(context.__diag.some((line) =>
    line.includes("negotiation failed: ice-gathering-closed")
  ));
}

async function lateCompletionAfterTimeoutCannotPublishOffer() {
  const { context, clock } = loadPage();
  const { result, pc } = await beginNegotiation(context);
  clock.advance(15000);
  await expectRejectsWithCode(result, "ice-gathering-timeout");
  pc.localDescription.sdp += validCandidate() + "\r\n";
  pc.iceGatheringState = "complete";
  pc.dispatch("icegatheringstatechange");
  await Promise.resolve();
  assert.equal(context.__state.offerReady, false);
  assert.equal(context.__state.offerSdp, null);
}

// gateopener-4r7: rule table for the pure iceWaitDecision() function
// exposed by door-video.html. These do not touch FakePeerConnection/clock
// at all -- iceWaitDecision takes only plain booleans/numbers.
function iceWaitDecisionRuleTable(context) {
  const decide = context.iceWaitDecision;
  assert.equal(typeof decide, "function", "iceWaitDecision must be exposed on window for direct testing");

  // Quiet period fires the instant msSinceLastCandidate reaches quietMs
  // (600ms default), given both a host and a srflx/relay candidate.
  assert.equal(decide({
    hasHost: true, hasSrflxOrRelay: true,
    msSinceLastCandidate: 600, msSinceStart: 700, gatheringComplete: false,
  }), "quiet-period");

  // NOT before 600ms -- falls through to "wait".
  assert.equal(decide({
    hasHost: true, hasSrflxOrRelay: true,
    msSinceLastCandidate: 599, msSinceStart: 599, gatheringComplete: false,
  }), "wait");

  // "complete" wins regardless of every other input, including inputs that
  // would otherwise fail every other rule.
  assert.equal(decide({
    hasHost: false, hasSrflxOrRelay: false,
    msSinceLastCandidate: 0, msSinceStart: 0, gatheringComplete: true,
  }), "complete");
  assert.equal(decide({
    hasHost: true, hasSrflxOrRelay: true,
    msSinceLastCandidate: 50, msSinceStart: 50, gatheringComplete: true,
  }), "complete");

  // max-wait fires at exactly maxWaitMs (4000ms default) since start even
  // though msSinceLastCandidate keeps resetting below the 600ms quiet
  // threshold -- simulating a candidate trickling in every 500ms forever.
  assert.equal(decide({
    hasHost: true, hasSrflxOrRelay: true,
    msSinceLastCandidate: 500, msSinceStart: 4000, gatheringComplete: false,
  }), "max-wait-with-candidate");
  // MUTATION CHECK: if the max-wait branch's hasQualifyingPair check were
  // dropped (gating only on msSinceStart), this next case -- max-wait's
  // time threshold met but no srflx/relay yet -- would wrongly return
  // "max-wait-with-candidate" instead of "wait".
  assert.equal(decide({
    hasHost: true, hasSrflxOrRelay: false,
    msSinceLastCandidate: 500, msSinceStart: 4000, gatheringComplete: false,
  }), "wait");

  // No srflx/relay candidate at all: never quiet-period, never max-wait --
  // stays "wait" right up to the old 15s hard deadline, where it hands off
  // to the existing sdpHasQualifyingDeadlineCandidate check (unchanged,
  // gateopener-ndn) by returning "deadline-with-gathered-candidate" as a
  // SIGNAL ONLY (it does not itself guarantee the SDP actually qualifies).
  assert.equal(decide({
    hasHost: true, hasSrflxOrRelay: false,
    msSinceLastCandidate: 14999, msSinceStart: 14999, gatheringComplete: false,
  }), "wait");
  assert.equal(decide({
    hasHost: true, hasSrflxOrRelay: false,
    msSinceLastCandidate: 15000, msSinceStart: 15000, gatheringComplete: false,
  }), "deadline-with-gathered-candidate");

  // host-only (no srflx/relay ever) must never trigger quiet-period or
  // max-wait, even once BOTH of their time thresholds are comfortably
  // exceeded.
  // MUTATION CHECK: dropping the hasSrflxOrRelay requirement from the
  // quiet-period/max-wait conditions (leaving only hasHost) would make this
  // assertion fail, returning "quiet-period" instead of "wait".
  assert.equal(decide({
    hasHost: true, hasSrflxOrRelay: false,
    msSinceLastCandidate: 10000, msSinceStart: 10000, gatheringComplete: false,
  }), "wait");

  // srflx-only (no host candidate) must likewise never trigger quiet-period
  // or max-wait.
  // MUTATION CHECK: dropping the hasHost requirement from the
  // quiet-period/max-wait conditions (leaving only hasSrflxOrRelay) would
  // make this assertion fail, returning "quiet-period" instead of "wait".
  assert.equal(decide({
    hasHost: false, hasSrflxOrRelay: true,
    msSinceLastCandidate: 10000, msSinceStart: 10000, gatheringComplete: false,
  }), "wait");

  // Custom thresholds are honored, not hardcoded, and quiet-period still
  // takes priority over max-wait-with-candidate when both conditions hold.
  assert.equal(decide({
    hasHost: true, hasSrflxOrRelay: true,
    msSinceLastCandidate: 50, msSinceStart: 100, gatheringComplete: false,
    quietMs: 25, maxWaitMs: 90, hardDeadlineMs: 200,
  }), "quiet-period");
  assert.equal(decide({
    hasHost: true, hasSrflxOrRelay: true,
    msSinceLastCandidate: 10, msSinceStart: 90, gatheringComplete: false,
    quietMs: 25, maxWaitMs: 90, hardDeadlineMs: 200,
  }), "max-wait-with-candidate");
}

// Integration test: the quiet-period rule actually resolves
// waitForBoundedIceSnapshot() early (well before the 15s deadline) once a
// host and a srflx candidate have both arrived via pc.onicecandidate and
// ICE_QUIET_PERIOD_MS (600ms) has passed with no new candidate.
async function quietPeriodPublishesEarlyViaOnicecandidateEvents() {
  const { context, clock } = loadPage();
  const { result, pc } = await beginNegotiation(context);
  pc.onicecandidate({ candidate: { candidate: "candidate:1 1 udp 2122260223 192.0.2.5 40001 typ host" } });
  pc.onicecandidate({ candidate: { candidate: validCandidate().substring(2) } });

  clock.advance(599);
  assert.equal(context.__state.offerReady, false);
  clock.advance(1); // total 600ms since the last (and only) candidate event
  const sdp = await result;

  assert.equal(sdp, pc.localDescription.sdp);
  assert.equal(context.__state.offerReady, true);
  assert.ok(context.__diag.some((line) =>
    line.includes("ICE wait result: quiet-period after 2 candidates (600ms)")
  ));
  assert.ok(context.__diag.some((line) => line.includes("ICE snapshot published: quiet period")));
  assert.equal(pc.listenerCount(), 0);
  assert.equal(clock.timers.size, 0);
}

// Integration test: max-wait-with-candidate fires at the 4000ms cap even
// though a new qualifying candidate keeps arriving every 500ms (< the
// 600ms quiet period), which would otherwise keep resetting
// msSinceLastCandidate and never let the quiet-period rule fire.
async function maxWaitFiresAtCapDespiteTrickle() {
  const { context, clock } = loadPage();
  const { result, pc } = await beginNegotiation(context);
  pc.onicecandidate({ candidate: { candidate: "candidate:1 1 udp 2122260223 192.0.2.5 40001 typ host" } });
  pc.onicecandidate({ candidate: { candidate: validCandidate().substring(2) } });

  for (let elapsed = 500; elapsed < 4000; elapsed += 500) {
    clock.advance(500);
    pc.onicecandidate({
      candidate: { candidate: validCandidate("relay", "198.51.100." + (elapsed / 500)).substring(2) },
    });
  }
  assert.equal(context.__state.offerReady, false);
  clock.advance(500); // total 4000ms since start
  const sdp = await result;

  assert.equal(sdp, pc.localDescription.sdp);
  assert.equal(context.__state.offerReady, true);
  assert.ok(context.__diag.some((line) =>
    line.includes("ICE wait result: max-wait-with-candidate after 9 candidates (4000ms)")
  ));
  assert.ok(context.__diag.some((line) => line.includes("ICE snapshot published: max wait with candidate")));
  assert.equal(pc.listenerCount(), 0);
  assert.equal(clock.timers.size, 0);
}

// bead gateopener-1pm.3: call mode builds audio(sendrecv, with mic
// track)/video(recvonly)/datachannel, in that order -- the m-line ORDER
// never changes, only the audio transceiver's direction/track.
async function callModeTransceiverOrderIsAudioSendrecvVideoRecvonlyDatachannel() {
  const { context, micTrack } = loadPage();
  FakePeerConnection.initialGatheringState = "complete";
  context.__CALL_MODE__ = true;
  const result = context.startNegotiation();
  for (let i = 0; i < 5; i++) await Promise.resolve();
  const pc = FakePeerConnection.instances[0];
  const sdp = await result;

  assert.equal(sdp, pc.localDescription.sdp);
  assert.equal(context.__state.offerReady, true);
  assert.equal(pc.transceivers.length, 3);
  assert.equal(pc.transceivers[0].kind, "audio");
  assert.equal(pc.transceivers[0].direction, "sendrecv");
  assert.equal(pc.transceivers[0].track, micTrack);
  assert.equal(pc.transceivers[1].kind, "video");
  assert.equal(pc.transceivers[1].direction, "recvonly");
  assert.equal(pc.transceivers[2].kind, "datachannel");
  assert.ok(context.__diag.some((line) => line.includes("mic: label=Fake Mic")));
}

// bead gateopener-1pm.3: view mode (the default -- __CALL_MODE__ left unset,
// matching production) must be byte-for-byte unchanged: audio(recvonly, no
// track)/video(recvonly)/datachannel.
// MUTATION CHECK: swapping the addTransceiver('audio', ...)/addTransceiver
// ('video', ...) call order in door-video.html would make transceivers[0]
// report kind "video" here and fail this assertion.
async function viewModeTransceiverOrderUnchangedAudioRecvonlyVideoRecvonlyDatachannel() {
  const { context } = loadPage();
  FakePeerConnection.initialGatheringState = "complete";
  const result = context.startNegotiation();
  for (let i = 0; i < 5; i++) await Promise.resolve();
  const pc = FakePeerConnection.instances[0];
  await result;

  assert.equal(pc.transceivers.length, 3);
  assert.equal(pc.transceivers[0].kind, "audio");
  assert.equal(pc.transceivers[0].direction, "recvonly");
  assert.equal(pc.transceivers[0].track, null);
  assert.equal(pc.transceivers[1].kind, "video");
  assert.equal(pc.transceivers[1].direction, "recvonly");
  assert.equal(pc.transceivers[2].kind, "datachannel");
}

// bead gateopener-1pm.3: a getUserMedia rejection must reject
// startNegotiation() with an error whose message starts with "mic:" (so
// Swift, bead 1pm.4, can map it), diag the failure, and produce NO
// RTCPeerConnection/offer at all.
async function micRejectionFailsBeforeOfferWithMicPrefixedError() {
  const { context } = loadPage({
    getUserMedia: async () => {
      const error = new Error("The request is not allowed");
      error.name = "NotAllowedError";
      throw error;
    },
  });
  context.__CALL_MODE__ = true;
  const result = context.startNegotiation();
  for (let i = 0; i < 5; i++) await Promise.resolve();

  assert.equal(FakePeerConnection.instances.length, 0, "no RTCPeerConnection should be created on mic failure");
  try {
    await result;
    assert.fail("expected startNegotiation to reject");
  } catch (error) {
    assert.ok(
      error.message.startsWith("mic:"),
      "error message must start with 'mic:'; got: " + error.message
    );
  }
  assert.equal(context.__state.offerReady, false);
  assert.equal(context.__state.offerSdp, null);
  assert.ok(context.__diag.some((line) => line.includes("mic: error:NotAllowedError")));
}

// bead gateopener-1pm.3: the answer-audio diagnostic parser, exercised
// against the m=audio block copied verbatim from
// ../comelit/docs/viewdoor-capture-2026-09-27/official-1-answer.sdp (the
// official app's on-demand answer -- door answers sendrecv PCMA/8000).
const OFFICIAL_ANSWER_AUDIO_MSECTION = [
  "m=audio 51735 UDP/TLS/RTP/SAVPF 8",
  "c=IN IP4 95.179.217.134",
  "a=sendrecv",
  "a=mid:0",
  "a=extmap:1 urn:ietf:params:rtp-hdrext:ssrc-audio-level",
  "a=extmap:2 http://www.webrtc.org/experiments/rtp-hdrext/abs-send-time",
  "a=extmap:3 http://www.ietf.org/id/draft-holmer-rmcat-transport-wide-cc-extensions-01",
  "a=extmap:4 urn:ietf:params:rtp-hdrext:sdes:mid",
  "a=rtcp-mux",
  "a=rtpmap:8 PCMA/8000",
  "a=candidate:Sc0a80183 1 UDP 1694498815 194.125.119.226 33310 typ srflx raddr 192.168.1.131 rport 33310",
  "a=ice-ufrag:5de10233",
  "a=ice-pwd:3a51216e4dbeb075750de716",
  "a=fingerprint:sha-256 D7:03:55:98:0C:26:0A:46:4D:2B:04:E3:48:99:FC:0E:B4:07:18:AA:5D:8B:C6:18:EE:72:99:2B:D6:CD:F2:CD",
  "a=setup:active",
  "a=ssrc:530695621 cname:user361341566@host-516328566",
].join("\r\n");

async function answerAudioDiagParsesSendrecvPcmaFromCaptureSample() {
  const { context } = loadPage();
  FakePeerConnection.initialGatheringState = "complete";
  context.__CALL_MODE__ = true;
  const result = context.startNegotiation();
  for (let i = 0; i < 5; i++) await Promise.resolve();
  await result;

  const answerSdp = "v=0\r\na=group:BUNDLE 0\r\n" + OFFICIAL_ANSWER_AUDIO_MSECTION + "\r\n";
  await context.applyAnswer(answerSdp);

  assert.ok(context.__diag.some((line) => line.includes("answer audio: sendrecv PCMA")));
}

const HOST_LINE = "candidate:1 1 udp 2122260223 192.0.2.5 40001 typ host";

async function hostOnlyFor3sRejectsIceNoReflexive() {
  const { context, clock } = loadPage();
  const { result, pc } = await beginNegotiation(context);
  const settled = result.then(() => null, (e) => e);
  pc.onicecandidate({ candidate: { candidate: HOST_LINE } });
  clock.advance(2900);
  assert.equal(context.__diag.some((l) => l.includes("stun blocked")), false);
  clock.advance(100);
  const error = await settled;
  assert.ok(error, "expected rejection at 3s");
  assert.equal(error.code, "ice-no-reflexive");
  assert.equal(error.name, "DoorVideoNegotiationError");
  assert.ok(context.__diag.some((l) => l.includes("stun blocked: no reflexive candidate after 3s")));
  assert.equal(context.__state.offerReady, false);
  assert.equal(pc.listenerCount(), 0);
  assert.equal(clock.timers.size, 0);
}

async function srflxAtOneSecondDoesNotRejectAndPublishesNormally() {
  const { context, clock } = loadPage();
  const { result, pc } = await beginNegotiation(context);
  pc.onicecandidate({ candidate: { candidate: HOST_LINE } });
  clock.advance(1000);
  pc.onicecandidate({ candidate: { candidate: validCandidate().substring(2) } });
  clock.advance(600); // quiet period
  const sdp = await result;
  assert.equal(sdp, pc.localDescription.sdp);
  assert.equal(context.__state.offerReady, true);
  assert.equal(context.__diag.some((l) => l.includes("stun blocked")), false);
  assert.equal(clock.timers.size, 0);
}

async function zeroCandidatesAt3sDoesNotRejectEarly() {
  const { context, clock } = loadPage();
  const { result, pc } = await beginNegotiation(context);
  const settled = result.then(() => "resolved", (e) => e);
  clock.advance(5000);
  await Promise.resolve();
  assert.equal(context.__diag.some((l) => l.includes("stun blocked")), false);
  clock.advance(10000); // existing 15s deadline path
  const outcome = await settled;
  assert.equal(outcome.code, "ice-gathering-timeout");
}

// gateopener-re9: relay-only answer filter. Documentation addresses only.
const SRFLX_LINE_1 = "a=candidate:S1 1 UDP 1694498815 198.51.100.10 33310 typ srflx raddr 192.0.2.10 rport 33310";
const SRFLX_LINE_2 = "a=candidate:S2 1 UDP 1694498559 198.51.100.11 33311 typ srflx raddr 192.0.2.10 rport 33311";
const DOOR_HOST_LINE = "a=candidate:H1 1 UDP 2130706431 192.0.2.10 33310 typ host";
const RELAY_LINE = "a=candidate:R1 1 UDP 16777215 198.51.100.20 51735 typ relay raddr 198.51.100.10 rport 33310";

function makeAnswer(lines, eol = "\r\n") {
  return lines.join(eol) + eol;
}

const ANSWER_HEAD = ["v=0", "a=group:BUNDLE 0 1", "m=audio 51735 UDP/TLS/RTP/SAVPF 8", "a=mid:0"];
const ANSWER_TAIL = ["a=end-of-candidates", "a=setup:active"];

// Cross-realm objects from the vm context fail deepStrictEqual on prototype.
function runFilter(sdp) {
  return JSON.parse(JSON.stringify(loadPage().context.filterAnswerToRelayOnly(sdp)));
}

const NOTHING_REMOVED = { host: 0, srflx: 0, prflx: 0, other: 0 };

function assertUnmodified(sdp, reason, malformed = 0) {
  assert.deepEqual(runFilter(sdp), { sdp, removed: NOTHING_REMOVED, kept: 0, malformed, applied: false, reason });
}

function relayOnlyFilterKeepsOnlyRelayAndPreservesOtherLines() {
  const answer = makeAnswer([...ANSWER_HEAD, SRFLX_LINE_1, DOOR_HOST_LINE, RELAY_LINE, SRFLX_LINE_2, ...ANSWER_TAIL]);
  assert.deepEqual(runFilter(answer), {
    sdp: makeAnswer([...ANSWER_HEAD, RELAY_LINE, ...ANSWER_TAIL]),
    removed: { host: 1, srflx: 2, prflx: 0, other: 0 },
    kept: 1,
    malformed: 0,
    applied: true,
    reason: "",
  });
}

function relayOnlyFilterLeavesAnswerWithoutRelayOrCandidatesUnmodified() {
  assertUnmodified(makeAnswer([...ANSWER_HEAD, SRFLX_LINE_1, DOOR_HOST_LINE, ...ANSWER_TAIL]), "no relay candidate");
  assertUnmodified(makeAnswer([...ANSWER_HEAD, ...ANSWER_TAIL]), "no candidate lines");
}

function relayOnlyFilterDecidesByTypeNotFamilyOrTransport() {
  const ipv6Host = "a=candidate:H6 1 UDP 2130706431 2001:db8::10 33310 typ host";
  const tcpHost = "a=candidate:T1 1 TCP 1015021823 192.0.2.10 9 typ host tcptype active";
  const prflx = "a=candidate:P1 1 udp 1 192.0.2.11 40000 typ prflx";
  const unknown = "a=candidate:U1 1 udp 1 192.0.2.12 40000 typ bogus";
  const tcpRelay = "a=candidate:T2 1 tcp 1 198.51.100.20 443 typ relay tcptype passive";
  const result = runFilter(makeAnswer([ipv6Host, tcpHost, prflx, unknown, RELAY_LINE, tcpRelay]));
  assert.equal(result.sdp, makeAnswer([RELAY_LINE, tcpRelay]));
  assert.deepEqual(result.removed, { host: 2, srflx: 0, prflx: 1, other: 1 });
  assert.equal(result.kept, 2);
}

function relayOnlyFilterPreservesLineEndings() {
  for (const eol of ["\r\n", "\n"]) {
    const result = runFilter(makeAnswer([...ANSWER_HEAD, DOOR_HOST_LINE, RELAY_LINE, ...ANSWER_TAIL], eol));
    assert.equal(result.sdp, makeAnswer([...ANSWER_HEAD, RELAY_LINE, ...ANSWER_TAIL], eol));
  }
}

function relayOnlyFilterLeavesMalformedLinesAndDoesNotCountThemAsRelay() {
  const malformedLines = [
    "a=candidate:bad typ relay",
    "a=candidate:1 1 udp 1 192.0.2.10 typ relay raddr 198.51.100.10 rport 33310",
    "a=candidate:1 1 udp 1 not-an-ip 99999 typ relay",
    "a=candidate:1 1 udp 1 not-an-ip 40000 typ relay",
    "a=candidate:1 1 udp 1 192.0.2.10 99999 typ relay",
    "a=candidate:1 1 udp 1 192.0.2.10 0 typ relay",
    "a=candidate:1 1 sctp 1 192.0.2.10 40000 typ relay",
    "a=candidate:bad 1 udp 1 192.0.2.10 40000 relay",
    "a=candidate:bad 1 udp 1 192.0.2.10 40000 typ",
  ];
  for (const bad of malformedLines) {
    assertUnmodified(
      makeAnswer([...ANSWER_HEAD, bad, DOOR_HOST_LINE, SRFLX_LINE_1, ...ANSWER_TAIL]), "no relay candidate", 1
    );
  }
  const result = runFilter(makeAnswer([...malformedLines, DOOR_HOST_LINE, RELAY_LINE, SRFLX_LINE_1]));
  assert.equal(result.sdp, makeAnswer([...malformedLines, RELAY_LINE]));
  assert.deepEqual(result.removed, { host: 1, srflx: 1, prflx: 0, other: 0 });
  assert.equal(result.malformed, malformedLines.length);
  assert.equal(result.kept, 1);
  assert.equal(result.applied, true);
}

function relayOnlyFilterAcceptsUppercaseTypMdnsAndExtensions() {
  const upperRelay = "a=candidate:R2 1 UDP 16777215 2001:db8::20 51735 TYP RELAY";
  const mdnsHost = "a=candidate:M1 1 udp 2122260223 1f2e3d4c-aaaa-bbbb-cccc-0123456789ab.local 40000 typ host";
  const passiveHost = "a=candidate:T3 1 tcp 1015021823 192.0.2.10 40001 typ host tcptype passive";
  const result = runFilter(makeAnswer([...ANSWER_HEAD, mdnsHost, upperRelay, passiveHost, RELAY_LINE]));
  assert.equal(result.sdp, makeAnswer([...ANSWER_HEAD, upperRelay, RELAY_LINE]));
  assert.deepEqual(result.removed, { host: 2, srflx: 0, prflx: 0, other: 0 });
  assert.equal(result.kept, 2);
  assert.equal(result.malformed, 0);
}

async function selectedPairLineReportsVideoInboundCounters() {
  const { context } = loadPage();
  let poll;
  context.setInterval = (callback) => { poll = callback; return 1; };
  const reports = new Map([
    ["T", { type: "transport", selectedCandidatePairId: "P" }],
    ["P", { type: "candidate-pair", localCandidateId: "L", remoteCandidateId: "R", state: "succeeded", bytesReceived: 7 }],
    ["L", { type: "local-candidate", candidateType: "srflx", address: "198.51.100.10" }],
    ["R", { type: "remote-candidate", candidateType: "relay", address: "198.51.100.20" }],
    ["A", { type: "inbound-rtp", kind: "audio", packetsReceived: 999 }],
  ]);
  context.startSelectedPairPolling({ getStats: async () => reports });
  const lastLine = () => context.__diag.filter((line) => line.includes("selected pair: ")).pop();

  await poll();
  assert.ok(lastLine().endsWith("state=succeeded bytesReceived=7 videoPackets=0 framesDecoded=0"));

  reports.set("V", { type: "inbound-rtp", kind: "video", packetsReceived: 42, framesDecoded: 5 });
  await poll();
  assert.ok(lastLine().endsWith("state=succeeded bytesReceived=7 videoPackets=42 framesDecoded=5"));
}

function relayOnlyFilterCoversEveryMSection() {
  const video = ["m=video 51735 UDP/TLS/RTP/SAVPF 96", "a=mid:1"];
  const result = runFilter(makeAnswer(
    [...ANSWER_HEAD, DOOR_HOST_LINE, RELAY_LINE, ...video, SRFLX_LINE_1, RELAY_LINE, DOOR_HOST_LINE]
  ));
  assert.equal(result.sdp, makeAnswer([...ANSWER_HEAD, RELAY_LINE, ...video, RELAY_LINE]));
  assert.deepEqual(result.removed, { host: 2, srflx: 1, prflx: 0, other: 0 });
  assert.equal(result.kept, 2);
}

async function applyAnswerSetsFilteredSdpAndEmitsDiag() {
  const { context } = loadPage();
  FakePeerConnection.initialGatheringState = "complete";
  const result = context.startNegotiation();
  for (let i = 0; i < 5; i++) await Promise.resolve();
  await result;
  const pc = FakePeerConnection.instances[0];

  await context.applyAnswer(makeAnswer(
    [...ANSWER_HEAD, SRFLX_LINE_1, SRFLX_LINE_2, DOOR_HOST_LINE, RELAY_LINE, ...ANSWER_TAIL]
  ));
  assert.equal(pc.remoteDescription.type, "answer");
  assert.equal(pc.remoteDescription.sdp, makeAnswer([...ANSWER_HEAD, RELAY_LINE, ...ANSWER_TAIL]));
  // The pre-filter candidate summary still lists all four.
  const summary = context.__diag.find((line) => line.includes("remote answer candidates: "));
  assert.equal(JSON.parse(summary.split("remote answer candidates: ")[1]).length, 4);
  assert.ok(context.__diag.some((line) => line.endsWith(
    "answer filter: relay-only applied, removed host=1 srflx=2 prflx=0 other=0, kept relay=1, malformed left=0"
  )));

  const noRelay = makeAnswer([...ANSWER_HEAD, DOOR_HOST_LINE]);
  await context.applyAnswer(noRelay);
  assert.equal(pc.remoteDescription.sdp, noRelay);
  assert.ok(context.__diag.some((line) => line.endsWith(
    "answer filter: not applied (no relay candidate), answer used unmodified"
  )));
}

// gateopener-1pm.7: call-mode offer filter. Documentation addresses only.
const OFFER_HOST = "a=candidate:1 1 udp 2122260223 192.0.2.5 40001 typ host generation 0";
const OFFER_MDNS = "a=candidate:2 1 udp 2122260223 1f2e3d4c-aaaa-bbbb-cccc-0123456789ab.local 40002 typ host";
const OFFER_V6_HOST = "a=candidate:3 1 udp 2122260222 2001:db8::5 40003 typ host";
const OFFER_TCP_HOST = "a=candidate:4 1 tcp 1518280447 192.0.2.5 9 typ host tcptype active";
const OFFER_SRFLX = "a=candidate:5 1 udp 1686052607 198.51.100.10 33310 typ srflx raddr 192.0.2.5 rport 40001";
const OFFER_RELAY = "a=candidate:6 1 udp 41885439 198.51.100.20 51735 typ relay raddr 198.51.100.10 rport 33310";
const OFFER_HEAD = ["v=0", "a=group:BUNDLE 0 1 2", "m=audio 33310 UDP/TLS/RTP/SAVPF 111 8", "c=IN IP4 198.51.100.10", "a=mid:0", "a=sendrecv"];
const OFFER_VIDEO = ["m=video 9 UDP/TLS/RTP/SAVPF 96", "c=IN IP4 0.0.0.0", "a=mid:1", "a=recvonly"];
const OFFER_DATA = ["m=application 9 UDP/DTLS/SCTP webrtc-datachannel", "a=mid:2"];
const OFFER_TAIL = ["a=end-of-candidates"];

function runOfferFilter(sdp) {
  return JSON.parse(JSON.stringify(loadPage().context.filterOfferForCallMode(sdp)));
}

function offerFilterRemovesHostKeepsSrflx() {
  assert.deepEqual(runOfferFilter(makeAnswer([...OFFER_HEAD, OFFER_HOST, OFFER_SRFLX, ...OFFER_TAIL])), {
    sdp: makeAnswer([...OFFER_HEAD, OFFER_SRFLX, ...OFFER_TAIL]),
    removed: { host: 1 },
    kept: { srflx: 1, relay: 0, other: 0 },
    applied: true,
    reason: "",
    malformed: 0,
  });
}

function offerFilterRemovesMdnsIpv6AndTcpHostsInEveryMSection() {
  const result = runOfferFilter(makeAnswer([
    ...OFFER_HEAD, OFFER_MDNS, OFFER_V6_HOST, OFFER_SRFLX,
    ...OFFER_VIDEO, OFFER_TCP_HOST, OFFER_HOST, OFFER_RELAY,
    ...OFFER_DATA, OFFER_MDNS, ...OFFER_TAIL,
  ]));
  assert.equal(result.sdp, makeAnswer([
    ...OFFER_HEAD, OFFER_SRFLX, ...OFFER_VIDEO, OFFER_RELAY, ...OFFER_DATA, ...OFFER_TAIL,
  ]));
  assert.deepEqual(result.removed, { host: 5 });
  assert.deepEqual(result.kept, { srflx: 1, relay: 1, other: 0 });
}

function offerFilterWithoutReflexiveReturnsOfferUnmodified() {
  const prflx = "a=candidate:7 1 udp 1 192.0.2.11 40000 typ prflx";
  for (const lines of [[OFFER_HOST, OFFER_MDNS], [OFFER_HOST, prflx, "a=candidate:bad typ srflx"], []]) {
    const sdp = makeAnswer([...OFFER_HEAD, ...lines, ...OFFER_TAIL]);
    const result = runOfferFilter(sdp);
    assert.equal(result.sdp, sdp);
    assert.equal(result.applied, false);
    assert.equal(result.reason, "no reflexive candidate");
    assert.deepEqual(result.removed, { host: 0 });
  }
}

function offerFilterLeavesMalformedHostLineAndCountsIt() {
  const bad = "a=candidate:bad 1 udp 1 not-an-ip 40000 typ host";
  const result = runOfferFilter(makeAnswer([bad, OFFER_HOST, OFFER_SRFLX]));
  assert.equal(result.sdp, makeAnswer([bad, OFFER_SRFLX]));
  assert.equal(result.malformed, 1);
  assert.deepEqual(result.removed, { host: 1 });
}

function offerFilterPreservesLineEndingsAndNonCandidateLines() {
  const other = "a=x-note:typ host";
  for (const eol of ["\r\n", "\n"]) {
    const result = runOfferFilter(makeAnswer(
      [...OFFER_HEAD, other, OFFER_HOST, OFFER_SRFLX, ...OFFER_VIDEO, ...OFFER_TAIL], eol
    ));
    assert.equal(result.sdp, makeAnswer([...OFFER_HEAD, other, OFFER_SRFLX, ...OFFER_VIDEO, ...OFFER_TAIL], eol));
  }
}

function offerFilterIsIdempotent() {
  const once = runOfferFilter(makeAnswer([...OFFER_HEAD, OFFER_HOST, OFFER_SRFLX, ...OFFER_TAIL]));
  const twice = runOfferFilter(once.sdp);
  assert.equal(twice.sdp, once.sdp);
  assert.deepEqual(twice.removed, { host: 0 });
}

async function publishOffer(callMode, lines) {
  const { context } = loadPage();
  FakePeerConnection.initialGatheringState = "complete";
  FakePeerConnection.initialSdp = makeAnswer(lines);
  if (callMode) context.__CALL_MODE__ = true;
  const sdp = await context.startNegotiation();
  const pc = FakePeerConnection.instances[0];
  assert.equal(pc.localDescription.sdp, makeAnswer(lines), "localDescription must be untouched");
  assert.equal(sdp, context.__state.offerSdp);
  return { context, sdp, pc };
}

async function viewModePublishesByteIdenticalOfferAndNoFilterLine() {
  const lines = [...OFFER_HEAD, OFFER_HOST, OFFER_SRFLX, ...OFFER_TAIL];
  const { context, sdp, pc } = await publishOffer(false, lines);
  assert.equal(sdp, makeAnswer(lines));
  pc.connectionState = "connected";
  pc.dispatch("connectionstatechange");
  assert.equal(context.__diag.some((line) => /offer filter:|call audio:|audioIn=/.test(line)), false);
}

async function callModePublishesFilteredOfferAndLogsIt() {
  const { context, sdp } = await publishOffer(true, [...OFFER_HEAD, OFFER_HOST, OFFER_SRFLX, ...OFFER_TAIL]);
  assert.equal(sdp, makeAnswer([...OFFER_HEAD, OFFER_SRFLX, ...OFFER_TAIL]));
  assert.ok(context.__diag.some((line) => line.endsWith(
    "offer filter: call mode, removed host=1, kept srflx=1 relay=0 other=0, malformed left=0"
  )));

  const unfiltered = await publishOffer(true, [...OFFER_HEAD, OFFER_HOST]);
  assert.equal(unfiltered.sdp, makeAnswer([...OFFER_HEAD, OFFER_HOST]));
  assert.ok(unfiltered.context.__diag.some((line) => line.endsWith(
    "offer filter: not applied (no reflexive candidate), offer used unmodified"
  )));
}

async function callModeLogsCallAudioOnceAtConnected() {
  const { context, pc } = await publishOffer(true, [...OFFER_HEAD, OFFER_SRFLX]);
  pc.connectionState = "connected";
  pc.dispatch("connectionstatechange");
  pc.dispatch("connectionstatechange");
  const lines = context.__diag.filter((line) => line.includes("call audio: "));
  assert.equal(lines.length, 1);
  assert.ok(lines[0].endsWith(
    "call audio: mic track enabled=true muted=false readyState=live; door audio element paused=true readyState=0"
  ));
}

async function callModeSelectedPairLineReportsAudioCounters() {
  const { context } = loadPage();
  context.__CALL_MODE__ = true;
  let poll;
  context.setInterval = (callback) => { poll = callback; return 1; };
  const reports = new Map([
    ["T", { type: "transport", selectedCandidatePairId: "P" }],
    ["P", { type: "candidate-pair", state: "succeeded", bytesReceived: 7 }],
  ]);
  context.startSelectedPairPolling({ getStats: async () => reports });
  const lastLine = () => context.__diag.filter((line) => line.includes("selected pair: ")).pop();

  await poll();
  assert.ok(lastLine().endsWith("framesDecoded=0 audioIn=? audioOut=? audioInTrack=none"));
  reports.set("I", { type: "inbound-rtp", kind: "audio", packetsReceived: 11 });
  reports.set("O", { type: "outbound-rtp", kind: "audio", packetsSent: 13 });
  await poll();
  assert.ok(lastLine().endsWith("framesDecoded=0 audioIn=11 audioOut=13"));
}

async function callModeSelectedPairLineReportsRemoteTrackWhenNoInboundAudio() {
  const { context } = loadPage();
  context.__CALL_MODE__ = true;
  let poll;
  context.setInterval = (callback) => { poll = callback; return 1; };
  const reports = new Map([
    ["T", { type: "transport", selectedCandidatePairId: "P" }],
    ["P", { type: "candidate-pair", state: "succeeded", bytesReceived: 7 }],
  ]);
  context.startSelectedPairPolling({
    getStats: async () => reports,
    getReceivers: () => [
      { track: { kind: "video" } },
      { track: { kind: "audio", muted: true, readyState: "live" } },
    ],
  });
  await poll();
  assert.ok(context.__diag.pop().endsWith("audioIn=? audioOut=? audioInTrack=muted:true/live"));
}

// A mic track with real listeners, so mute/unmute can be fired.
function makeEventedMicTrack(label) {
  const listeners = {};
  return Object.assign(makeFakeMicTrack(label), {
    addEventListener(name, callback) { listeners[name] = callback; },
    fire(name) { listeners[name](); },
  });
}

const diagCount = (context, suffix) => context.__diag.filter((line) => line.endsWith(suffix)).length;

// A connected call whose page has one sender carrying the first mic track.
async function startCall() {
  const first = makeEventedMicTrack("first");
  const second = makeEventedMicTrack("second");
  const queue = [first, second];
  let failure = null;
  let held = null;
  const { context, clock } = loadPage({
    getUserMedia: async () => {
      if (failure) throw failure;
      if (held && queue.length === 1) await held;
      return makeFakeMicStream(queue.shift());
    },
  });
  FakePeerConnection.initialGatheringState = "complete";
  FakePeerConnection.initialSdp = makeAnswer([...OFFER_HEAD, OFFER_SRFLX]);
  context.__CALL_MODE__ = true;
  await context.startNegotiation();
  const pc = FakePeerConnection.instances[0];
  const sender = {
    track: first,
    async replaceTrack(track) { this.track = track; },
  };
  pc.getSenders = () => [sender];
  first.muted = true; // the system has taken the audio
  // Holds the reacquire's getUserMedia until the returned function is called.
  const hold = () => {
    let release;
    held = new Promise((resolve) => { release = resolve; });
    return release;
  };
  return { context, clock, pc, sender, first, second, hold, fail: (error) => { failure = error; } };
}

async function micTrackMuteEventsAreLogged() {
  const { context, first } = await startCall();
  assert.equal(diagCount(context, "mic: acquired muted=false"), 1);
  first.fire("mute");
  first.fire("unmute");
  assert.equal(diagCount(context, "mic: track muted"), 1);
  assert.equal(diagCount(context, "mic: track unmuted"), 1);
}

async function reacquireMicSwapsTheTrackAndKeepsTheMuteChoice() {
  const { context, sender, first, second } = await startCall();
  context.setMicEnabled(false);
  assert.equal(await context.reacquireMic(), "ok");
  assert.equal(sender.track, second);
  assert.equal(second.enabled, false);
  assert.equal(first.stopped, true);
  assert.equal(second.stopped, false);
  assert.equal(diagCount(context, "mic: reacquired muted=false"), 1);
  second.fire("mute");
  assert.equal(diagCount(context, "mic: track muted"), 1);
  context.setMicEnabled(true);
  assert.equal(second.enabled, true);
  context.hangUp();
  assert.equal(second.stopped, true);
  assert.equal(context.__state.micStream, null);
}

async function reacquireMicFailuresKeepTheOldStream() {
  const call = await startCall();
  const stream = call.context.__state.micStream;
  call.sender.replaceTrack = async () => { throw Object.assign(new Error("x"), { name: "InvalidStateError" }); };
  assert.equal(await call.context.reacquireMic(), "error:InvalidStateError");
  assert.equal(call.second.stopped, true);
  assert.equal(call.first.stopped, false);
  assert.equal(call.context.__state.micStream, stream);

  call.fail(Object.assign(new Error("no"), { name: "NotReadableError" }));
  assert.equal(await call.context.reacquireMic(), "error:NotReadableError");
  assert.equal(call.context.__state.micStream, stream);
  assert.equal(diagCount(call.context, "mic: reacquire failed:NotReadableError"), 1);
}

async function reacquireMicOutsideACallOrAcrossHangUpLeavesNoMic() {
  assert.equal(await loadPage().context.reacquireMic(), "no-call");
  const idle = loadPage().context;
  idle.__CALL_MODE__ = true;
  assert.equal(await idle.reacquireMic(), "no-call");

  const { context, second } = await startCall();
  const pending = context.reacquireMic();
  context.hangUp();
  assert.equal(await pending, "no-call");
  assert.equal(second.stopped, true);
  assert.equal(context.__state.micStream, null);
}

async function callAudioStatsReturnsOnlyNumbersOrNull() {
  const { context } = loadPage();
  // Spread: the object comes from the page's own realm.
  const read = async () => ({ ...(await context.getCallAudioStats()) });
  assert.deepEqual(await read(), { audioIn: null, audioOut: null, micMuted: null });

  const reports = new Map();
  context.__state.pc = { getStats: async () => reports };
  assert.deepEqual(await read(), { audioIn: null, audioOut: null, micMuted: null });

  reports.set("V", { type: "inbound-rtp", kind: "video", packetsReceived: 99 });
  reports.set("I", { type: "inbound-rtp", kind: "audio", packetsReceived: 11 });
  reports.set("O", { type: "outbound-rtp", kind: "audio", packetsSent: 0 });
  assert.deepEqual(await read(), { audioIn: 11, audioOut: 0, micMuted: null });

  // micMuted follows the CURRENT mic track.
  const track = makeFakeMicTrack();
  context.__state.micStream = makeFakeMicStream(track);
  assert.deepEqual(await read(), { audioIn: 11, audioOut: 0, micMuted: false });
  track.muted = true;
  assert.deepEqual(await read(), { audioIn: 11, audioOut: 0, micMuted: true });

  context.__state.pc = { getStats: async () => { throw new Error("closed"); } };
  assert.deepEqual(await read(), { audioIn: null, audioOut: null, micMuted: true });
  context.__state.micStream = { getAudioTracks: () => { throw new Error("gone"); } };
  assert.deepEqual(await read(), { audioIn: null, audioOut: null, micMuted: null });
}

async function callModeLogsDoorAudioPlayRejection() {
  const { context, pc } = await publishOffer(true, [...OFFER_HEAD, OFFER_SRFLX]);
  context.document.getElementById("a").play = () => {
    const error = new Error("blocked");
    error.name = "NotAllowedError";
    return Promise.reject(error);
  };
  pc.ontrack({ track: { kind: "audio", id: "t" }, streams: [{}] });
  for (let i = 0; i < 10; i++) await Promise.resolve();
  assert.ok(context.__diag.some((line) => line.endsWith("door audio play failed: NotAllowedError")));
}

async function flush() {
  for (let i = 0; i < 20; i++) await Promise.resolve();
}

async function reacquireMicLeavesAnUnmutedTrackAlone() {
  const { context, sender, first, second } = await startCall();
  first.muted = false;
  const stream = context.__state.micStream;
  assert.equal(await context.reacquireMic(), "not-muted");
  assert.equal(context.__state.micStream, stream);
  assert.equal(sender.track, first);
  assert.equal(first.stopped, false);
  assert.equal(second.stopped, false);
}

async function hangUpWhileReplaceTrackNeverSettlesStopsTheNewTrack() {
  for (const teardown of ["hangUp", "closeSession"]) {
    const { context, sender, second } = await startCall();
    sender.replaceTrack = () => new Promise(() => {});
    context.reacquireMic();
    await flush();
    assert.equal(second.stopped, false);
    context[teardown]();
    assert.equal(second.stopped, true);
    assert.equal(context.__state.pendingMicStream, null);
  }
}

async function reacquireMicTimesOutAndStopsALateStream() {
  const { context, clock, sender, first, second, hold } = await startCall();
  const release = hold();
  const stream = context.__state.micStream;
  let result = null;
  context.reacquireMic().then((value) => { result = value; });
  await flush();
  clock.advance(7999);
  await flush();
  assert.equal(result, null);
  clock.advance(1);
  await flush();
  assert.equal(result, "error:timeout");
  release();
  await flush();
  assert.equal(second.stopped, true);
  assert.equal(sender.track, first);
  assert.equal(first.stopped, false);
  assert.equal(context.__state.micStream, stream);
  assert.equal(clock.timers.size, 0);
}

// A test awaiting a promise that never settles would otherwise let node exit 0
// silently; fail loudly instead.
let completed = false;
process.on("exit", () => {
  if (!completed && !process.exitCode) {
    console.error("door-video negotiation tests did not run to completion");
    process.exitCode = 1;
  }
});

(async () => {
  await hostOnlyFor3sRejectsIceNoReflexive();
  await srflxAtOneSecondDoesNotRejectAndPublishesNormally();
  await zeroCandidatesAt3sDoesNotRejectEarly();
  iceWaitDecisionRuleTable(loadPage().context);
  await lateCompletionAfterEightSecondsUsesFinalSdp();
  await quickCompletionIsUnchanged();
  await stuckGatheringWithEarlySrflxPublishesOneDeadlineSnapshot();
  await stuckGatheringWithRelayPublishesAtDeadline();
  await validIPv6SrflxPublishesAtDeadline();
  await validCandidateExtensionsAndMappedIPv6PublishAtDeadline();
  await candidateEventWithoutActualSdpRejects();
  await malformedHostOnlyAndMissingSdpReject();
  await closeDuringGatheringRejectsAndCleansUp();
  await closeAfterGatheringBeforePublicationRejectsWithDiagnostic();
  await replacementAfterGatheringBeforePublicationRejectsWithDiagnostic();
  await finalPublicationLosesQualifyingCandidateRejects();
  await closeAfterDeadlineFallbackBeforePublicationRejects();
  await replacementAfterDeadlineFallbackBeforePublicationRejects();
  await lateCompletionAfterTimeoutCannotPublishOffer();
  await quietPeriodPublishesEarlyViaOnicecandidateEvents();
  await maxWaitFiresAtCapDespiteTrickle();
  await callModeTransceiverOrderIsAudioSendrecvVideoRecvonlyDatachannel();
  await viewModeTransceiverOrderUnchangedAudioRecvonlyVideoRecvonlyDatachannel();
  await micRejectionFailsBeforeOfferWithMicPrefixedError();
  await answerAudioDiagParsesSendrecvPcmaFromCaptureSample();
  relayOnlyFilterKeepsOnlyRelayAndPreservesOtherLines();
  relayOnlyFilterLeavesAnswerWithoutRelayOrCandidatesUnmodified();
  relayOnlyFilterDecidesByTypeNotFamilyOrTransport();
  relayOnlyFilterPreservesLineEndings();
  relayOnlyFilterLeavesMalformedLinesAndDoesNotCountThemAsRelay();
  relayOnlyFilterCoversEveryMSection();
  relayOnlyFilterAcceptsUppercaseTypMdnsAndExtensions();
  await selectedPairLineReportsVideoInboundCounters();
  await applyAnswerSetsFilteredSdpAndEmitsDiag();
  offerFilterRemovesHostKeepsSrflx();
  offerFilterRemovesMdnsIpv6AndTcpHostsInEveryMSection();
  offerFilterWithoutReflexiveReturnsOfferUnmodified();
  offerFilterLeavesMalformedHostLineAndCountsIt();
  offerFilterPreservesLineEndingsAndNonCandidateLines();
  offerFilterIsIdempotent();
  await viewModePublishesByteIdenticalOfferAndNoFilterLine();
  await callModePublishesFilteredOfferAndLogsIt();
  await callModeLogsCallAudioOnceAtConnected();
  await callModeSelectedPairLineReportsAudioCounters();
  await callModeSelectedPairLineReportsRemoteTrackWhenNoInboundAudio();
  await micTrackMuteEventsAreLogged();
  await reacquireMicSwapsTheTrackAndKeepsTheMuteChoice();
  await reacquireMicFailuresKeepTheOldStream();
  await reacquireMicOutsideACallOrAcrossHangUpLeavesNoMic();
  await reacquireMicLeavesAnUnmutedTrackAlone();
  await hangUpWhileReplaceTrackNeverSettlesStopsTheNewTrack();
  await reacquireMicTimesOutAndStopsALateStream();
  await callAudioStatsReturnsOnlyNumbersOrNull();
  await callModeLogsDoorAudioPlayRejection();
  completed = true;
  console.log("door-video negotiation tests passed");
})().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
