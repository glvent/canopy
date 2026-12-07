# Windows console validation

`tests/runtime/test_windows.nim` exercises Canopy against a native Windows console. It
opens `CONIN$` and `CONOUT$` from the inherited console, or calls
`AllocConsole` when the test process has no console. It does not rely on the
runner's redirected standard handles.

The test records both console modes with `GetConsoleMode` and checks:

- ANSI initialization enables virtual-terminal output and the requested raw
  input flags, then restores both modes exactly.
- `withInput` restores both modes when its body raises an exception.
- ANSI and input initialization restore modes when writing their enable
  sequences fails after native mode configuration.
- fragmented VT and UTF-8 input remains incremental.
- a `KEY_EVENT_RECORD` injected with `WriteConsoleInputW` reaches `Input.poll`
  within a bounded one-second polling budget.
- the waker is an event object: `wake` signals it and `drain` resets it, and a
  wake from another thread ends a blocking `poll(-1)` with a median delay under
  20 ms over five runs.
- injected focus, key-up and modifier key-down records neither block `poll(100)`
  nor end it early, and are removed from the queue; a buffer-size record among
  them makes the console wait report a resize and leaves `poll(100)` returning
  nothing, and a character after them is left queued and read.
- an injected Ctrl+Space record, a key press without a character while Ctrl is
  held, reaches `poll` as Ctrl+Space, ahead of the character after it; a Ctrl
  key press alone does not.
- mouse capture clears `ENABLE_QUICK_EDIT_MODE` inside `withInput` and restores
  the original mode afterwards; without mouse capture quick-edit is untouched.
  From a mode without `ENABLE_EXTENDED_FLAGS`, insert mode and auto-position
  stay on inside `withInput`, and the reported mode is the same afterwards.

The native input declarations deliberately bind C field names, including
`INPUT_RECORD.Event.KeyEvent` and
`KEY_EVENT_RECORD.uChar.UnicodeChar`. The Windows C compiler validates those
aliases against `<windows.h>` instead of trusting a duplicated Nim layout.

Run the complete suite on Windows from a Developer Command Prompt or another
shell with a working C compiler:

```console
nim r --mm:arc tools/tester.nim
nim r --mm:orc tools/tester.nim
```

All four `windows-latest` jobs passed at commit `a9c356d` with Nim 2.2.0 and
2.2.10 under ARC and ORC. Each job ran the native suite, including the
console lifecycle and injected-key tests, and compiled the showcase. See [CI run 43135158348](https://github.com/glvent/canopy/actions/runs/43135158348).

The waker, record-filtering, Ctrl+Space and quick-edit tests above also passed in all four
`windows-latest` jobs at commit `86487bd`. See
[CI run 47929205387](https://github.com/glvent/canopy/actions/runs/47929205387).

From another host, semantic analysis and C generation can catch Nim errors and
expose the emitted imported field accesses for inspection without making a
Windows compile or runtime claim:

```console
nim c --compileOnly --os:windows --cpu:amd64 --mm:arc \
  --nimcache:build/windows-c-arc tests/runtime/test_windows.nim
nim c --compileOnly --os:windows --cpu:amd64 --mm:orc \
  --nimcache:build/windows-c-orc tests/runtime/test_windows.nim
```

These cross-host commands do not run the executable, link the generated C, or
prove console behavior. Windows console validation remains scoped to the ANSI
and input backend paths covered above; it does not establish global platform
parity or cover optional upstream/Rust backend integrations.

Final local C generation passed for this test and all six examples under Nim
2.2.0 and 2.2.10, both ARC and ORC.
