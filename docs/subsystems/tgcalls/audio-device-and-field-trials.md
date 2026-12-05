# tgcalls: the shared call audio device, field trials, recording what a call plays

Source: Telegram-iOS release-13.5's `submodules/TgVoipWebrtc/CLAUDE.md`, moved here in the 13.5 sync with Nanogram's differences marked **Nanogram**. Upstream's `Sources/`, `PublicHeaders/` and `tests/` of `submodules/TgVoipWebrtc` are the tgcalls fork's `ios/` directory here (`submodules/TgVoipWebrtc/tgcalls/ios/`).

## The shared call audio device's mixer, and where broadcast audio attaches

Calls that share one audio device (`WrappedAudioDeviceModuleIOS` in `tgcalls/ios/Sources/OngoingCallThreadLocalContext.mm`: a 1:1
call on hold beside a group call) each register their transport through a child module
(`WrappedChildAudioDeviceModule`). The list and the playout mix are `tgcalls_ios::SharedAudioDeviceMixer`
(`tgcalls/ios/Sources/SharedAudioDeviceMixer.{h,cpp}`), pinned by `//submodules/TgVoipWebrtc:shared_audio_device_mixer_test`.
Its rules, fixed 2026-11-02 (before that the mix was inline in `NeedMorePlayData`):

- `nBytesPerSample` is the size of a **frame** (`AudioDeviceBuffer` passes `channels × 2`): the block is
  `nSamples × nBytesPerSample` bytes and `nSamples × nChannels` samples. The old mix summed only `nSamples` samples
  (half of a stereo block) and cleared `nSamples × nBytesPerSample × nChannels` bytes, twice the block in stereo.
- One active transport fills the block directly; none gives zeros with `nSamplesOut = nSamples` (a lone inactive
  transport used to play anyway); two or more are summed with saturation, the last active one supplying the
  timestamps. An empty list returns `nSamplesOut = 0`, as before.
- A child registers its transport **whether active or not** and joins the mix when activated (an inactive child never
  entered the list). Registering a transport replaces the child's previous one; the same transport is never listed
  twice. `isActiveByDefault || true` at the group context's call site stays as it was.
- Recording goes to every registered transport, active or not, as it always did; `PullRenderData` to the most recently
  registered one.

**Broadcast audio attaches per call, below this mixer**: the group context wraps its own child
(`BroadcastAudioChildModule`) or, with a device of its own, that device, with `broadcast_audio::wrapWithBroadcastAudio`,
so a core overwrites only that call's share of the mix. Never wrap the shared root: that would overwrite every call on
the device. A wrapper around a child must leave the child's transport list on `RegisterAudioCallback(nullptr)` and
before it is destroyed (webrtc's `ADMWrapper` never unregisters itself, and the shared device keeps pulling);
`BroadcastAudioChildModule` (`tgcalls/ios/Sources/BroadcastAudioChildModule.h`) does. The core and its rules:
`submodules/TgVoipWebrtc/BroadcastAudio/CLAUDE.md` (in the app, not in the fork).

## Field trials: the process-wide string, and who reads it

M159's WebRTC reads field trials only through each object's `Environment`; the process-wide string
(`webrtc::DeprecatedGlobalFieldTrials`) is the fallback of an `Environment` created without trials of its own, and it is
looked up at every read, not copied when an object is made. So an engine that sets it changes every running call whose
objects read it, from then on.

- **`InstanceV2ReferenceImpl` (10.0.0, 11.0.0) runs on its own trials** (`CreateP2PFieldTrials`, tgcalls
  `group/GroupOpusDred.h`: Opus DRED's two receive trials when the call has DRED, nothing else) in every `Environment`
  it creates: the PeerConnection factory, the network manager, the port allocator and the signaling SCTP
  (`SignalingSctpConnection::Options::fieldTrials`; null for the other engines, the process-wide string). It never
  sets the process-wide string; until 2026-11-26 it set `WebRTC-Audio-iOS-Holding/Enabled/` there, replacing a running
  custom-engine group call's trials (its 32/40 kbit/s audio allocation, DRED, `DiscardPacketsWithUnknownSsrc`).
- `GroupInstanceReferenceImpl` runs on its own (`GroupReferenceFieldTrials`). `GroupInstanceCustomImpl`, `InstanceV2Impl`,
  `InstanceV2CompatImpl` and `CallCoreHost` still set and read the process-wide string.
- **Nanogram: neural concealment in 1:1 calls** (tgcalls `AudioLossPolicy.h`, `audio_neural_plc`, default on).
  `InstanceV2Impl` and `InstanceV2CompatImpl` append `TGCALLS_OPUS_NEURAL_PLC_TRIAL`
  (`WebRTC-Audio-OpusGeneratePlc/Enabled,complexity:5/`) to the string they set with
  `DeprecatedGlobalFieldTrials::Set`, after the custom parameters are parsed; their `Environment`s are made without
  trials of their own, so the Opus decoder reads it from the process-wide string (looked up at every read, so the
  constructor's `EnvironmentFactory().Create()` before the `Set` still sees it). `InstanceV2ReferenceImpl` wraps its
  own trials in `NeuralPlcFieldTrials` (its .cpp), which answers only that key and passes every other one, DRED's
  included, to `CreateP2PFieldTrials`. The webrtc fork's decoder reads the complexity from the same key
  (`build-macos-linux.md`, "The WebRTC fork"). InstanceV2Impl also sends 20 ms Opus packets (8.0.0, 9.0.0, 12.0.0,
  13.0.0; `audioloss::kOutgoingOpusPacketMs`).
- **The iOS audio device always restarts its audio unit when an interruption ends** (`tgcalls_audio_device_ios.mm`,
  `HandleInterruptionEnd`), what `WebRTC-Audio-iOS-Holding` turned on. The device is shared by the calls and outlives
  them, so it reads no call's trials; it read the process-wide string, which every 1:1 engine set and the custom group
  engine's string lacks, so before 2026-11-26 whether it restarted depended on which call had started last.
- **Opus DRED in 1:1 calls** (`InstanceV2ReferenceImpl` only; design telegram-ios
  `docs/superpowers/specs/2026-11-26-opus-dred-p2p-calls-design.md`): `audio_dred` in the call's custom parameters
  (default on) and usable weights (**Nanogram**: built into libopus, so no `Descriptor::opusDnnWeights` is needed; see
  `build-macos-linux.md`). The encoders get 1 s of DRED and the weights only (libopus's
  adaptive mode: DRED follows the loss WebRTC hears from the peer; FEC as negotiated), the audio sender's max bitrate
  is 64000 and the call's trials add `WebRTC-Audio-Allocation/min:48kbps,max:64kbps/`, so the audio floats between 48
  and 64 kbit/s with the bandwidth estimate (without DRED: 32 × 1024, which WebRTC's voice engine runs as a fixed
  allocation, min = max). The decoders get the weights. Under random loss the loss-based estimator holds the estimate
  at its floor, so the audio sits at 48 then (a device call at 17–24% loss: `Switch to HOLD. Bounded BWE: …`). Log:
  `InstanceV2ReferenceImpl: Opus DRED on, weights built in, audio 48000-64000 bps (caller)` (upstream, with the
  downloaded blob: `weights 1998208 bytes`). CLI:
  `tgcalls/tools/cli/CLAUDE.md`, "Opus DRED in 1:1 calls".

## Recording what a call plays (debug builds)

A debug build launched with `TG_CALL_PLAYOUT_WAV=1` writes everything `AudioDeviceIOS` plays, from each `StartPlayout`
to its `StopPlayout`, to `Documents/call-playout-<yyyyMMdd-HHmmss>.wav` in the app's data container: 16-bit PCM at
the playout rate, the final buffer of `OnGetPlayoutData` (after the shared device's mix, every call and participant
after NetEq, tones included). On a simulator the container is a Mac directory (`xcrun simctl get_app_container <udid>
ph.telegra.Telegraph data`); on a phone, `xcrun devicectl device copy from --device <udid> --domain-type appDataContainer
--domain-identifier ph.telegra.Telegraph --source Documents/<file> --destination <file>`. Launch: `SIMCTL_CHILD_TG_CALL_PLAYOUT_WAV=1 xcrun
simctl launch …` or `devicectl device process launch -e '{"TG_CALL_PLAYOUT_WAV":"1"}' …`. The call log says
`CallPlayoutRecorder: recording playout (…) to <path>` and, at the end, the seconds written and samples dropped.

The audio thread only copies into a 10 s ring (`platform/darwin/iOS/CallPlayoutRecorder.{h,cpp}`: no lock, allocation
or I/O there; what does not fit is dropped and counted); a writer thread drains it every 200 ms and rewrites the
header, so a file stays playable if the app is killed. Release builds compile the switch out. Test:
`//submodules/TgVoipWebrtc:call_playout_recorder_test` (host; the test file is excluded from the app's glob).
