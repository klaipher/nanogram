# Rust MTProto engine on iOS

## Rust MTProto engine on iOS

The Rust MTProto engine (`third-party/mtproto-engine`, Swift wrapper `submodules/MTProtoRustEngine`)
is linked into every iOS build and selected at runtime: Debug Settings ▸ `Rust MTProto [Restart App]`
writes `networkEngineSettings` (applies at the next launch), and the `Engine:` row under it shows what
the account actually runs — the factory still declines (extensions, DC address overrides)
and the `mtproto_engine_rust_disabled` app config forces MtProtoKit. MtProtoKit stays the iOS default.
A network without a fetched app config of its own (a login, `UnauthorizedAccount`; a fresh account)
follows the accountManager shared entry `NetworkEngineState` instead: after every successful
`help.getAppConfig` each production account records its own value there (`true` and `false`, per
account, OR-ed). A removed or logged-out account's value stops counting once a live account has a
value for the build; until then it stays, so a login after the last logout still honours a `true`.
Networks get it only through `networkEngineInputs(transaction:)`, so none can start without it. The entry also
holds a
local crash-loop fallback (two engine crashes within 24 h turn Rust off for 24 h), fed only by the
app through `recordRustEngineCrash` before accounts start. Each part counts only for the build that
wrote it.
Wrapper internals, measured results and open items: `third-party/mtproto-engine/docs/swift-integration.md`.

Load-bearing, and none of it shows up as a build error:

- **One Rust archive for the engine and every other Rust library of the app**
  (`//third-party/nanogram-rust:nanogram_rust_archive`; the engine's FFI crate is a `rust_library`). Release (`release_arm64`) passes rules_rust `lto=fat`, which adds
  `-Clto=fat` to every `rust_static_library`; separate archives would each internalize their own std. No `-Clto` in
  the engine's targets. Measurements and the reasoning: `third-party/nanogram-rust/BUILD`.
- **Hardware crypto is re-applied by hand** in `MODULE.bazel`: Bazel reads neither
  `.cargo/config.toml` (`--cfg aes_armv8`, now a `crate.annotation` on `aes`) nor target-specific
  Cargo features (sha2's `asm`, now in the spec). Without them crypto silently runs ~15x slower. The per-message
  AES-256-IGE has its own ARMv8 code in the engine since 2026-12-03 (`crypto::aes_armv8`) and does not depend on
  the cfg; AES-CTR (obfuscated transports) still does, and `verify-ios-link.sh` check 2 looks there.
  `third-party/mtproto-engine/scripts/verify-ios-link.sh <unstripped binary>` checks both, the
  single std and the system zlib (next item). The crates holding non-generic hot code (`aes`, `sha1`,
  `sha2`, `flate2`, `crc32fast`, `num-bigint`, `num-integer`) also carry `-Copt-level=3`
  annotations: rules_rust otherwise builds them at opt-level 0 under `--configuration=debug_*`.
- **gzip_packed inflates with the system zlib** (flate2's `zlib` feature, since 2026-12-02: Apple's libz
  takes about half the instructions of miniz_oxide). libz-sys's build script is off (`gen_build_script =
  "off"` annotation): where its probe fails it would compile its bundled zlib into the engine archive,
  and those unprefixed `inflate`/`deflate` would take over MtProtoKit's too. `MTProtoEngineFFI` links
  `libz` (`sdk_dylibs`).
- **Repin only the engine's crates:** `CARGO_BAZEL_REPIN=1 CARGO_BAZEL_REPIN_ONLY=mtproto_engine_crates`.
  A bare `CARGO_BAZEL_REPIN=1` also re-resolves the wallet's loosely pinned crates.
- `third-party/mtproto-engine/.gitignore` ignores `/build/`, not `/build`: on a case-insensitive file
  system the bare pattern also ignores the Bazel `BUILD` file, which then exists only locally.
- A main-session `401` on the Rust engine logs out, exactly as MtProtoKit does
  (`rustEngineAuthorizationRequiredAction`). **Never gate it on `MTContext.checkIfLoggedOut`**: the
  `401` is already the server's verdict, while the probe is a key exchange and bind that can only say
  less. The probe must contact the server: its auth action carries `replacesExistingKey` and
  `probedPermanentKey`, so it always makes a fresh temporary key, binds it to the probed permanent key,
  never stores it and gives up without a verdict after 120 s. Without them it completed on the stored
  `EphemeralMain` key (the main session's own, or a stale copy of an expired engine key) and never
  logged anyone out. MtProtoKit's own action logs out on the bind's `ENCRYPTED_MESSAGE_INVALID`: it is
  MtProtoKit's answer to a `-404` on a session under the permanent key.
- **Refused binds alone never log out.** A server refuses fresh temporary keys for a while for other
  reasons too, and a logout wipes local data. The engine's `PermanentKeyInvalid` on the home
  datacenter (`handlePermanentKeyInvalid`) is made of refused binds only:
  - While MtProtoKit runs the context's key actions (no `RustEngineActions` installed, for example a
    session still draining after a switch to MtProtoKit), it starts nothing and the session keeps
    binding, because MtProtoKit's probe would decide on one refused bind.
  - While the engine's actions run them, it starts `checkIfLoggedOut` on the engine's action. The gate
    and the check's factory read happen in one block on MTContext's queue
    (`rustEngineStartLogoutCheck`), which needs MTContext to have the active engine's own factories, and
    `activate`/`deactivate` write the factories only on that queue, so a check it starts never gets
    MtProtoKit's action, nor a replaced engine's.
    The engine's check logs out only when all of these hold (`rustEnginePermanentKeyUnknownDenial`):
    - the context registry has the engine's report and a session's refused bind, watched for 10 s;
    - the server has shown no sign of knowing the key in this context within the last day (an
      answer, an update or an accepted bind under it). This is tdlib's immunity: a datacenter
      incident can hide a known key, -404s included;
    - after that, a call sent under the permanent key itself (`help.test`, no PFS, as tdlib validates
      its main key) gets nothing but `AuthKeyInvalid` (`-404` twice, the second on a fresh
      connection), and the evidence still holds.

    Any answer to that call, an error included, keeps the account, and no answer gives no verdict.

  A false logout is the worst outcome there is: never loosen any of these.
- **While Rust carries a network, `MTContext`'s permanent keys, its logout check and its
  authorization transfers run on the engine** (`RustEngineActions`, through MtProtoKit's public
  `MTExternalActions.h` factories), so over HTTP or Telegram Web where TCP is blocked. Installed by
  `NetworkEngine.activate()` (once in `initializedNetwork`, and by `SwitchingNetworkEngine` on every
  live switch, which deactivates the old engine first), never in extensions. `MTContext` stays the one
  coordinator and the only writer: a permanent key is stored through
  `-[MTDatacenterAuthAction completeWithAuthKey:…]`, whose compare-and-set keeps a key that appeared
  meanwhile; a transfer never resends exported bytes after a failure (one fresh export instead) and
  writes the token only if the destination's permanent key is still the one the import ran under.
  `deactivate()` (a switch to MtProtoKit) ends the actions still running on the engine, so MtProtoKit
  takes their datacenters over after MTContext's backoff (1 s after a first failure, at most 60 s). `UnauthorizedAccount` prefetches permanent keys
  only on Rust, and before login a confirmed unknown home key is replaced (`Network.permanentKeyUnknown`)
  instead of logging out. Details: `docs/swift-integration.md` §9b in the engine.
- **On iOS the engine changes only through the Debug switch.** Live switching
  (`SwitchingNetworkEngine`: the live `mtproto_engine_rust_disabled` kill switch and the live
  WEB-proxy moves) is macOS only (`#if os(macOS)` in `initializedNetwork` and `Account`); Telegram-Mac
  uses it. On iOS no wrapper exists, `Network.switchEngine`/`disableRustEngine` have nothing to act
  on, and the network runs the engine resolved at launch directly, so with the switch off it is
  exactly a build without the factory. Even on macOS the wrapper exists only while Rust is in play.
- `Network.isUserOnline` (from `Account.shouldKeepOnlinePresence`, wired on iOS only) reaches the
  main session only, through `NetworkEngineSession.setOnline`. The engine (klaipher fork, since the
  ping-cadence change) then pings at the round trip only while an answer is awaited; idle, the online
  main session pings every 15 s (`ONLINE_IDLE_PING_INTERVAL`) and cuts a connection silent for 33 s.
  macOS, where Rust is the default, stays offline-timed until that cadence is measured there.
- **Transfer sessions (`Download`: downloads, uploads, `background()`) are never set online**
  (Nanogram-only; upstream forwards the flag to them; kept by the owner on 2026-12-03 although the fork's
  cadence already idles workers offline: it saves each idle worker the ping going online sends, and guards
  against an engine pin without that cadence). On the official engine, online, an idle transfer connection
  pinged about every 2 s until its 60 s idle close. The engine already gives a worker round-trip-paced
  liveness whenever queries, state or resend requests are outstanding (`uses_fast_liveness`, now
  `was_busy` alone in the fork, was `online || was_busy`; for a worker `online` touches nothing else: `ping_disconnect_delay`,
  `reads_excuse_pings` and the HTTP long polls look at it on the main session only), so a transfer
  in progress keeps round-trip-paced liveness. Not quite as before: a worker's first query takes no ping
  along when its last ping went out less than about a quarter of the disconnect delay that ping gave the
  server before it (about 35 s for a worker), however long or short the idle was: `refresh_busy` counts
  the start of the wait as a read, and off the online main session reads stand in for pings, so in
  `may_ping` only the time since the last ping is left. Then the L08 probe cuts a dead link about 2.0 s
  after that query, not 1.0 s.
  Idle, it pings at the offline 60 s pace and closes after 60 s. tdlib does the same for its non-primary
  sessions (`Session::connection_online_update`).
  Cost: a transfer connection that died silently while idle is found once the next request is on
  it (the 5 s request timeout where it applies, the L08 probe, or the `3.5 × max(2, 1.5·rtt + 1)` s
  read timeout, at least 7 s), not before. Do not forward the flag to workers again (an upstream
  merge of `Download.swift` will try to). MtProtoKit ignores the flag. Test: `WorkerSessionOnlineTests`.
- **Measuring engine variants: one `CARGO_TARGET_DIR` per `git archive` export.** Archived files keep their commit
  mtimes, so in a shared target directory cargo finds nothing newer and silently reuses the first export's build for
  every variant (2026-12-02: an A/B binary that predated 14594b4 put that change at -1.8% instead of -3 to -4%).
