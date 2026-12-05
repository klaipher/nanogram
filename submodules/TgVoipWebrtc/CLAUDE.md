# tgcalls library (TgVoipWebrtc)

The tgcalls VoIP library source, a submodule fork (`klaipher/tgcalls`, branch `nanogram`, renamed from `nanogram` on 2026-11-14, shared with the Mac and Android apps).
The repository rules are in the root `AGENTS.md`; the fork's own build, CLI and mass-test manual is `tgcalls/CLAUDE.md`
inside the submodule. The iOS Objective-C++ bridge (`Sources`, `PublicHeaders`, `tests`) lives in the fork's `ios/` directory; this package's BUILD reads it from there. One fork branch (`nanogram`) serves iOS, Mac and Android: a shared fix is one fork commit and the three pins move to it (no port step).
Every change here also gets an entry in the fork's own `CHANGELOG.md` / `NANOGRAM-CHANGES.md` (docs/fork-records.md).

Read the matching document before touching an area:

| Area | Document |
|---|---|
| macOS and Linux builds, host-build `NDEBUG` rules, the WebRTC fork (M159) and its patches, Opus DRED with built-in weights | docs/subsystems/tgcalls/build-macos-linux.md |
| AV1 build pieces, the call screen's video debug controls | docs/subsystems/tgcalls/av1-and-video-debug.md |
| SCTP signaling: writable gate, timers, sending before the association, the fast path | docs/subsystems/tgcalls/sctp-signaling.md |
| InstanceV2CompatImpl (protocol 14.0.0, 8.0.0's wire) | docs/subsystems/tgcalls/instancev2-compat.md |
| GroupInstanceCustomImpl | docs/subsystems/tgcalls/group-custom-impl.md |
| GroupInstanceReferenceImpl (PeerConnection group calls, the in-app screen share) | docs/subsystems/tgcalls/group-reference-impl.md |
| Video pitfalls, known issues | docs/subsystems/tgcalls/video-pitfalls-and-known-issues.md |
| The shared call audio device's mixer, field trials (neural concealment), recording what a call plays | docs/subsystems/tgcalls/audio-device-and-field-trials.md |
| Call video/audio switches, review fixes | docs/subsystems/tgcalls/call-switches-and-review-fixes.md |
| Host tests and testbench | docs/subsystems/tgcalls.md |
| The app-side broadcast (livestream) player: audio core and part decoding | BroadcastAudio/CLAUDE.md, BroadcastMedia/CLAUDE.md |

Telegram-iOS keeps all of this in this one file; at an upstream sync, port its changes section by section into the
documents above (each says which upstream section it holds and marks Nanogram's differences).
