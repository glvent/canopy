# Changelog

All notable changes to Canopy are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- Toast kinds, replacement by ID, `dismiss`, boxed and wrapped toasts at any corner, per-kind
  styles, and `layout` for the rectangles a `ToastView` draws.

- Fourteen color matrices and still and animated effects with channel targets, masks and a shared clock.

- Half-cell sliders, scrolling tabs, BigText, FIGlet input and Model 2 QR generation.

- Flex and list layout, measured leaves, cached rectangles and z-ordered focus layers.

- Moving extmarks, virtual text, linked and highlighted text areas, gutters and UTF-16 limits.

- Unified and split diff views, Myers edit scripts, wrapped text grids and TSV copying.

- Code, line number gutters, Nim, shell and JSON lexers, and an optional tree-sitter runtime.

- Streaming Markdown, task lists, tables, math, HTML5 references and OSC 8 links.

- Logical selection, source mapping and clipboard routing for wrapped content.

- Main-screen split footer, bounded process output capture and Agent --split.

- ScrollBox with sticky edges, anchoring, wheel chaining and draggable scrollbars.

- Layered key sequences, timed prefixes, shortcut hints and colon commands.

- Terminal mode, cursor, Sixel, notification and termcap probes, live theme updates,
  pointer shape, desktop notifications, OSC 7501 and 7577 reports and multiplexer passthrough.

- Color math in `canopy/core/styling/colors`: `toRgb` resolves any color through a per-thread
  `TerminalPalette` (`terminalPalette`, `setTerminalPalette`, `resetTerminalPalette`), and
  `blend`, `luminance` and `contrastRatio` work on the result. `parseColor` reads `#rgb`,
  `#rgba`, `#rrggbb` and `#rrggbbaa`; `parseColorAlpha` also returns the alpha.
- `Style.fgAlpha` and `Style.bgAlpha`, set with `withFg(color, alpha)`, `withBg(color, alpha)`,
  `withFgAlpha` and `withBgAlpha`. A buffer blends a translucent color when the style is
  written, so backends only see opaque colors. A translucent background keeps the glyph under
  it and tints it; the foreground of a Kitty image placeholder is never blended. Style JSON
  gains the optional `fgAlpha` and `bgAlpha` keys (0..255).
- `blit` and `blitIf` copy a rectangle of one `Buffer` into another, clipped and optionally
  blended. `Offscreen` is a buffer with a `Frame` over it, for drawing away from the terminal
  and blitting the result into a frame.
- `canopy/ui/widgets/measure`: the `measure(widget, width)` contract, with `hasMeasure` and
  `measureHeight`. `Paragraph`, `List`, `Block`, `Text`, `Line` and `Span` implement it.
- Frame hooks: `addFrameHook` registers work to run under and over every frame that `draw` and
  `drawInteractive` render; an end hook can ask for one more pass. `runBeginHooks` and
  `runEndHooks` serve custom loops.
- `ScrollState` gains a horizontal axis: `xOffset`, `contentWidth`, `viewportWidth`,
  `setExtentX`, `scrollByX`, `scrollToX`, `revealX`, `maxOffsetX` and `toScrollbarStateX`.
- `terminalPaletteResolver` in `canopy/ui/animation/transitions` resolves `Fade` colors through
  the terminal palette.

- `canopy/ui/app`, an opt-in import: `App` borrows the terminal and event source inside the loop
  the application writes. `next(deadline)` polls until the earlier of that deadline and the
  animator's next frame, advances the animator to the poll time, returns `none` for `Wake` and
  sets `done` at end of input; `draw` and `drawInteractive` render through it. A source with
  `inputClock` supplies the clock, so tests run on a fake one.
- `canopy/runtime/terminal/scripted`, an opt-in import: `ScriptedInput` replays scripted keys,
  text, clicks, pastes and waits on a virtual clock, so an application loop runs in-process
  against a `TestBackend`.
- `mouseEvent` and `pasteEvent` construct events; `rowText`, `rows` and `findText` read a
  `Buffer` as the terminal shows it. `import canopy` exports these three names, so a project
  helper with the same name and signature becomes ambiguous: rename it or qualify the call.
- `Checkbox` and `RadioGroup` controls in `canopy/ui/controls/checkbox`, exported by
  `canopy/ui/controls/index`, with the `checkbox` and `radio` keymap contexts and the
  `checkbox.toggle` and `radio.select` actions.
- `Menu` and `Select` controls in `canopy/ui/controls/menu` and `select`: a modal popup or
  context menu of palette commands, placed below or above its anchor, and a dropdown select
  built on it, with the `menu` and `select` keymap contexts and the `menu.dismiss`,
  `select.open` and `select.choose` actions.
- `SplitPane` and `ToastQueue` in `canopy/ui/controls/splitpane` and `toast`: a draggable,
  keyboard-movable divider between two panes with the `split` keymap context and the
  `split.shrink` and `split.grow` actions, and timed notices whose `msLeft` feeds the poll
  deadline. The showcase Controls page and Canopy Agent use them.
- `canopy/runtime/terminal/graphics`: `transmitImage` gains `rows = 1` for placements taller
  than one row; `placeImage` re-places a transmitted image at a new size; `placeholderCell(row,
  column)` builds the placeholder symbol with Kitty's row and column diacritics
  (`PlaceholderDiacritics`, `MaxPlaceholderCells`).
- `canopy/ui/widgets/image`, an opt-in import: `Image` draws raw RGBA pixels (`RgbaImage`)
  fitted to its area, as Kitty Unicode placeholders where the terminal supports them on a
  true-color backend and as `▀` half blocks elsewhere. `ImageStore` queues the Kitty uploads a
  frame needs and `send` writes them after the draw. The showcase Widgets page shows a
  generated gradient.

- On Windows, `Waker` is a manual-reset event object, and `wakeHandle` returns it for loops
  that also wait on other handles.

- Byte-stream I/O. `initAnsiBackend(sink, size)` writes to an `OutputSink` from
  `canopy/runtime/backends/sink` instead of a file, with `sinkSize` as the terminal size, and
  `initInput(sink, size)` builds an `Input` that reads no descriptor: the owner passes bytes to
  `feed`, sizes to `resize`, and gets the mode sequences through the sink. `bufferSink` collects
  output in a string.
- Reply handling. `EscapeTimeoutMs` (25) and `SequenceTimeoutMs` (250) bound how long a lone ESC
  and an unfinished `ESC ]`, `ESC P` or `ESC _` string wait before they become keys.
  `Input.takeReplies`, `Input.write`, `wakeOnReply`, `InputParser.takeAll` and `timeout` serve
  loops that read replies between events.
- `canopy/runtime/terminal/state`, an opt-in import: `TerminalState` keeps the theme mode, the
  palette, the clipboard text and the capabilities that the terminal's replies report, with a
  `changed` set. `stateQuerySequence` builds the queries (OSC 4, 10, 11 and 52, `CSI ? 996 n`,
  the capability queries, then DA1) and `clipboardSequence` the OSC 52 write.
- `App` reads replies, timers and signals inside `next`. `app.query()` asks the terminal and
  `app.terminalState` holds the answers; a reply ends the poll and returns no event.
  `app.after(ms)` and `app.every(ms)` return a `TimerId`, `app.onTick(fps)` subscribes to a
  shared animation clock, and all of them shorten the poll deadline. `app.handleSignals()`
  restores the terminal on SIGINT, SIGTERM and SIGHUP (on Windows, on console control events),
  and stops and resumes on SIGTSTP and SIGCONT. `app.suspend(body)` hands the terminal to
  another program and takes it back. `terminal.resume()` re-initializes a restored terminal.
- `canopy/ui/timers`, an opt-in import: the `Timers` and `Ticks` tables behind those calls, for
  loops without `App`.
- `Input.enableLifecycleSignals`, `takeSignals`, `signalsHandled` and `raiseDefault`, with the
  `LifecycleSignal` enum in `events`.
- `ScriptedInput` gains `drag`, `scroll`, `report` and `takeReplies`; its virtual clock drives
  `App` timers and ticks.
- OpenTUI conformance fixtures under `tests/fixtures/opentui/` (stdin parser, paste, theme mode
  and animation ticks), imported by `tools/opentui/import.nim` from a pinned commit.
  `tools/opentui/README.md` lists the 42 parser rows where Canopy differs on purpose.
- `canopy/ext/smoke/smoke`, an opt-in import, and the vendored-C policy it proves: C sources
  live in `src/canopy/vendor/<lib>/`, only `canopy/ext/*` modules compile them, and
  `import canopy` stays Nim only. The package now installs `.c` and `.h` files, and a CI job
  builds every ext module on Linux, macOS and Windows with Nim 2.2.0 and 2.2.10.
- `canopy/runtime/backends/recording`, an opt-in import: `RecordingTerminal` wraps any backend
  and keeps each flushed frame in a `Recording`: the cells it changed, clears, the cursor, the
  draw time and, through `recordingSink` around an ANSI backend's sink, the bytes written.
  `app.record(recording)` adds the events `App.next` returns, on the event source's clock.
  `paused` stops recording without stopping output. A recording replays into any backend
  (`replay`), rebuilds any frame's screen (`frameBuffer`), reports `stats` (frames, cells
  changed, bytes, mean and slowest draw, time to first draw) and exports SVG (`toSvg`, also for
  a `Buffer`), asciicast v2 (`toAsciicast`) and JSON (`toJson`, `recordingFromJson`).
- The showcase gains a Recorder page (`8`) that records its own frames, charts them and saves
  SVG and asciicast files; Canopy Agent writes a recording with `--record FILE`.

### Changed

- `rowText`, `rows` and `findText` live in `canopy/core/rendering/buffer`; the test backend
  re-exports them. `ColorChannel` lives in `canopy/core/styling/colors`; the animation module
  re-exports it.
- `withFg(color)` and `withBg(color)` clear the alpha of the color they replace.
- On Windows, `poll` waits on the console and an attached waker together, so a wake ends the
  wait at once instead of within 50 ms. Console records without a character, such as focus,
  key-up and modifier records, no longer block a poll or end a timed one early, and `poll`
  compares the console size as soon as a buffer-size record arrives. While `mouseCapture` is
  on, the console's quick-edit mode is off, so clicks reach the application; `restore` turns
  it back on.
- `nimble docs` builds one tree under `build/docs` with a landing page, every opt-in module
  and an index of all of them, and fails on any documentation warning. A docs workflow
  builds it on every push and publishes `main` to https://glvent.github.io/canopy/.
- `standardKeymap` gains the `checkbox`, `radio`, `select`, `menu` and `split` contexts. A custom
  keymap that reuses those context names should check them with `conflicts`.

- The input parser follows OpenTUI's stdin parser for the cases its fixture covers: 8-bit and
  control keys, `modifyOtherKeys`, SS3 keys, X10 mouse, invalid codepoints and split sequences.
  An unfinished `ESC ]`, `ESC P` or `ESC _` string now times out after 250 ms instead of
  waiting for its terminator forever.
- `App.next` returns none for a poll that only brought terminal replies or signals.

## [0.2.0] - 2026-12-03

0.2.0 declares stable parity with Ratatui 0.30.2's audited stable API. It has five API breaks,
each marked **Breaking** under Changed with its migration. Everything else is additive:
Ratatui-equivalent code renders the same cells and writes the same bytes as 0.1.0.

### Added

Text and widgets:

- `canopy/core/text/wrap`, exported by `canopy`: the word wrapper Paragraph
  uses, as `wrappedRows`, `wrapLine`, `wrap`, `wrappedHeight` and `toLine`.
  Each `WrappedLine` records the source grapheme index of its first cell in
  `start`.
- `graphemeBounds` in `canopy/core/text/unicode` yields each grapheme cluster's byte range
  without building a string per cluster, and `wrapLine` takes `maxRows` to stop early.
- `Paragraph.lineCount(width)` and `Paragraph.lineWidth`, with
  `Block.horizontalSpace` and `Block.verticalSpace`, measure a paragraph with
  the same wrapping its `render` uses.
- `canopy/ui/widgets/scroll`: `ScrollState` with `setExtent`, `scrollBy`, `scrollTo`,
  `scrollToEnd`, `reveal` and `toScrollbarState`, plus `visibleSlices` and `itemAt` for items
  of varying height. `TreeView` and `Palette` use `reveal` to keep the selection visible.
- `canopy/ui/widgets/pill`, exported by `canopy`: `pill(text, style, caps)` and
  `keyHints(hints, keyStyle, textStyle, caps)` build pill spans, with `SquareCaps`, `RoundCaps`
  and `leftCap`/`rightCap` for other runs. The showcase and Canopy Agent use them in place of
  their own copies.
- `ThemeColors` in `canopy/core/styling/theme`: typed color roles (background, surface, raised
  surface, border, text, muted, faint, accent, success, warning, error, info) with
  `defaultThemeColors`, `toJson`, `themeColorsFromJson`, `loadThemeColors` and
  `saveThemeColors`. `controlTheme(colors)` in `canopy/ui/controls` derives a `ControlTheme`;
  `defaultTheme()` is unchanged. The showcase and Canopy Agent each keep their palette in one
  `ThemeColors` value.
- `Terminal.beginFrame` autoresizes, clears the current buffer and returns a `Frame`: the start
  of `draw`, for loops that render and then commit with `applyBufferWithCursor`.
  `drawInteractive` starts its passes with it.

Interaction and animation:

- `TextArea.withWrap` soft-wraps long lines at word boundaries. Up and Down move by visual row,
  clicks and the wheel follow rows, and `TextAreaState.wrappedLineCount(width)` measures the
  rows. The editor gains `visualRows`, `rowOf`, `moveRows` and `posAtRow`, and `columnOf` and
  `colAtColumn` take an optional row start. Canopy Agent's prompt box wraps.
- Event helpers in `canopy/runtime/terminal/events`: `clickPosition(event, button)` and
  `wheel(event, area)`, with `isPress` and `mousePosition` moved there from the interaction
  layer, which still exports them. The showcase and Canopy Agent drop their own copies.
- Hover: `FocusManager` records the pointer in `route` (or `trackPointer`) and answers
  `pointer`, `hovered(fm, id)` and `hovered(fm, area)`; while a modal is open only its own
  areas count. `Button` takes the new `ControlTheme.hovered` style when hovered. The showcase
  and Canopy Agent drop their global `hoverPoint`.
- Spinners in `canopy/ui/animation`: `frameAt(frames, elapsed, interval)`, the `Spinner` type
  with `frame` and `wakeIn`, and `BrailleSpinner` and `OrbitSpinner`, which show a still glyph
  under reduced motion. The caller passes the time. The showcase Jobs page shows a spinner on
  running jobs, and Canopy Agent drops its frame tables.
- `earliest(a, b)`, `earliest(timeouts)` and `Animator.pollTimeout(now, other)` in
  `canopy/ui/animation` merge poll deadlines, treating negative values as none, and round the
  animator's next wake up to milliseconds. Both examples drop their `wakeWithin` helpers.

Terminal:

- `canopy/runtime/terminal/waker`, exported with the input module: a `Waker` that ends a
  blocked `Input.poll` from another thread or a POSIX signal handler. `attach` it to an input;
  `wake` makes `poll` return a `Wake` event after events already decoded. POSIX uses a
  self-pipe; Windows checks a flag every 50 ms. The showcase Jobs page runs its jobs on a
  worker thread that wakes the loop.
- Terminal replies have their own queue on `InputParser` (`nextReply`, `takeReplies`,
  `hasReplies`); `awaitReplies(true)` frames DCS, APC and OSC strings as replies while a query
  waits. `Input.receive(timeoutMs)` decodes input without returning events.
- `canopy/runtime/terminal/capabilities`: `TerminalCapabilities`, `fromEnvironment` and
  `queryCapabilities(input, queries, timeoutMs = 100)`, which asks for synchronized output,
  Kitty keyboard flags, Kitty graphics, XTVERSION and the background color, with DA1 last so its
  reply ends the wait. Nothing is queried by default.
- Underline shapes and hyperlinks: `UnderlineStyle` (Straight, Double, Curly, Dotted, Dashed)
  and `LinkId` on `Style` and `Cell`, with `withUnderlineStyle`, `withLink`, and `link`, `url`
  and `clearLinks` for a thread-local URL table. `initAnsiBackend` takes `hyperlinks = true`
  (OSC 8) and `underlineStyles = false` (`4:n`). Cells without either write the same bytes as
  before.
- `AnsiBackend.setCursorStyle` (`CursorStyle`, DECSCUSR), `setTitle` (OSC 2, saving and
  restoring the old title), `copyToClipboard` (OSC 52) and `write`, whose bytes join the
  synchronized update. `restore` resets the shape and title. `Terminal` forwards all four to
  backends that have them, and `TestBackend` records them.
- `canopy/runtime/terminal/graphics`: `transmitImage` (chunked, RGB, RGBA or PNG),
  `deleteImage`, `placeholderStyle` and `ImagePlaceholder` build Kitty graphics commands for
  images shown through placeholder cells. They do no I/O and ask for no reply. The showcase and
  Canopy Agent share one corner-tile module built on them, which writes through the terminal
  instead of `stdout`.
- `InputCapabilities.keyEvents` pushes Kitty keyboard flags 1 and 2, so key repeats and releases
  arrive as events. It is off by default and separate from `enhancedKeyboard`.
- `Input.enableResizeSignal` (POSIX, opt-in) installs a SIGWINCH handler that wakes `poll` the
  moment the terminal resizes, so `poll(-1)` no longer wakes every 50 ms to check the size. It
  saves and chains the previous handler; `disableResizeSignal` and `restore` put it back. The
  showcase and Canopy Agent enable it, and the showcase takes `--key-events`.
- The showcase queries the terminal at startup and shows the answers in a Terminal panel on its
  Input page, with curly and dotted underlines and a hyperlink.

Project:

- `examples/hello.nim` is the README quick start, and `tests/docs/test_readme.nim` keeps the
  README's copy of it in step. The README gains a screenshot and a feature list.
- CI caches each job's Nim build cache by OS, Nim version and memory manager, and a
  non-gating job uploads the benchmark numbers as an artifact. `release.yml` runs the full
  matrix on a `v*` tag, checks the tag against `canopy.nimble`, and drafts a GitHub release
  from that version's section of this file.
- `tools/package_smoke.nim` exercises the 0.2.0 modules from an installed package: wrapping,
  scroll state, pills, theme colors, spinners, event helpers, the waker, capability replies,
  Kitty graphics strings, underline styles and links.

### Changed

- **Breaking:** `CompletedFrame.buffer` is an accessor over the terminal's committed buffer
  instead of a copy, so a `CompletedFrame` kept across draws shows the latest committed frame,
  as upstream's borrowed buffer does. Reading it right after `draw` is unchanged.
  Migration: copy the buffer to keep a frame (`let kept = terminal.draw(f).buffer`), and drop
  `buffer:` from any `CompletedFrame(...)` construction.
- **Breaking:** `EventKind` gains `Wake`, so a `case` over every event kind no longer compiles.
  Migration: add `of EventKind.Wake: discard` (or handle it) to exhaustive `case` statements;
  inputs without an attached `Waker` never produce it.
- **Breaking:** CSI sequences with a private prefix (`?`, `>`, `=`) are terminal replies and go
  to the reply queue instead of arriving as `Unsupported` events. Migration: read them with
  `parser.nextReply()` if an application parsed them from `Unsupported.raw`.
- **Breaking:** `canopy/internal/widgets/reflow` moved to
  `canopy/core/text/wrap`, and `ReflowLine` is now `WrappedLine`.
  Migration: import `canopy` or `canopy/core/text/wrap` and rename the type.
- **Breaking:** `Style` and `Cell` gain `underlineStyle` and `link`, so equality compares them
  and `Cell.style` reports them. Migration: none unless code builds a `Style` positionally or
  expects `cell.style` to equal a hand-built style; add the two fields there.
- `ControlTheme` gains `hovered`, underlined in `defaultTheme`. Migration: none unless a theme
  is built field by field and should style hover; such a theme leaves hovered buttons unchanged.
- Frames cost less: cells cache their width, diffing reads cells in place, the terminal swaps
  its buffers instead of copying them, the layout solver keeps rows in ordered sequences, and
  text writes no longer allocate per grapheme. At 240×80 (ORC, release) an unchanged full
  screen of text takes about 370 µs a frame instead of 3,320 µs, a frame with 5% of cells
  changed 490 µs instead of 3,530 µs, and an uncached layout 87 µs instead of 389 µs. See
  `benchmarks/README.md` for every workload.
- The ANSI backend appends SGR parameters straight to its output and downsamples the three
  colors instead of copying each cell.

### Fixed

- `Dialog` sizes its body with the word wrapper it renders with, so a body
  whose words wrap onto more rows than a cell-count estimate is no longer cut.
- Legacy key sequences with an event-type sub-parameter, such as `CSI 1;1:3A`, report repeats
  and releases instead of a press without modifiers.
- XTVERSION, Kitty and OSC replies read while a query waits no longer arrive as phantom keys.

## [0.1.0] - 2026-09-05

First development release: a native Nim port of Ratatui 0.30.2's stable API with checked-in
compatibility fixtures, Unicode 17 tables, terminal and input backends for POSIX and Windows,
the animation toolkit, the interaction layer and the showcase.

[Unreleased]: https://github.com/Glvent/Canopy/compare/v0.2.0...HEAD
[0.2.0]: https://github.com/Glvent/Canopy/releases/tag/v0.2.0
