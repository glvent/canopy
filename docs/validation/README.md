# Validation record

[Roadmap steps 15–26](roadmap-15-26.md) records local checks, fixture coverage and pending platform validation.

The interaction extension's native CI matrix, PTY, Windows console and
benchmark results are in [interaction validation](interaction.md).

The animation extension adds two test files and a seventh example. Its executed
compiler/memory-manager matrix, PTY checks, benchmarks and Windows boundary are
recorded separately in [animation validation](animation.md). The
rendering/input release record below describes the earlier six-example baseline.
All individual examples have since been replaced by `examples/showcase/`; the
example counts in these records describe the code that existed when they ran.

The local baseline ran on 2026-09-05. A later 12-job CI run passed on
Windows, Linux and macOS. See [Windows validation](windows.md) for the run and its scope. See [parity](../parity.md) for behavior coverage and
known upstream quirks.

## 0.2.0 release checks

These ran on 2026-12-02 on macOS 27.3, Apple arm64, against the 0.2.0 tree. The
sections after this one describe the 0.1.0 baseline.

| Check | Nim 2.2.0 | Nim 2.2.10 |
|---|---|---|
| All 40 `tests/**/test_*.nim` files, ARC | pass | pass |
| All 40 `tests/**/test_*.nim` files, ORC | pass | pass |
| `hello`, `showcase`, `components` and `agent` examples, ARC and ORC | compile | compile |
| `tools/animation/pty_smoke.py build/<nim>-orc` on the showcase | pass | pass |
| `nim check --os:windows src/canopy.nim` | | 0 errors |

Nim 2.2.0 was bootstrapped from the official source tarball (SHA-256
`ce9842849c9760e487ecdd1cdadf7c0f2844cafae605401c7c72ae257644893c`). It warns
about the bare `except:` clauses that roll back terminal setup before they
re-raise; 2.2.10 does not, and the clauses stay so that a `Defect` restores the
terminal too.

Package and consumer:

- `nimble check` passes.
- An offline `nimble install` into an isolated Nimble directory installed
  `canopy-0.2.0`. `tools/package_smoke.nim`, compiled with `--skipParentCfg
  --skipUserCfg --skipProjCfg`, resolved every Canopy module from the installed
  package, including `capabilities`, `graphics`, `waker`, `scroll` and `pill`, and
  ran. It now also covers wrapping, scroll state, key hints, theme colors,
  spinners, `earliest`, the event helpers, a waker, a capability reply, a Kitty
  graphics string, a curly underline with a link, and `setTitle` and `write` on
  `TestBackend`.

Interactive checks, driven with `tui-test`:

- The showcase pages, the agent (typing, a resize to 110×34, and Ctrl-C twice to
  quit) and `examples/hello.nim` (arrow keys move the gauge; `q` quits). The
  README screenshot `docs/images/hello.svg` comes from this run.
- A capability probe set the window title, a bar cursor and the opt-in resize
  signal, and saw `resized` after a `tui-test` resize.

In Rex (preview 27), the probe received complete capability replies:
synchronized output, Kitty keyboard flags 0, Kitty graphics, and the XTVERSION
string. An HTML capture showed a curly underline, a dotted underline and an
OSC 8 link.

Not verified in a real terminal: an OSC 52 copy reaching the system clipboard,
a Kitty placeholder image drawing visibly, and a SIGWINCH resize in Rex, whose
panes keep the PTY at 80×24. Tests cover the bytes each one writes.

Native CI: [run 47083645980](https://github.com/glvent/canopy/actions/runs/47083645980)
passed all 12 jobs (Windows, Linux and macOS × Nim 2.2.0 and 2.2.10 × ARC and
ORC) and the benchmark job on 2026-12-03, including the Windows runtime tests.
Its first two runs found two Windows-only defects, both fixed: the parallel
test runner's log redirection never reached a shell, and the README test
compared CRLF checkouts byte for byte. `release.yml` runs the same matrix again
on the `v0.2.0` tag before it drafts the release.

## Package matrix

Each local combination ran all 22 `tests/**/test_*.nim` files and compiled all
six examples. Platform-specific tests execute only on their matching OS; the
Windows test's non-Windows branch does not count as Windows validation.

| Host | Nim | ARC | ORC |
|---|---|---|---|
| macOS 27.0, Apple M4 arm64 | 2.2.0 | pass | pass |
| macOS 27.0, Apple M4 arm64 | 2.2.10 | pass | pass |
| Linux arm64, `nimlang/nim:2.2.0` container | 2.2.0 | pass | pass |
| Linux arm64, `nimlang/nim:2.2.10` container | 2.2.10 | pass | pass |

Reproduce from the repository root with the selected Nim on `PATH`:

```sh
nim r --mm:arc tools/tester.nim
nim r --mm:arc tools/tester.nim examples
nim r --mm:orc tools/tester.nim
nim r --mm:orc tools/tester.nim examples
```

The runner prints its actual compiler version and memory manager. Each child
compilation uses an explicit matching manager and a separate version/manager
output and cache directory. Project configuration no longer overrides `--mm`.
The minimum-version macOS compiler was bootstrapped from official Nim 2.2.0
source with its bundled C build script. Linux runs used real Linux containers
with writable build directories and a read-only source mount.

Local logs are `build/final-macos-{220,2210}-{arc,orc}.log` and
`build/final-linux-{220,2210}.log`. All eight matrix combinations exited
successfully. Build artifacts and logs are intentionally
not part of the package.

## Native terminal and examples

`test_ansi`, `test_input`, and `test_pty` cover native mode restoration,
partial-init rollback, output errors, cursor queries without losing adjacent
input, resize, fragmented input, escape timeout and EOF on macOS/Linux.
Terminal tests additionally check failed draw/flush/cursor/callback recovery,
unchanged frames, inline insertion and uint64 frame-counter wrapping.

The final macOS binaries were also launched in fresh 80x24 pseudo-terminals:
keyboard with `q` and Ctrl-C, dashboard with Down/`q` and Ctrl-C, and inline
output to completion. All five exited zero and restored native modes and cursor
visibility; fullscreen examples also left the alternate screen. A harness
answered terminal cursor queries and enforced a five-second deadline. macOS's
kernel-owned `PENDIN` normalization was excluded from mode comparison.

The ARC and ORC gallery outputs matched byte-for-byte. Dashboard snapshot and
custom-widget/backend examples ran successfully. The custom backend reported
12 total changed cells across two identical frames, confirming no updates on
the second frame. Gallery/benchmark workloads and recorded timings are in
[benchmarks/README.md](../../benchmarks/README.md).

## Windows boundary

Nim 2.2.0 and 2.2.10, ARC and ORC, successfully generated Windows amd64 C for
`test_windows.nim` and all six examples. Imported Win32 member spellings were
inspected in generated C. This is neither a C compile/link nor a Windows run.
The console tests allocate/open a real console, validate modes and rollback,
and inject a key through `WriteConsoleInputW`; all four subsequent Windows CI jobs ran these tests successfully. See [Windows validation](windows.md).

## Independent references and release artifacts

- The locked base Rust reference passes `cargo fmt --check` and
  `cargo check --locked`. Two isolated regenerations matched each other and
  every saved base fixture plus the 1,890-case basic-widget matrix byte-for-byte.
  The 18 base layout cases reproduced; separately recorded randomized layout
  alternatives remain unchanged.
- The 204-case terminal oracle regenerated byte-for-byte and all 732 snapshots
  matched. Calendar dimensions independently reproduced all 384 literal cases.
  Every extended fixture suite passes in the package matrix; generator and
  provenance details are in [reference generation](../reference.md).
- `nimble check` passes. An offline install into a fresh isolated Nimble package
  directory succeeds. A consumer built with user/parent/project configurations
  disabled imports the installed rendering and input modules and renders
  successfully. Installed sources include `canopy/THIRD_PARTY_NOTICES.txt`;
  runtime and normal tests need no Rust or Python.
- `nimble docs` generates the rendering-module API and the explicitly separate
  input API under `build/docs`. Guide, migration, backend/input documentation,
  API inventory and parity checklist are checked in.
- Release-mode ARC and ORC benchmark workloads complete with matching checksum
  `90160057`. Timings are recorded as local measurements without a comparative
  performance claim.

Implementation is complete against the audited stable API target. Native Windows CI has since satisfied the runtime gate.
