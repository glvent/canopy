# Canopy implementation checklist

Target: Ratatui 0.30.2; minimum Nim 2.2.0; native Nim runtime, optional input.

Milestones are gates, not claims of parity. Check a box only after its acceptance checks pass. `parity.md` records coverage and remaining gaps.

## 1. Compatibility foundation
- [x] Save plan, checklist, and shared interface contracts.
- [x] Package, licensing, documentation skeleton and CI.
- [x] Pinned Rust reference, lockfile, reproducible complete-cell fixtures.
- [x] Geometry, style/reset/JSON, text, buffer/clipping/diff.
- [x] Native Unicode segmentation/width with pinned tables and notices.
- [x] Foundation tests pass with ARC and ORC.

## 2. Layout and terminals
- [x] Constraint solver, all constraints/flex/spacing/margins/spacers/cache.
- [x] Exact layout fixtures including conflicts, overflow and rounding (upstream randomized alternatives retained; see `../tools/layout/README.md`).
- [x] Transactional double buffering, cursor, resize, clear/invalidation.
- [x] Test and ANSI backends, native POSIX/Windows lifecycle and scrolling implementation.
- [x] Fullscreen/fixed/inline viewports and insertion above; 204-case upstream oracle.
- [x] Lifecycle/failure checks on macOS/Linux; runnable keyboard example.
- [x] Execute Windows lifecycle and failure checks.

## 3. Widgets and supporting features
- [x] Block, Paragraph, List, Table, Tabs.
- [x] Gauge, LineGauge, BarChart, Sparkline, Scrollbar, Clear, Fill.
- [x] Chart, Canvas/shapes/markers, calendar, RatatuiLogo, Mascot.
- [x] Supporting state/configuration, symbols, styling and construction helpers.
- [x] Exact cell/style/state fixtures and edge cases for each widget.

## 4. Input, documentation and release
- [x] Optional incremental keyboard/mouse/resize/focus/paste input and capabilities.
- [x] Blocking/timed input; fragmented UTF-8 and escape tests.
- [x] API/migration documentation and complete examples/gallery.
- [x] Benchmarks recorded; Nim-only installation and test checks.
- [x] Configure macOS/Linux/Windows, Nim 2.2.0/2.2.10, ARC/ORC CI.
- [x] Execute macOS/Linux tests and compile examples with both Nim versions and managers.
- [x] Every stable upstream public operation mapped; evidence and limits recorded in parity matrix.
- [x] Run the Windows tests and compile the showcase with both Nim versions and managers.
- [x] Declare stable parity for a release.

The [Windows runtime gate](../validation/windows.md) passed. Version 0.2.0 declares stable parity for
the audited target; `release.yml` repeats the full CI matrix on its `v0.2.0` tag before it drafts
the release. See the [0.2.0 release checks](../validation/README.md#020-release-checks).

## Ownership
- Lead: package, geometry, style, text, buffer, umbrella exports, terminal integration, documentation, CI, final validation.
- Unicode worker: `src/canopy/internal/unicode/`, `src/canopy/core/text/unicode.nim`, Unicode generation assets/tests/notices.
- Layout worker: `src/canopy/core/layout/index.nim`, `src/canopy/internal/layout/solver.nim`, layout tests.
- Reference worker: `tools/reference/`, `tests/fixtures/`, `tests/reference/test_reference.nim`, `docs/reference.md`, `docs/planning/upstream-inventory.md`.

Workers own only assigned paths. Reassignment is recorded here or in the worker message; shared API changes go through lead.

### Second assignments
- Unicode worker: Paragraph/reflow, List, Table/shared selection state and their compatibility tests.
- Layout worker: Canvas/Chart, shape data and compatibility tests.
- Reference worker: ANSI/POSIX/Windows backend, optional input, lifecycle/input platform tests and their documentation. Reference generator handed back to lead; Unicode worker owns `tests/reference/test_reference.nim` while completing text-widget adapters.

### Gate evidence
- Foundation: Nim 2.2.10 ARC + ORC; official Unicode17 766 grapheme and 36,001 width cases; complete-cell reference adapters.
- Layout: ARC + ORC; 391 upstream cases + 2,000 systematic cases + 18 reference cases. Five degenerate inputs have multiple upstream outputs due to randomized solver ordering. Native outputs occur among locked upstream outputs; sampled alternatives retained explicitly.
- Terminal: 204 upstream cases / 732 snapshots plus transactional errors and counter wrapping; native ANSI/input/PTY suites pass on macOS/Linux. Native Windows lifecycle and input tests passed in all four CI combinations.
- Widgets: all 17 built-ins, state and supporting symbols have exact reference coverage. Final public-API audit added newline construction, ScrollbarSet interoperability, palette conversions, calendar dimensions and terminal apply-buffer APIs.
- Release: six examples, isolated Nimble installation/consumer, API docs and benchmarks are delivered. [Validation record](../validation/README.md) lists actual platform/compiler checks; [parity](../parity.md) records limits.

### Final assignments and handoff
- Unicode worker: Block/shadows/symbols, stable API audit, palette conversions and calendar metric regression cases; reviewed and integrated by lead.
- Layout worker: deterministic gallery and native benchmark workloads; reviewed and integrated by lead.
- Reference worker: 204-case terminal oracle and independent reproduction; reviewed and integrated by lead.
- Windows worker: native console mode/rollback/injected-key tests and explicit validation boundary; reviewed by lead.
- All runtime and public API ownership returns to lead after handoff. No workers edit shared files concurrently.
## Canopy animation extension

- [x] Contracts, easing, typed interpolation and tweens.
- [x] Monotonic scheduling, lifecycle/events, repetition, timelines and analytical springs.
- [x] Clipped Unicode-safe buffer transitions and shared reduced motion.
- [x] Interactive animation gallery, dashboard integration and separate API docs.
- [x] Native compiler/ARC/ORC matrix, PTY controls, recovery checks and measured benchmarks.
- [x] Run the animation suites on Windows with both Nim versions and managers.

See [animation contracts](../animation.md) and the [executed validation record](../validation/animation.md).

## Canopy interaction extension

- [x] Contracts: identity, frame registration, focus, modals, routing, keymaps and text units.
- [x] Focus manager, scopes, modal stack, hit testing and pointer capture.
- [x] Configurable keymaps with contexts, override layers and legacy-encoding normalization.
- [x] Unicode-aware editing model, `TextInput` and `TextArea` with undo, selection and paste.
- [x] Forms with validation timing, command palette, tree view and dialogs.
- [x] Showcase Controls page, API docs, benchmarks, POSIX PTY and tmux checks.
- [x] Native Windows console acceptance: CI run 43134278516 passed on `windows-latest`.

See [interaction contracts](../interaction.md) and the [executed validation record](../validation/interaction.md).

## Canopy waker follow-up

- [x] Wake Windows polls at once: wait on the console handle and an event object with
  `WaitForMultipleObjects` instead of checking the waker's flag every 50 ms. CI run
  47929205387 passed on `windows-latest`.

## Canopy roadmap 12: render seams

- [x] Color math, the terminal palette and hex colors with alpha.
- [x] `Style.fgAlpha`/`bgAlpha`, composited when written; JSON keys.
- [x] `blit`, `blitIf` and off-screen frames.
- [x] The `measure` contract, frame hooks and horizontal scrolling.
- [x] `rowText`, `rows` and `findText` in the buffer module.
- [x] Green 12-job CI run recorded: run 47997382859 passed the 12 test jobs and benchmarks, and API docs run 47997382899 passed.

## Canopy roadmap 13: runtime seams

- [x] Sink output for `AnsiBackend` and fed bytes for `Input`.
- [x] Reply timeouts, `TerminalState` and `App.query`.
- [x] `App` timers and ticks on the scripted clock; `ScriptedInput.drag`, `scroll` and `report`.
- [x] Lifecycle signals, suspend and resume, and `App.suspend`.
- [x] OpenTUI stdin-parser, paste, theme-mode and animation-tick fixtures with their importer.
- [x] Vendored-C policy, the smoke ext module and the `ext` CI job.
- [x] Green CI run recorded: run 48011860836 passed the 12 test jobs, the 6 ext jobs and benchmarks, and API docs run 48011860824 passed.

## Canopy roadmap 14: recording

- [x] `RecordingTerminal` records frames, clears, cursors, draw times and sink bytes.
- [x] `App.record` records events on the event source's clock; `paused` keeps nothing.
- [x] Replay, `frameBuffer`, frame stats, SVG, asciicast v2 and JSON.
- [x] Showcase Recorder page and Canopy Agent `--record`.
- [x] Recording overhead and export benchmarks.
- [x] Green CI run recorded: run 48044477777 passed the 12 test jobs, the 6 ext jobs and benchmarks, and API docs run 48044477896 passed.

## Canopy roadmap 15 — terminal protocols

- [x] Extended probes, theme refresh, notification selection and pointer restoration.
- [x] Status and resume packets, SHA-256 vectors and multiplexer framing.
- [x] Import 209 terminal streams and verify 44 shared capability assertions.
- [ ] Verify native platform CI and record run IDs.

## Canopy roadmap 16 — key sequences

- [x] Sequence resolution, layer priority, focus scopes, counts and timed prefixes.
- [x] Command line aliases, completion and argument counts.
- [x] Pending hints and completion in the showcase harness.
- [ ] Verify native platform CI and record run IDs.

## Canopy roadmap 17 — scrolling

- [x] Two-axis child culling, anchoring, sticky edges and nested wheel handling.
- [x] Agent transcript migration and both OpenTUI scroll machines on both axes.
- [ ] Verify native platform CI and record run IDs.

## Canopy roadmap 18 — split footer

- [x] Styled scrollback, footer resize, stable row commits and exit cleanup.
- [x] Bounded output capture and a local Agent --split session.
- [ ] Exercise captured standard handles on native Windows and run the CI matrix.

## Canopy roadmap 19 — selection

- [x] Frame registration, selection gestures and logical copy across wraps and scrolling.
- [x] Clipboard routing and a showcase copy check with TestBackend.
- [x] OpenTUI selection machine and ten text corpus ranges.
- [ ] Validate native clipboard helpers and the CI matrix before release.

## Markdown (roadmap 20)

- [x] Streaming Markdown, task lists, tables, math, HTML5 references and OSC 8 links.
- [ ] Validate on the full CI matrix before release.

## Syntax highlighting (roadmap 21)

- [x] Code, line number gutters, Nim, shell and JSON lexers, and an optional tree-sitter runtime.
- [ ] Validate on the full CI matrix before release.

## Diff and TextTable (roadmap 22)

- [x] Unified and split diff views, Myers edit scripts, wrapped text grids and TSV copying.
- [ ] Validate on the full CI matrix before release.

## Editor annotations (roadmap 23)

- [x] Moving extmarks, virtual text, linked and highlighted text areas, gutters and UTF-16 limits.
- [ ] Validate on the full CI matrix before release.

## Flexbox (roadmap 24)

- [x] Flex and list layout, measured leaves, cached rectangles and z-ordered focus layers.
- [ ] Validate on the full CI matrix before release.

## Small widgets (roadmap 25)

- [x] Half-cell sliders, scrolling tabs, BigText, FIGlet input and Model 2 QR generation.
- [ ] Validate on the full CI matrix before release.

## Buffer effects (roadmap 26)

- [x] Fourteen color matrices and still and animated effects with channel targets, masks and a shared clock.
- [ ] Validate on the full CI matrix before release.
