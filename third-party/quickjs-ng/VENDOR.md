# QuickJS (a submodule: klaipher/quickjs `nanogram`)

The engine is no longer a vendored copy. `quickjs/` is the submodule https://github.com/klaipher/quickjs.git, branch
`nanogram`: TelegramMessenger/quickjs `fbc91d85` (branch `tdesktop-fixes`, the pin of Telegram's widget-sandbox
`914a5012` for telegram-macos 13.3.0: quickjs-ng v0.17.0 plus the tdesktop memory-safety fixes; `b526a817` before
2026-12-04) plus the host API of the widget runtime, one commit per change. Pinned at `2e9ba705` (the merge of
`fbc91d85`, below), the same commit as the QuickJS nested in `third-party/widget-sandbox/widget-sandbox`. The pin before
it, `5c5b5d89`, was Telegram-iOS 13.5's engine (`quickjs.c` equal to 13.5's but for change 12's guard); since `2e9ba705`
the engine also has `fbc91d85`'s 49 fixes, which 13.5 does not. One engine for Nanogram on iOS, macOS and Android (the
shared codebase plan, W3.1). What is ours here is the glue: `BUILD`, `shim/` (the C layer for Swift),
`include/qjs_shim.h` and `tests/`.

The fork's own record, which says what differs from Telegram's and why, is `quickjs/NANOGRAM-CHANGES.md`. The numbered
changes of the retired copy of this file map as follows. The long text of each is in git history:
`git show <the commit that added this version>^:third-party/quickjs-ng/VENDOR.md`.

| change | now |
|---|---|
| 1 (interrupt poll every 100 operations), 2 (work counter), 11 (charged module walks) | gone before the move (2026-10-30), as before |
| 3 host auto-init, 4 class prototypes on first use, 5 string access, 6 host-class global, 7 host time and randomness, 9 memory-limit hook, 12 no dumps without `TELEGRAM_QJS_ENABLE_DUMPS` | the fork's commits of the same names |
| 8 uncatchable error through a Promise executor | in b526a817 already (its `uncatchable_pending` model) |
| 10 the host's stop (`JS_SetStopped`) | as Telegram-iOS 13.5 ports it (fork `5c5b5d8`): the stop sets the runtime's `stopped` flag and asks for a poll; every later poll throws the uncatchable "interrupted" error itself and the interrupt handler is not asked again (`test_stopped_next_poll`). Since `2e9ba705` the eval check that `fbc91d85` adds after `js_create_function` reads `rt->uncatchable_pending`, not the stop-aware predicate, so an eval on a stopped runtime is not reported as "out of memory" (fork `16e009c`; `test_stopped`) |
| 13, 14 (the 21 security and crash fixes from b526a81) | in the base |
| 13 of Telegram-iOS 13.5 (a class constructor patched only into reserved bytecode, below; not the old 13) | upstream since `fbc91d85`: TelegramMessenger/quickjs `4d92d1a` makes the same check, and the fork's `91c6bb0` gave way to it in the merge (`test_parser_out_of_memory`) |

## What changed for this app

- `JSInterruptHandler` takes the `JSContext*` (b526a817's signature; quickjs-ng v0.17.0 passed the `JSRuntime*`):
  `Runtime::interrupt` and the three test handlers changed with it.
- The engine's interface header is `quickjs/quickjs.h`; `BUILD` puts `quickjs/` and `include/` on the include path
  (`include/qjs_shim.h` includes it), and `-DQUICKJS_NG_BUILD` is gone (it only mattered on Windows).
- The arenas of b526a817 map their slabs with an anonymous `mmap`; `WidgetRuntimeNoIOScanTests` lists that one line in
  its allowlist, with the reason.
- The nested `test262` submodule is `update = none` in the fork's `.gitmodules`, so `git submodule update --recursive`
  does not fetch it.

## TelegramMessenger/quickjs fbc91d85 (telegram-macos 13.3.0), merged at `2e9ba705`

Telegram's widget-sandbox `914a5012` moved its QuickJS from `b526a817` to `fbc91d85`: 49 commits of `tdesktop-fixes`
(use-after-free, out-of-bounds, reference-count and NULL fixes, parser limits, out-of-memory handling) and interrupt
polls inside the native loops of Array, String and TypedArray methods, so a long built-in call now asks
`Runtime::interrupt` as a script loop does. The fork merged it (`16e009c`, records `2e9ba70`; its `NANOGRAM-CHANGES.md`
has the decisions): the host API (changes 3-10, 12) is as it was, change 13 is Telegram's, and change 10 keeps working
through the new eval check (the table above). For this app: `BUILD`'s source list is unchanged (only `quickjs.c`,
`libregexp.c` and `cutils.h` changed among what it compiles), no API was removed, and the anonymous `mmap` line
`WidgetRuntimeNoIOScanTests` allows is unchanged. `:QuickJSSmokeTests`, `:QuickJSHostTests` (with the five upstream
programs) and `:QuickJSSecurityTests` pass against `2e9ba705` on the host, plain and under AddressSanitizer and
UndefinedBehaviorSanitizer (the fork records that the host test failed 6 checks of `test_stopped` before the fix in
`16e009c`).

## Taken from Telegram-iOS 13.5

Upstream 13.5 still vendors the engine (TelegramMessenger/quickjs `b526a817` merged with its numbered changes, the
base the fork had until `2e9ba705`). What it added beyond the base, and where it lives here:

- `BUILD` defines `QJS_DISABLE_DUMPS` in `quickjs_copts` (upstream's change 12): the fork already needs
  `TELEGRAM_QJS_ENABLE_DUMPS` for the dumps, so this only makes the opt-out explicit. `test_dumps_never_follow_ndebug`
  pins it.
- The host tests are upstream's 13.5 suite (`tests/quickjs_host_test.c`, unedited), with its expectations for the
  fork's host API: the out-of-memory error reaches the host as `InternalError: out of memory`, a stop's error is the
  uncatchable `interrupted` and the handler is not asked again after a stop. The fork's `5c5b5d8` passes it under
  AddressSanitizer on the host. Run `:QuickJSHostTests` against the fork's pin after every pin move.
- `tests/upstream/` holds upstream's regression programs for the memory-safety fixes it pins, verbatim from its `tests/`
(with its `assert.js`): `:QuickJSHostTests` runs each as upstream does, as a module, and fails on a thrown or rejected
one (`test_upstream_regressions`). Each aborts under AddressSanitizer on the engine before its fix
(`--copt=-fsanitize=address --linkopt=-fsanitize=address`); on `b02310a` the suite stops at the first, in
`js_finrec_unregister`. They are `b526a817`'s five: `FinalizationRegistry.prototype.unregister()` freeing an entry
under its own walk, `Map`/`Set.prototype.clear()` reading a record an iterator value's finalizer freed, a `WeakRef`
that is a `WeakMap` value of its own target, and two 16-bit counts that a direct `eval` and a mapped `arguments` wrapped
(now a `SyntaxError`). `test_await_using_outside_async` is upstream's `api-test.c` case for `ca3594d`: `await using` in a
for-in/of head is a `SyntaxError` outside an async function (in a class static block or a module's plain function its
disposal suspended a normal frame, which left without closing its closures' references).

13. **A class constructor is patched only into reserved bytecode** (2026-11-09, found checking TelegramMessenger/quickjs
    `09bb809`, widget-sandbox v0.6.2; upstream's `b526a817` and quickjs-ng's master still had the bug; Telegram's
    `4d92d1a`, in `fbc91d85`, fixes it with the same check, which the fork takes since `2e9ba705`).
    - What: `js_parse_class` reserves four bytes for the constructor's constant-pool index (`emit_u32` after
      `OP_push_const`, at `ctor_cpool_offset`) and patches them with `put_u32` once the class body is parsed. It now
      fails the parse when the function's bytecode buffer recorded an allocation failure (`fd->byte_code.error`)
      instead of patching.
    - Why: a failed `emit_u32` (the buffer could not grow under the memory limit) leaves `ctor_cpool_offset` at the
      buffer's end, so the patch wrote four bytes past it: a heap write out of bounds, in reach of a compile that
      runs out of memory, the class of bug v0.6.2's `push_scope` fix closed. ASan found it with upstream's own sweep at
      1 KB steps (its 48 KB step misses it), on pristine `09bb809` too.
    - Pinned by `tests/quickjs_host_test.c`, `test_parser_out_of_memory`: upstream's scope-heavy and label-heavy
      programs (its sweeps for `09bb809` and `b02310a`) compiled under every memory ceiling 1 KB apart, from none to
      enough, with a guard allocator that puts guard bytes on both sides of each large block (17 overwritten before
      the change, the RED run; none after), and with the default allocator, which is what ASan checks when the suite
      runs with `--copt=-fsanitize=address --copt=-fno-omit-frame-pointer --linkopt=-fsanitize=address` (clean; on
      `09bb809` it reports `b02310a`'s `label_slots[-1]` read in `js_parse_for_in_of`).
    - Left alone: under the same sweep the parser sometimes reports a wrong error for memory (a `SyntaxError`, or an
      exception with none pending) instead of "out of memory". No memory is corrupted; the runtime reports it as the
      script's error (`Runtime::runScript`) and the widget's next allocation meets the limit.

## Updating

Change the engine in the fork (branch `nanogram`), push it, then move the gitlink here:
`git -C third-party/quickjs-ng/quickjs fetch && git -C third-party/quickjs-ng/quickjs checkout <sha>`, commit
`third-party/quickjs-ng/quickjs`, and record the same sha for the Mac and Android pins. Never edit the checkout in place.
