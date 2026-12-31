# Using Canopy

Install a local checkout with `nimble install`. Nim 2.2.0 or newer and a C compiler are sufficient; no Rust or external runtime library is needed. `import canopy` includes the standard widgets and ANSI/Test backends. Import `canopy/runtime/terminal/input` separately when you want its event decoder.

```nim
import canopy
import canopy/runtime/terminal/input

withTerminal(terminal, initAnsiBackend()):
  withInput(events, initInput(rawMode=false)):
    while true:
      discard terminal.draw(proc(frame: var Frame) =
        frame.renderWidget(initParagraph("Hello, 世界 🌿")
          .withBlock(borderedBlock().withTitle("Canopy")), frame.area))
      let event = events.read()
      if event.kind == EventKind.Key and event.key.text == "q": break
```

`event.isPress`, `event.clickPosition` and `event.wheel(area)` answer the usual questions about an event: a key press that is not a release, where the left button went down, and which way the wheel turned over an area. See [input](input.md). With the interaction layer, `fm.route(event)` also records the pointer, so `fm.hovered(id)` and `fm.hovered(area)` drive hover feedback without a global of your own; see [interaction](interaction.md). For background work, attach a `Waker` to the input: `wake(waker)` from any thread makes the loop's `poll` return a `Wake` event so it can redraw; see [waking a poll](input.md#waking-a-poll).

`withTerminal` initializes the backend and restores its modes in `finally`. `withInput` does the same for event capabilities. Here the terminal owns raw mode, so input uses `rawMode=false`. Ctrl-C is a key event in raw mode; applications decide how to handle it. Examples explicitly handle exit keys. No library-owned event loop is installed (the opt-in `App` step object in `canopy/ui/app` only does one step of a loop you write), and no signal handler unless an application asks for one with `enableResizeSignal`. Layout caches, terminal palettes and hyperlink URLs are thread-local. Optional output capture redirects stdout and stderr process-wide. Interrupt handlers that unwind through the scoped helpers get the same cleanup as exceptions.

Each `draw` starts with a clean current buffer. Render the complete UI every time. Canopy sends cell differences to the backend, then applies the frame cursor and flushes output. It commits the frame only after those operations succeed. Failed output invalidates the display for a full repaint on retry; the frame count does not advance. A `CompletedFrame` reads the terminal's committed buffer in place: it shows the latest committed frame, so copy `completed.buffer` to keep one. A `Frame` contains a pointer into the terminal and must stay inside its render scope; do not retain it across draws or move the terminal while it is borrowed.

## Layout and styles

```nim
let columns = horizontal([length(24), fill()]).withSpacing(1).split(area)
let popup = area.centered(percentage(60), length(8))
let selected = initStyle().cyan().onBlue().bold()
let heading = "Jobs".green().bold()
```

Constraints include length, minimum, maximum, percentage, ratio and weighted fill. `Flex` controls unused space; negative spacing creates overlap. `splitWithSpacers` also returns the gaps. `setLayoutCacheSize(0)` disables the per-thread cache; the default is 500 entries. Coordinates and dimensions use `int` with constructors saturating at the upstream 16-bit boundary.

A color can carry an alpha: `initStyle().withBg(rgbColor(0, 0, 0), 128)` is a half-transparent
black. The buffer blends it when the style is written, over what the cell already shows, so
the terminal only receives opaque colors and no backend changes. A translucent background keeps
the glyph under it and tints it, which makes `buffer.setStyle(area, veil)` a dimming overlay;
written through `setStringn`, its spaces keep the text below too. A translucent foreground
fades toward the cell's background. Default, named and indexed colors have no fixed RGB, so
they resolve through `terminalPalette()`, xterm's colors until `setTerminalPalette` says what
the terminal really shows. `toRgb`, `blend`, `luminance` and `contrastRatio` are public; pick
readable text with `contrastRatio(fg, bg) >= 4.5`.

Styles are patches: an absent color inherits, `ColorKind.Reset` restores the terminal default, and modifier removal overrides earlier additions. `withStyle` replaces a widget's style; color/modifier shortcuts patch it. Span style overrides Line style, which overrides Text/widget style. `initLine(string)` concatenates newline-separated spans; use `initText` or `initParagraph` for multiple rows.

## State and custom rendering

Store `ListState`, `TableState` and `ScrollbarState` in application state. Call `renderStatefulWidget` with a mutable state; rendering may clamp selection or adjust scrolling. `none(int)` clears a selection. Widgets and configuration are value objects with public data and chainable `withX` builders.

`Block.fill` (`withFill(color)`) is a Canopy extension: it paints the background inside the borders, colors the border glyphs' foreground and gives titles a solid tab. `filledBlock(color)` pairs it with half-block top and bottom edges, full-block sides and blank corners for a solid panel with notched, rounded-looking corners that blend into whatever lies underneath. Without a fill, blocks render exactly as Ratatui's.

`pill(text, style, caps)` from `canopy/ui/widgets/pill` returns spans for text on a filled run with a cap at each end, and `keyHints(hints, keyStyle, textStyle, caps)` turns `(key, action)` pairs into help text with each key as a pill. `SquareCaps` pads with filled spaces and works everywhere; `RoundCaps` uses Powerline half circles, which Ghostty, Kitty and WezTerm draw without a Nerd Font. Canopy does not guess the terminal: choose the caps yourself, perhaps from `TERM_PROGRAM` with a command-line override, as both examples do. `caps.leftCap(fill)` and `caps.rightCap(fill)` round the ends of other runs, such as a selected list row.

A custom widget implements `render(widget, area: Rect, buffer: var Buffer)`. A stateful widget adds `state: var YourState`. Generic dispatch finds these procedures without registration or inheritance. The renderer owns clipping to the buffer. Use `buffer.area.intersection(area)` for direct cell writes and `setStringn` for grapheme-safe text. A canvas shape implements `draw(shape, painter: var Painter)`; see the Canvas API and the showcase's Widgets page.

Backends implement the structural contract in [interfaces](interfaces.md). `TestBackend` records updates, screen cells, cursor and scrollback for deterministic tests. `AnsiBackend` uses native OS terminal modes and ANSI/VT output; see [backend behavior](backends.md).

## Wrapping and scrolling

`canopy/core/text/wrap` is the word wrapper `Paragraph` renders with. `wrap(text, width)` returns
the rows as styled lines, `wrappedHeight(text, width)` counts them, and `wrapLine` gives each row
as a `WrappedLine` whose `start` indexes the source graphemes. Pass `trim = false` to keep
leading whitespace. To size a paragraph before rendering it, use `paragraph.lineCount(width)`
and `paragraph.lineWidth`; they include the block's borders, title rows and padding, which
`Block.horizontalSpace` and `Block.verticalSpace` also report.

For views that draw their own rows, such as a log or a chat transcript, keep a `ScrollState`
from `canopy/ui/widgets/scroll`. Each frame, call `setExtent(contentRows, viewportRows)`, then
draw the rows that `visibleSlices(heights, state.offset, viewportRows)` yields for items of
varying height. `itemAt` maps a viewport row back to its item, `reveal(first, length)` scrolls
the least distance that shows a range, and `toScrollbarState` feeds a `Scrollbar`. A state made
with `initScrollState(follow = true)` sticks to the end as content grows until the user scrolls
up, and resumes following when they scroll back down. The showcase Text & color page and Canopy
Agent's transcript use it.

`ScrollState` has a horizontal axis as well: `setExtentX(contentColumns, viewportColumns)`,
`scrollByX`, `scrollToX`, `revealX` and `toScrollbarStateX` mirror the vertical procedures on
`xOffset`. `follow` only moves the vertical offset.

To ask a widget how tall it is before placing it, call `measureHeight(widget, width)` from
`canopy/ui/widgets/measure`. It works for any type with a `measure(widget, width): int`
procedure; `Paragraph`, `List`, `Block`, `Text`, `Line` and `Span` have one, and a custom widget
joins by defining its own. `hasMeasure(widget)` tells the two apart at compile time.

`initTextArea().withWrap()` soft-wraps a text area with the same wrapper; see
[text controls](interaction.md#text-controls).

## Viewports and lower-level rendering

The default viewport fills the screen. `fixedViewport(rect)` renders inside a fixed region. `inlineViewport(height)` reserves rows at the current cursor and supports `insertBefore(height, callback)` for log output above the UI. Construct ANSI with `alternateScreen=false` for fixed or inline views. Scrolling regions preserve the inline display; one-row scrolling-region support follows the upstream VT backend and depends on terminal emulation.

Use `clear` after external output changes, or `invalidate` when the next draw should repaint without clearing immediately. `autoresize` follows backend size for fullscreen/inline viewports; fixed regions change only through explicit `resize`.

Advanced integrations can use `getFrame`/`currentBufferMut`, `flush`, `backend.flush`, then `swapBuffers`. Manual `flush` only emits the cell diff; it does not flush output, move/show the requested frame cursor, count frames, or commit. These lower-level operations put presentation and error recovery under the caller's control. Prefer `draw` for the transactional path.

An `Offscreen` is a buffer of its own: `initOffscreen(width, height, origin)`, then
`surface.frame` gives a `Frame` to render widgets into. `frame.blit(surface, srcRect, dstPos)`
copies part of it into the real frame, which is how content taller than its viewport scrolls:
draw it once at content coordinates and blit the visible rows. `buffer.blit` does the same
between any two buffers, takes an alpha to blend instead of copy, and `blitIf` copies only the
cells a predicate accepts.

`terminal.addFrameHook(onBegin, onEnd)` runs work around every frame `draw` and
`drawInteractive` render: `onBegin` on the cleared frame, `onEnd` on top of what the application
drew. An end hook returns true to have the frame rendered once more before it is committed.
Begin hooks run in the order added and end hooks in reverse. `removeFrameHook(id)` takes one
out. A loop built on `beginFrame` calls `runBeginHooks` and `runEndHooks` itself.

`applyBuffer` or `applyBufferWithCursor` presents an already-rendered current buffer through the same transactional path as `draw`, without resetting it or automatically resizing. `beginFrame` is the start of `draw` on its own: it autoresizes, clears the current buffer, and returns a `Frame`, so a custom loop can render and then call `applyBufferWithCursor(frame.cursorPosition)`. `CompletedFrame.area` describes the last known terminal area (the fixed area for fixed viewports); `CompletedFrame.buffer.area` is the rendered viewport, which can be smaller for inline output.

## Terminal features

These are Canopy extensions; none of them runs unless the application asks.

`canopy/runtime/terminal/capabilities` reports what the terminal supports. `fromEnvironment()` reads only environment variables, so it knows the color depth and leaves the rest unknown. `queryCapabilities(input, queries, timeoutMs = 100)` asks the terminal: call it once after `input.init()` and before the first frame. It writes the chosen `CapabilityQuery` values (synchronized output, Kitty keyboard flags, Kitty graphics, XTVERSION, the background color) followed by DA1, and returns when DA1's reply arrives or the timeout passes. `complete` is true when DA1 answered, so a missing reply then means a missing feature. Keys typed during the wait stay queued for `poll`.

```nim
var events = initInput(capabilities = defaultInputCapabilities())
events.init()
let caps = events.queryCapabilities()
let backend = initAnsiBackend(colorDepth = caps.colorDepth,
  synchronizedOutput = caps.synchronizedOutput or not caps.complete)
```

Two input options are off by default. `InputCapabilities.keyEvents` pushes Kitty keyboard flags 1 and 2 (`CSI > 3 u`), so keys arrive disambiguated with `KeyEventKind.Repeat` and `Release` events; check `isPress` before acting on a key, as the built-in controls do. It is separate from `enhancedKeyboard`, which asks only for disambiguation. On POSIX, `input.enableResizeSignal()` installs a SIGWINCH handler that writes one byte to a pipe `poll` watches, so a resize ends a wait at once and `poll(-1)` stops waking every 50 ms to check the size. The handler saves the previous SIGWINCH action and calls it, and `disableResizeSignal` or `restore` puts it back. It returns false when another input already owns the signal, and on Windows, where `poll` reports a console buffer-size record at once but still checks the size every 50 ms, because a classic console sends no record when only its height changes.

Styles carry two more attributes. `withUnderlineStyle(UnderlineStyle.Curly)` turns the underline on and sets its shape (Straight, Double, Curly, Dotted or Dashed); the ANSI backend writes shapes only when built with `underlineStyles = true`, because some terminals misread `4:3` as underline plus italics, and otherwise draws a straight underline. `withLink(url)` makes the styled cells a hyperlink: `link(url)` interns the URL in a thread-local table and returns a `LinkId`, which cells store and compare as a number. The backend writes links as OSC 8 unless built with `hyperlinks = false`, and closes any open link before each draw returns. `withLink(NoLink)` removes an inherited link, and `clearLinks()` empties the table when an application has shown many distinct URLs; clear the terminal afterwards, because ids are reused.

```nim
let docs = initStyle().withLink("https://nim-lang.org").withUnderlineStyle(UnderlineStyle.Dotted)
frame.renderWidget(initParagraph(initLine([initSpan("Nim docs", docs)])), area)
```

`Terminal` forwards four more calls to backends that have them and ignores them otherwise, so a custom backend needs none of them. `setCursorStyle(CursorStyle.SteadyBar)` sets the cursor shape, `setTitle("Notes")` sets the window title, and `copyToClipboard(text)` sets the system clipboard through OSC 52, which the terminal may refuse or cap in size; nothing can read the clipboard back. `AnsiBackend.restore` returns the cursor to the user's shape and pops the title it saved before the first `setTitle`. `write(bytes)` sends raw output such as Kitty graphics; with synchronized output it opens the update that the next flush closes, so bytes written just before `draw` appear in the same paint as the frame. All of them reach the terminal with the next flush, which every draw ends with.

`canopy/runtime/terminal/graphics` builds Kitty graphics commands for images that sit in cells, and does no I/O itself. `transmitImage(id, pixels, width, height)` uploads RGB, RGBA or PNG data in 4096-byte chunks and creates a virtual placement `columns`×`rows` cells, into which the terminal fits the image; cells holding `placeholderCell(row, column)` with `placeholderStyle(id)` then show it, so the image moves, clips and disappears with them. `placeImage(id, columns, rows)` re-places it at a new size without sending the pixels again. `deleteImage(id)` frees it. Every command sets `q=2`, so the terminal sends no reply. Send them with `terminal.write`, and check `queryCapabilities(...).kittyGraphics` first, because other terminals print the placeholders as unknown characters. `examples/shared/kitty_corners.nim` uses them for the rounded buttons in the showcase.

```nim
import canopy/runtime/terminal/graphics

terminal.write(transmitImage(1, rgbaPixels, 16, 32))
discard frame.buffer[].setString(x, y, ImagePlaceholder, placeholderStyle(1))
```

### Images

`canopy/ui/widgets/image`, an opt-in import, draws raw RGBA pixels: `newRgbaImage(id, width, height, rgba)` takes four bytes per pixel, row by row, so decode PNG or JPEG files with a library of your choice. `Image` fits the picture into its area with the aspect ratio kept, at the top left. `imageProtocol(caps, detectColorDepth())` picks `Kitty` when the terminal answered the Kitty graphics query and the backend sends true color, because the placeholder foreground carries the image id; everywhere else it picks `HalfBlock`, which draws two pixels per cell as `▀` and treats alpha below 128 as transparent. Frames cannot write bytes, so an `ImageStore` queues Kitty uploads during the draw and `send` writes them after it. `updateSize` reads the cell size from the window's pixel size, and the image is re-placed when that changes. Call `release` for each image before the terminal is restored. Each image has one Kitty placement at a time, so draw it in one area per frame and give each size its own image and id. Images are immutable once drawn: to change the pixels, `release` the image and draw a new one. The showcase Widgets page draws a generated gradient this way.

```nim
import canopy/ui/widgets/image

var store = initImageStore(imageProtocol(events.queryCapabilities(), detectColorDepth()))
let logo = newRgbaImage(1, 64, 32, pixels)
while running:
  store.updateSize(terminal.backend.windowSize())
  discard terminal.draw(proc(frame: var Frame) =
    initImage(logo).render(frame.area, frame.buffer[], store))
  store.send(terminal)
store.release(terminal, logo)
```

## JSON themes

Colors encode as named strings (`"Red"`, `"Reset"`), `{"indexed":240}`, or `{"rgb":[12,34,56]}`. Styles are objects with optional `fg`, `bg`, `underlineColor`, `addModifiers` and `subModifiers`, plus `fgAlpha` and `bgAlpha` as integers from 0 to 255 for a translucent color. Modifier arrays contain exact names such as `"Bold"` and `"Underlined"`. Omitted colors inherit; a reset color is explicit. Unknown keys, names and out-of-range components raise `ValueError`.

`colorFromU32` extracts packed RGB. `colorFromHsl` takes degree hue and saturation/lightness in 0..1; `colorFromHsluv` takes degree hue and saturation/lightness in 0..100. Both use float32 inputs to match the pinned palette conversion.

A `Theme` is a string-to-Style table. `theme.toJson`, `themeFromJson`, `loadTheme` and `saveTheme` use this format. It is Canopy's documented JSON format, independent of Rust serde.

`ThemeColors` (Canopy extension) names the colors an application is drawn with: `background`, `surface`, `raisedSurface`, `border`, `text`, `muted`, `faint`, `accent`, `success`, `warning`, `error` and `info`. Keep one value and derive styles from it, so a palette swap is one assignment. `defaultThemeColors()` uses named colors that follow the terminal's scheme. `colors.toJson`, `themeColorsFromJson(node, base)`, `loadThemeColors` and `saveThemeColors` store it as an object of colors; fields a document leaves out keep their value in `base`, and an unknown field raises `ValueError`. With the controls, `controlTheme(colors)` derives a `ControlTheme`: borders, focus, placeholders, highlights and errors take their colors from the palette and keep `defaultTheme`'s modifiers, so state never depends on color alone. Override single fields afterwards for a different look:

```nim
var colors = defaultThemeColors()
colors.accent = rgbColor(154, 165, 177)
var controls = controlTheme(colors)
controls.marker = "› "
```

Both examples keep their palette in one `ThemeColors` value (`scheme`).

## Examples and documentation

`nimble examples` compiles the examples. `examples/hello.nim` is the README quick start: a
greeting and a gauge in two rounded blocks, in about twenty lines. The showcase is one
interactive app that covers every feature; run it from the repository root in a terminal of at least 80×24:

```sh
nim r examples/showcase/showcase.nim
nim r examples/showcase/showcase.nim --inline
nim r examples/showcase/showcase.nim --key-events
```

Switch pages with Tab, Shift-Tab, `1`-`8` or a click on a tab. `t` cycles the accent color
(blue, magenta, green, red), `m` toggles reduced motion and `q`, Escape or Ctrl-C exits. The bottom line lists each page's own
keys. The selected tab, list and table selections, badges, key hints and one-row gauges have
rounded ends in Ghostty, Kitty and WezTerm, which draw the Powerline glyphs themselves; pass
`--round` when your font is a Nerd Font, or `--square` when the ends show as boxes. `--key-events` turns on `keyEvents`, so the Input page logs key repeats and releases. Each page is a module in `examples/showcase/` with `render`, `handle` and `update`
procedures:

- Widgets (`widgets_page.nim`): List, Table and Scrollbar with shared selection, Calendar,
  Paragraph, Logo, Mascot, Fill, Clear, a filled Shadow popup and a custom `Badge` widget drawn as a rounded pill.
- Charts (`charts_page.nim`): live Chart, Canvas with a map and layers, BarChart, Sparkline,
  Gauge and LineGauge.
- Text & color (`text_page.nim`): modifiers, alignment, spans, named, indexed, HSL and HSLuv
  colors, the detected color depth, Unicode display widths, and word-wrapped notes in a
  `ScrollState` view with a scrollbar.
- Motion (`motion_page.nim`): transition effects and directions, timelines, easing and a spring.
- Jobs (`jobs_page.nim`): simulated jobs with tweened progress and session settings.
- Input (`input_page.nim`): a log of every key, mouse, paste, focus and resize event, and a
  Terminal panel with what `queryCapabilities` reported at startup. Answers it lacks get a curly
  underline, unfinished ones a dotted one, and the panel ends with a hyperlink.
- Controls (`controls_page.nim`): a validated form, a tree, a command palette and a dialog,
  driven by the opt-in interaction layer.
- Recorder (`recorder_page.nim`): `r` starts and stops recording the showcase's own frames,
  with frame stats and charts of cells and draw time per frame; `s` saves the screen as SVG and
  the recording as an asciicast in the temporary directory.

The header shows the cells sent for the last frame. They are counted by
`recording.nim`, a custom backend that wraps the ANSI backend. `--inline` runs
`inline_demo.nim`, which draws a progress viewport in normal scrollback and inserts log lines
above it.

`examples/agent/` is a second, standalone app: Canopy Agent, a scripted AI coding-agent
harness in one centered column: a streaming transcript, expandable tool calls with diffs,
permission dialogs that preview each change, a prompt box and a one-line status row with the
phase, plan progress, context use and key hints. It plays nine scripted runs, from fixing a
failing test to profiling an endpoint, reading a failed CI log and drafting release notes. The
welcome screen numbers each prompt, and keys 1 to 9 run one while the prompt is empty. Ctrl+P
opens the command palette, which has a `Run:` command for each scenario; Ctrl+O expands or
collapses every tool call; Ctrl+B shows a side panel with the plan, context meter and touched
files in terminals at least 110 columns wide. It runs offline and never touches files. Start it
with `scripts/agent.sh`; `--autoplay` starts the first scenario at once, and `--reduced-motion`
works as in the showcase. `--record FILE` records the session and writes it when the agent exits:
an SVG of the last screen for `.svg`, JSON for `.json` and an asciicast otherwise.
`scripts/agent.sh test` builds the agent and runs `tools/agent/pty_test.py`, which drives every
scenario, dialog, palette command, transcript key and resize in a pseudo-terminal on Linux and
macOS. `-k NAME` picks cases, `--list` lists them and `-v` prints each final screen.

The docs workflow publishes the [API documentation](https://glvent.github.io/canopy/) from `main`, so it also covers unreleased changes. `nimble docs` builds the same pages under `build/docs` and fails on any documentation warning. [Migration](migration.md), [input](input.md), [parity](parity.md), and [reference regeneration](reference.md) provide additional details.
## Optional animation

Import `canopy/ui/animation/index` explicitly for tweens, timelines, springs and buffer
transitions. Applications supply monotonic timestamps and combine animation
deadlines with input polling. `canopy/ui/app` (opt-in, not exported by `canopy`) does that
bookkeeping: `App.next(deadline)` polls until the earlier of your deadline and the animator's next
frame, advances the animator to the poll time, drops `Wake` events and sets `done` at end of
input. The loop stays yours:

```nim
import canopy/ui/app

let animator = initAnimator()
var toasts = initToastQueue() # canopy/ui/controls/toast; push notices from handle
withTerminal(terminal, initAnsiBackend()):
  withInput(events, initInput(rawMode = false)):
    var app = initApp(terminal, events, animator)
    while not app.done:
      app.draw(render)
      toasts.prune(app.now)
      let event = app.next(toasts.msLeft(app.now)) # your own deadline; -1 when none
      if event.isSome and not handle(event.get): break
```

Draw and update with `app.now`, the time of the last poll, and let only `next` advance the
animator: `advance` raises when time goes backwards. Without `App`, the same loop calls
`animator.advance(now)`, `terminal.draw`, then
`events.poll(animator.pollTimeout(getMonoTime(), appDeadline))` and checks `events.eof`.

`earliest` treats a negative timeout as "no deadline", and `pollTimeout` rounds the animator's
next wake up to whole milliseconds. `BrailleSpinner.frame(elapsed, reducedMotion)` and
`frameAt(frames, elapsed, interval)` pick a spinner glyph for a time you pass in, with a still
glyph under reduced motion. See [animation contracts and examples](animation.md).

## Timers, terminal state and signals

`App.next` also runs what hangs off the loop's clock and the terminal's byte stream, so the loop
itself stays the three lines above.

`app.after(ms, callback)` adds a timer that fires once and `app.every(ms, callback)` one that
repeats; both return a `TimerId` for `app.cancel`. A timer without a callback shows up in
`app.fired` after the `next` that fired it. `app.onTick(fps, callback)` subscribes to a clock
all subscribers share, so a 10 fps animation ticks in the same wakes as a 20 fps one. `next`
never sleeps past the next timer or tick, and on a `ScriptedInput` they run in virtual time.

```nim
var blink = false
discard app.every(500, proc() = blink = not blink)
let hint = app.after(3000)             # no callback: look in app.fired
while not app.done:
  app.draw(render)
  discard app.next()
  if hint in app.fired: showHint = true
```

`app.query()` asks the terminal for its colors, color scheme, clipboard and features. The
answers arrive over the next calls of `next`, which returns none for them, and land in
`app.terminalState`: `themeMode`, `palette`, `clipboard` and `capabilities`. `changed` says
what the last `next` changed, so a loop reacts once.

```nim
app.query({TerminalQuery.Background, TerminalQuery.Theme})
# in the loop, after app.next():
if TerminalChange.Theme in app.terminalState.changed:
  theme = if app.terminalState.themeMode == some(ThemeMode.Light): lightTheme else: darkTheme
```

`next` reads `ESC ]`, `ESC P` and `ESC _` strings as replies only until the terminal's DA1
answer or for `QueryTimeoutMs`, so Alt+] keeps working. A string the terminal never finishes
becomes that key after 250 ms.

`app.handleSignals()` makes the input catch SIGINT, SIGTERM, SIGHUP, SIGTSTP and SIGCONT (on
Windows, Ctrl+C, Ctrl+Break and a closed console). `next` then restores the terminal before the
process ends or stops and takes it back when it continues. Set `app.exitOnSignal = false` to
get `done` and `stopSignal` instead of an exit. `app.suspend(body)` gives the terminal back
around a proc, for `$EDITOR` or a pager:

```nim
app.suspend(proc() = discard execCmd("${EDITOR:-vi} notes.txt"))
```

## Byte streams and bundled C

`initAnsiBackend(sink, size)` and `initInput(sink, size)` run Canopy without a terminal device:
output goes to an `OutputSink` (`canopy/runtime/backends/sink`), and the owner passes incoming
bytes to `input.feed` and sizes to `input.resize`. Use them to record a session, to serve one
over a socket, or to test against the exact bytes written.

```nim
import canopy, canopy/runtime/backends/[ansi, sink], canopy/runtime/terminal/input

var written = new(string)
var backend = initAnsiBackend(bufferSink(written), initSize(80, 24))
var events = initInput(bufferSink(written), initSize(80, 24))
events.feed("\e[A")                    # bytes from the other end
```

Canopy's core is Nim only. Modules under `canopy/ext/` compile C sources bundled in
`canopy/vendor/`, and only an application that imports one of them builds that C.
`canopy/ext/smoke/smoke` is the smallest one and exists to prove the build on every platform.

## Recording a session

`canopy/runtime/backends/recording` (opt-in) wraps any backend in a `RecordingTerminal` that
keeps every frame in a `Recording`. `app.record` adds the events the loop reads, timed on the
event source's clock, so a scripted test records in virtual time.

```nim
import canopy, canopy/ui/app, canopy/runtime/backends/recording, canopy/runtime/terminal/scripted

let session = newRecording()
var events = initScriptedInput()
events.typeText("hello")
withTerminal(terminal, initRecordingTerminal(initTestBackend(80, 24), session)):
  var app = initApp(terminal, events)
  app.record(session)
  runLoop(app)                         # or initAnsiBackend() and initInput() for a real terminal
echo session.stats                     # frames, cells changed, draw times, first draw
writeFile("session.cast", session.toAsciicast())
writeFile("last.svg", session.toSvg())
```

`frameBuffer(i)` rebuilds the screen after any frame, `replay(backend)` plays the frames into
another backend, and `toJson`/`recordingFromJson` save a recording for a later test to load.
A top-level variable named `recording` clashes with the module name, so pick another. Set
`paused` to stop recording; the [backend guide](backends.md#recording) covers bytes, pauses
and limits.

## Testing an application

An application whose loop takes an `App` runs in-process against a `TestBackend` and a
`ScriptedInput` from `canopy/runtime/terminal/scripted` (opt-in, not exported by `canopy`).
`ScriptedInput` replays keys, text, clicks and waits on a virtual clock: each event is due a
number of milliseconds after the one before it, and `poll` moves the clock to the next event or
by the timeout, whichever comes first, so animations and deadlines run without real waiting. The
first poll after the last event sets `eof`, which ends the loop.

```nim
import canopy, canopy/ui/app, canopy/runtime/terminal/scripted

var events = initScriptedInput()
events.typeText("hello")
events.press(KeyCode.Enter, afterMs = 100)
events.wait(2000)                      # let the reply stream for two seconds
withTerminal(terminal, initTestBackend(80, 24)):
  var app = initApp(terminal, events, animator)
  runLoop(app)
  doAssert terminal.backend.buffer.findText("hello").isSome
```

`buffer.rowText(y)`, `buffer.rows` and `buffer.findText(text)` read a `TestBackend` buffer as
the terminal shows it, and `mouseEvent` and `pasteEvent` build the events the parser would.
`poll` raises after 1000 zero-timeout polls in a row with no event due, so a loop that spins
fails instead of hanging.

## Following terminal colors

Call terminal.setThemeUpdates(true) and query the background and theme through App.
Read app.terminalState.changed after each poll, including wakes without a key event.
The showcase changes its surface colors this way. See [terminal protocols](backends.md#terminal-protocols).

## Sequence shortcuts

On the Input page, press g to see the next key hint and g again to clear the log. Space
then t changes the theme. See [key sequences](interaction.md#layered-key-sequences).

## Scrolling a transcript

See the [ScrollBox example](../examples/agent/transcript.nim) for a variable-height
transcript that follows streamed output until the reader scrolls away.

## Agent in scrollback

Run scripts/agent.sh --split for a main-screen session. Finished entries leave the
live footer and remain in terminal history on exit. The default fullscreen session
keeps the whole transcript interactive. See [split footer](backends.md#split-footer).

## Selecting wrapped text

On the showcase Text & color page, drag over the notes and press y. The OSC 52 copy
uses the source text, omitting bullets, panel borders and soft line breaks. See
[logical selection](interaction.md#logical-selection).

## Markdown

Import `canopy/ui/widgets/markdown` and call `initMarkdown(streaming = true)`. Append chunks, then call finish. Use `lines(width)` for layout and `targetAt(x, y, width)` for links. A blank line seals preceding blocks outside a fence. A trailing list stays pending while it can still grow.

## Syntax highlighting

Import `canopy/ui/widgets/code` and gutter. Set `code.gutter` to `initLineNumbers()` and choose `CodeWrap.Char` or `CodeWrap.Word`. The Highlighter callback returns half-open byte ranges. Assign the same callback to `Markdown.highlighter` for fences.

## Diff and TextTable

Use `initDiff(patch)` or `diffTexts(before, after, split = true)`. Set concealed to signed row indices. Import `canopy/ui/widgets/texttable` for initTextTable. Set selected to a logical cell rectangle and call tsv to copy.

## Editor annotations

Use `addExtmark` on a `TextAreaState` editor with half-open byte offsets. Set `TextArea.gutter`, highlighter, language and detectLinks as needed. Pass `maxUtf16` to initEditor or use `setMaxUtf16` when changing it. The separate `insertLiteral` path preserves application-supplied controls. Paste still uses `insertText`.

## Flexbox

Create `initFlexTree(root)`, add children by parent index and call `layout(area)`. Node zero fills the supplied area. Use cells or percent for lengths. Pass `measured(widget)` to a leaf, and a revision if caching measured content. Import `canopy/ui/interaction/layers` for stable paint and hit order.

## Small widgets

Open Lab with 9 in the showcase. Left and Right cycle the samples. Import `canopy/ui/widgets/qrcode` for `encodeQr`, `halfBlocks` and svg. Use BigText with the original `pixelFont`, `jsonFont` or `figletFont`. Slider and TabSelect are separate control imports.

## Buffer effects

Import `canopy/ui/effects/index` and apply an Effect after drawing, before frame diffing. Supply `app.now` minus the start time and the reduced-motion preference. The Lab display sample uses RainbowText and Clouds. The slider sets their strength.
