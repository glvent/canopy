# Ratatui 0.30.2 parity

Status: **Version 0.2.0 declares stable parity with Ratatui 0.30.2 for the audited target.** Implementation and native CI validation are complete; the evidence limits below still apply, and Canopy extensions are outside the parity claim. See the [0.2.0 release checks](validation/README.md#020-release-checks).

Gates: [milestones](planning/milestones.md). Contracts: [interfaces](interfaces.md). Every stable operation is mapped in the [upstream inventory](planning/upstream-inventory.md); [API adaptations](planning/api-gaps.md) distinguish Nim equivalents from exclusions. The [validation record](validation/README.md) separates executed checks from configured CI.

| Area | Implementation | Exact compatibility evidence | Remaining acceptance |
| --- | --- | --- | --- |
| Geometry/style/text/buffer | complete | `test_foundation`, `test_reference`, `test_public_api`: complete cells/styles/diffs, clipping, wide overwrite, geometry, JSON, constructors | no known implementation gap |
| Unicode 17 | complete, native checked-in tables | all 766 official grapheme cases; 36,001 width cases; invalid UTF-8 and contextual clipping tests | finite sequence coverage |
| Layout/solver/cache | complete native Cassowary | 391 upstream examples, 2,000 systematic cases, 18 base reference cases; all constraints and seven flex modes | tied upstream solutions described below |
| Terminal/viewports | complete | 204 upstream cases / 732 full snapshots; fullscreen/fixed/inline, insertion, scrollback, clear, resize, cursor, manual/apply-buffer APIs; native transactional failure tests | actual terminal emulation remains platform-dependent |
| Backends | native ANSI/VT, POSIX and Windows; deterministic TestBackend | ANSI bytes and errors; real macOS/Linux PTYs; native Windows console lifecycle and rollback tests | emulator rendering varies |
| Block and symbols | complete | 3,744 border, 864 title, 336 shadow cases; 991 symbol values and 53,067 merge combinations | finite configuration coverage |
| Paragraph/List/Table | complete | 648/360/420 matrix cases plus base fixtures; complete cells and resulting selections/offsets | upstream clipping quirk retained below |
| Remaining widgets | complete | 1,890 configurations for Tabs/Gauges/BarChart/Sparkline/Scrollbar/Monthly/Logo/Mascot; Clear/Fill base fixtures; 277 Canvas and 230 Chart cases; 384 calendar metrics | finite configuration coverage |
| Colors and supporting APIs | complete | 31,347 exact HSL/HSLuv RGB conversions plus five packed colors; style/theme JSON and public-construction tests; typed `ThemeColors` with JSON and `controlTheme` (Canopy extension) | local-date helper is tested as an API mapping, not a fixed-date oracle |
| Optional input | complete | incremental Unicode/escape/paste/mouse/focus/enhanced-key parsing; blocking/timed/EOF/resize PTY checks; cleanup and partial-init failure tests; injected Windows console keys, VT mouse and paste sequences in key records, and focus, key-up and buffer-size records; press, click and wheel helpers, a reply queue for terminal query answers, a `Waker` that ends a blocked poll from another thread, Kitty key repeat and release events (`keyEvents`) and an opt-in SIGWINCH handler (`enableResizeSignal`) (Canopy extensions) | Windows input is tested with injected console records, not a live terminal; a classic Windows console's height-only resize is noticed within 50 ms |
| Terminal capability queries (Canopy extension) | native | `test_capabilities` checks the query bytes, each reply form, a full query over pipes with keys kept in order, and the timeout path; `test_input` checks reply framing | not a Ratatui parity claim; which replies arrive depends on the emulator |
| Kitty graphics commands (Canopy extension) | native | `test_graphics` checks the transmit keys, 4096-byte chunking, multi-row placement, re-placement, deletion, the placeholder style and cells, the diacritics table and id validation | not a Ratatui parity claim; the builders do no I/O, and only terminals with Kitty Unicode placeholders show the images |
| Image widget (Canopy extension) | native | `test_image` checks half-block colors, transparency and scaling, sampling within the pixels at every small size, Kitty placeholder cells, the single upload, re-placement on resize, release, the cell size from the window and the protocol choice | not a Ratatui parity claim; Ratatui has no image widget (ratatui-image is a separate crate), and Canopy decodes no image formats |
| Cursor shape, window title, clipboard and raw writes (Canopy extension) | native | `test_ansi` checks the DECSCUSR, XTWINOPS, OSC 2 and OSC 52 bytes and their reset in `restore`; `test_terminal` checks forwarding and backends without them | not a Ratatui parity claim; crossterm has the cursor shape and title as commands, and terminals may refuse OSC 52 |
| App step object (Canopy extension) | native | `test_app` checks the merged poll timeout, the animator advance to the poll time, `Wake` filtering, end of input and drawing through a fake source and clock | not a Ratatui parity claim; Ratatui leaves the loop to applications, and so does `App`, which runs one step at a time |
| Scripted input and buffer text helpers (Canopy extension) | native | `test_scripted` checks the virtual clock, event scheduling, key, text, click and wait helpers, end of script, stall detection, the mouse and paste constructors and `rowText`, `rows` and `findText` on wide clusters | not a Ratatui parity claim; Ratatui tests render through `TestBackend` without an input source |
| Underline styles and hyperlinks (Canopy extension) | native | `test_ansi` checks the exact `4:n` and OSC 8 bytes, with each option off; `test_foundation` checks patching, interning, rejection of control bytes and JSON | not a Ratatui parity claim; curly underlines and OSC 8 depend on the emulator |
| ANSI output efficiency, synchronized output and color depth (Canopy extension) | native | exact byte tests for cursor/SGR elision, DEC 2026 bracketing, downsampling and environment detection | not a Ratatui parity claim; terminal rendering of mode 2026 is emulator-dependent |
| Text wrapping and paragraph measurement (Canopy extension) | native | `test_wrap` checks over seeded random text that `wrappedHeight`, `wrap`, `lineCount` and the rows `Paragraph.render` fills agree | upstream marks `line_count`/`line_width` unstable; not a parity claim |
| Scroll state (Canopy extension) | native | `test_scroll` checks clamping, follow, `reveal`, the scrollbar thumb at both ends, and that `visibleSlices` and `itemAt` agree over seeded random item heights | not a Ratatui parity claim; `List` and `Table` keep their upstream offsets |
| Pills and key hints (Canopy extension) | native | `test_pill` checks square, round, custom and missing-fill caps, and key-hint spans and styles | not a Ratatui parity claim; round-cap glyphs need font support the library cannot detect |
| Filled blocks (Canopy extension) | native | `test_block` checks body, edge, title and border-style colors | not a Ratatui parity claim; unfilled blocks keep the upstream matrix |
| TextArea soft wrap (Canopy extension) | native | `test_text_controls` checks that `visualRows` covers every byte in order, and checks wrapped rendering, row movement with a kept column, scrolling, clicks and selection | not a Ratatui parity claim; rows come from the Paragraph wrapper without trimming |
| Checkbox and radio group (Canopy extension) | native | `test_choice_controls` checks rendering, Space and arrow keys, clicks, releases outside, the disabled state and sizes; `test_keymap` checks the new contexts do not conflict with `list` and `focus` | not a Ratatui parity claim |
| Menu and select (Canopy extension) | native | `test_menu` checks placement below, above and at the right edge, disabled items, keys, press-then-release activation, context-menu release, dismissal and focus return, and the select's closed and open behavior | not a Ratatui parity claim |
| Split pane and toasts (Canopy extension) | native | `test_split_toast` checks pane clamping, divider rendering, keys, dragging and the disabled state, and toast limits, expiry, `msLeft`, replacement by ID, dismissal, stacking at every corner, boxes, wrapping and `layout`; `test_showcase_harness` drives both on the Controls page | not a Ratatui parity claim |
| Render seams (Canopy extension) | native | `test_blending` checks palette resolution, blend rounding over every alpha, WCAG luminance and contrast, hex parsing, style alpha through builders, patch and JSON, compositing including veils and Kitty placeholders, and `blit`/`blitIf` clipping, wide graphemes and blending; `test_frame_hooks` checks off-screen surfaces and hook order, extra passes and removal in `draw` and `drawInteractive`; `test_measure` and `test_scroll` check the measure contract and the horizontal axis; `test_showcase_harness` checks the alpha ramp | not a Ratatui parity claim; a style without alpha renders exactly as before |
| Runtime seams (Canopy extension) | native | `test_ansi` and `test_input` check the sink backend and fed input byte for byte, the 25 ms and 250 ms timeouts and the lifecycle signals; `test_opentui_parser` replays OpenTUI's 663-row stdin-parser fixture, `test_opentui_paste` its paste fixture and `test_opentui_tick` its animation-tick fixture; `test_terminal_state` checks reply decoding against the theme-mode fixture; `test_app_runtime` checks timers, ticks, queries, `suspend` and signals through `App`; `test_ext_smoke` and the `ext` CI job build the bundled C | not a Ratatui parity claim; 42 parser rows differ from OpenTUI on purpose, listed in `tools/opentui/README.md` |
| Selection (Canopy extension) | native | `test_selection` and the showcase harness | host helpers depend on the desktop session |
| Split footer (Canopy extension) | native | `test_split_footer` | capture is process-wide |
| ScrollBox (Canopy extension) | native | `test_scrollbox` and the agent harness | the caller schedules held-arrow repeats |
| Key sequences (Canopy extension) | native | `test_sequences` and the showcase harness | printable keys depend on terminal encoding |
| Terminal protocols (Canopy extension) | native | `test_protocols` checks packets, mode cleanup, report digests and shared OpenTUI flags | capability inference differs across terminals |
| Recording backend (Canopy extension) | native | `test_recording` checks frames, clears, cursors, sink bytes, pausing, replay into a resized backend, SVG colors, attributes and escaping, asciicast lines and JSON round trips, and `App.record` on the scripted clock; `test_showcase_harness` drives the Recorder page and the agent PTY test checks a `--record` asciicast | not a Ratatui parity claim; scrolling is not rebuilt in recorded screens |
| Optional interaction layer (Canopy extension) | native | focus/keymap/routing/editing/control tests, hover under occlusion and modals, POSIX PTY and native Windows console tests; see [interaction validation](validation/interaction.md) | not a Ratatui parity claim; Windows coverage is injected console records only |
| Optional animation (Canopy extension) | native toolkit | deterministic tween/easing/spring/scheduling/ownership tests; spinner frames and wake times; poll-timeout merging; complete-cell transition tests; see [animation validation](validation/animation.md) | outside Ratatui parity |
| Documentation/examples/package | complete | generated API docs, guide/migration, all-in-one interactive showcase compiled in CI and PTY smoke-tested, isolated Nimble consumer, recorded benchmarks | CI compiles the showcase on all three platforms |

All comparisons use independently generated pinned upstream results. Runtime and ordinary tests use Nim only. Generator commands, versions and limitations are in [reference generation](reference.md).

## Known upstream behavior and evidence limits

- Kasuari's randomized row ordering can choose different tied optima. Five systematic inputs admit only alternatives observed in fresh locked upstream processes; arbitrary equivalent solutions are not accepted. See [layout validation](../tools/layout/README.md).
- Paragraph's wrapped mixed-width words can write one cell past the widget area while staying in the backing buffer. The reference cases preserve that behavior. Monthly's row check compares absolute `y` with buffer height, and BarChart group-label styling can extend below its widget area. These are pinned upstream behaviors, not silent native differences.
- Full-height inline insertion uses the same single-row VT scrolling region as upstream Crossterm. Some terminal emulators do not support that region. The logical TestBackend result is exact; font and emulator behavior is outside logical-cell parity.
- The Rust TestBackend panics for clearing one particular zero-height inline viewport at screen bottom. Its oracle excludes that panic sequence while covering zero-height draw, insertion and resize. Canopy clips the clear safely.
- Symbol values and the enumerated merge table are exhaustive for their finite inputs. Layouts, text sequences, floating-point drawing, styles and widget combinations are sampled. Non-finite Canvas/Chart JSON limits are documented in [chart validation](../tools/chart/README.md).
- All four Windows CI combinations ran the native suites and compiled the showcase. See [Windows validation](validation/windows.md).

Rust adapters map to native backend capabilities. Rust ABI/integrations, experimental APIs, embedded no_std and third-party widgets are excluded by the accepted plan.

## Markdown

| Feature | Coverage |
|---|---|
| Markdown | Streaming Markdown, task lists, tables, math, HTML5 references and OSC 8 links. Tests compare 159 terminal frames from 110 documents, seven task cases and fresh parsing against streaming for 870 inputs. HTML equivalence is unverified. |

## Syntax highlighting

| Feature | Coverage |
|---|---|
| Syntax highlighting | Code, line number gutters, Nim, shell and JSON lexers, and an optional tree-sitter runtime. The companion package under tools/grammars prepares 14 languages from pinned revisions. The query evaluator supports common equality, membership and anchored character tests. It does not implement arbitrary regular expressions or local binding analysis. |

## Diff and TextTable

| Feature | Coverage |
|---|---|
| Diff and TextTable | Unified and split diff views, Myers edit scripts, wrapped text grids and TSV copying. The parser displays the first patch. Myers bounds trace memory by rejecting edit distances over 4096. Intraline emphasis covers the changed middle between equal prefix and suffix graphemes. |

## Editor annotations

| Feature | Coverage |
|---|---|
| Editor annotations | Moving extmarks, virtual text, linked and highlighted text areas, gutters and UTF-16 limits. Virtual text overlays existing cells and never changes document offsets. Replacing the full document clears extmarks. The UTF-16 limit is independent of maxGraphemes. |

## Flexbox

| Feature | Coverage |
|---|---|
| Flexbox | Flex and list layout, measured leaves, cached rectangles and z-ordered focus layers. Twenty pinned Yoga cases cover flat flex, distribution and alignment. The solver does not infer all intrinsic sizes of nested containers. Scroll overflow preserves child geometry for a caller-owned viewport. |

## Small widgets

| Feature | Coverage |
|---|---|
| Small widgets | Half-cell sliders, scrolling tabs, BigText, FIGlet input and Model 2 QR generation. The FIGlet reader loads the 95 printable ASCII glyphs at full width. QR supports numeric, alphanumeric, UTF-8 byte and Shift JIS Kanji encoding with ECI. It does not implement structured append or FNC1. |

## Buffer effects

| Feature | Coverage |
|---|---|
| Buffer effects | Fourteen color matrices and still and animated effects with channel targets, masks and a shared clock. The matrix input is RGBA. Terminal colors are opaque RGB, so the output alpha is only available from transform. The animated filters are native Canopy interpretations. Numerical equivalence to every upstream filter is unverified. |
