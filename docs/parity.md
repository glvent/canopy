# Ratatui 0.30.2 parity

Status: **Development release. Implementation and native CI validation are complete for the audited target.**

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
| Optional input | complete | incremental Unicode/escape/paste/mouse/focus/enhanced-key parsing; blocking/timed/EOF/resize PTY checks; cleanup and partial-init failure tests, injected Windows console keys; press, click and wheel helpers, a reply queue for terminal query answers, a `Waker` that ends a blocked poll from another thread, Kitty key repeat and release events (`keyEvents`) and an opt-in SIGWINCH handler (`enableResizeSignal`) (Canopy extensions) | Windows mouse, paste and resize records lack native integration coverage; on Windows a wake is noticed within 50 ms rather than at once |
| Terminal capability queries (Canopy extension) | native | `test_capabilities` checks the query bytes, each reply form, a full query over pipes with keys kept in order, and the timeout path; `test_input` checks reply framing | not a Ratatui parity claim; which replies arrive depends on the emulator |
| Kitty graphics commands (Canopy extension) | native | `test_graphics` checks the transmit keys, 4096-byte chunking, deletion, the placeholder style and id validation | not a Ratatui parity claim; the builders do no I/O, and only terminals with Kitty Unicode placeholders show the images |
| Cursor shape, window title, clipboard and raw writes (Canopy extension) | native | `test_ansi` checks the DECSCUSR, XTWINOPS, OSC 2 and OSC 52 bytes and their reset in `restore`; `test_terminal` checks forwarding and backends without them | not a Ratatui parity claim; crossterm has the cursor shape and title as commands, and terminals may refuse OSC 52 |
| Underline styles and hyperlinks (Canopy extension) | native | `test_ansi` checks the exact `4:n` and OSC 8 bytes, with each option off; `test_foundation` checks patching, interning, rejection of control bytes and JSON | not a Ratatui parity claim; curly underlines and OSC 8 depend on the emulator |
| ANSI output efficiency, synchronized output and color depth (Canopy extension) | native | exact byte tests for cursor/SGR elision, DEC 2026 bracketing, downsampling and environment detection | not a Ratatui parity claim; terminal rendering of mode 2026 is emulator-dependent |
| Text wrapping and paragraph measurement (Canopy extension) | native | `test_wrap` checks over seeded random text that `wrappedHeight`, `wrap`, `lineCount` and the rows `Paragraph.render` fills agree | upstream marks `line_count`/`line_width` unstable; not a parity claim |
| Scroll state (Canopy extension) | native | `test_scroll` checks clamping, follow, `reveal`, the scrollbar thumb at both ends, and that `visibleSlices` and `itemAt` agree over seeded random item heights | not a Ratatui parity claim; `List` and `Table` keep their upstream offsets |
| Pills and key hints (Canopy extension) | native | `test_pill` checks square, round, custom and missing-fill caps, and key-hint spans and styles | not a Ratatui parity claim; round-cap glyphs need font support the library cannot detect |
| Filled blocks (Canopy extension) | native | `test_block` checks body, edge, title and border-style colors | not a Ratatui parity claim; unfilled blocks keep the upstream matrix |
| TextArea soft wrap (Canopy extension) | native | `test_text_controls` checks that `visualRows` covers every byte in order, and checks wrapped rendering, row movement with a kept column, scrolling, clicks and selection | not a Ratatui parity claim; rows come from the Paragraph wrapper without trimming |
| Optional interaction layer (Canopy extension) | native | focus/keymap/routing/editing/control tests, hover under occlusion and modals, POSIX PTY and native Windows console tests; see [interaction validation](validation/interaction.md) | not a Ratatui parity claim; Windows coverage is console key records only |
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
