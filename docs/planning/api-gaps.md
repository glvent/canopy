# Stable API audit

Audit baseline is Ratatui 0.30.2, core 0.1.2 and widgets 0.3.2. This document
covers foundation, layout, symbols and built-in widgets. Terminal, input and
platform acceptance remain in `docs/parity.md`. Implementation status and
specific fixture evidence are separated in [upstream-inventory.md](upstream-inventory.md).

## Findings resolved during integration

- `Line::raw` / string conversion split Rust `str::lines()` into concatenated
  spans. Native `initLine(string)` now does the same, including CRLF, a lone
  trailing CR and empty input. The initial single-span constructor differed in
  structural content, width and string conversion for embedded newlines.
- `Scrollbar.withSymbols` now accepts the public `symbols.ScrollbarSet`
  catalog, alongside the original `ScrollbarSymbols` convenience type.
  `orientation_and_symbol` maps to `withOrientation(...).withSymbols(...)`.
- Stable packed RGB and optional palette color conversions are implemented as
  `colorFromU32`, `colorFromHsl`, and `colorFromHsluv` in `canopy/core/styling/colors`, with
  native algorithms and a pinned palette-enabled oracle. They were absent from
  the original inventory and are included in the stable target.

`test_public_api` checks newline construction and symbol-set integration.
`test_colors` compares five packed colors and 31,347 independent palette
conversions. Terminal `applyBuffer`/`applyBufferWithCursor` and calendar metrics
were also corrected during final audit; terminal transaction/oracle tests and
384 independent upstream metric cases cover them. No known implementation
finding remains open. Native Windows results are recorded in [Windows validation](../validation/windows.md).

## Native equivalents, not missing operations

- Rust borrowed/owned conversions and iterator constructors map to Nim value
  constructors, sequences, and `items`/`mitems`. Public `content`, `spans`,
  `lines`, configuration and state fields provide getter/setter access.
  `ListState.selected` and `TableState.selected/selectedColumn/offset` map to
  Rust accessor and mutable-accessor pairs; selection methods preserve the
  upstream offset-reset behavior.
- `Span::styled`, `Line::styled`, and `Text::styled` map to constructors plus
  `withStyle`. `ToSpan`/`ToLine`/`ToText` map to the corresponding constructors;
  `initText([line])` explicitly converts a Line. Repeated append and public
  sequence mutation cover Rust `Extend`/`AddAssign` traits.
- `Cell::EMPTY` / default map to `initCell()`. `CellDiffOption::None` is
  `CellDiffKind.Normal`. `setSymbol` accepts a Unicode scalar string as well
  as a grapheme; Nim `char` is a byte, so Rust `set_char` with non-ASCII input
  maps to `setSymbol`. Mutable indexing after `area.contains` provides the
  safe native equivalent of Rust's optional mutable cell reference.
- `Buffer::filled` is `initBuffer(area, cell)`. `diff` returns native updates;
  iteration over those updates covers `diff_iter` without borrowing lifetimes.
- `Spacing::Space/Overlap` maps to positive/negative `Layout.spacing`.
  Fixed arrays use `areas[N]` / `layout[N]`; optional length validation uses
  `tryAreas[N]` / `tryLayout[N]`. Required internal solver operations are
  implemented; edit variables/removal are not public Ratatui Layout APIs.
- Symbol names prefix their module, for example `BorderPlain` and
  `ScrollbarVertical`. Marker enum payloads become `Marker.Custom` plus a
  separately validated scalar `customSymbol`. `BorderType.Solid` is a native
  convenience for the upstream `border::FULL` set.
- `BlockExt.inner_if_some` maps to `Option[Block].inner`. `CellEffect` is a
  closure or custom object implementing `apply`. `Shape` is a generic
  `draw(shape, var Painter)` overload; `Context` is `CanvasContext`, and its
  paint callback is an owned Nim closure. `CanvasLine` avoids collision with
  styled text `Line`.
- `CalendarEventStore.today` maps to `todayEvents` using the local date.
  `DateStyler` is a date-to-style callback; `CalendarEventStore` supplies one
  through the `initMonthly` overload. Calendar uses native dates rather than
  exposing Rust's `time` crate types.
- Absent styles or selections are `Option` fields and can be cleared by
  assigning `none(...)`. This includes `SparklineBar.style`; a separate
  fluent clearing overload is not required for the operation to exist.

## Deliberate upstream exclusions

`Paragraph.line_count` and `line_width` are marked
`instability::unstable(feature = "rendered-line-info")` upstream, despite
having public Rust signatures. Canopy provides them as a Canopy extension:
`lineCount(p, width)` and `lineWidth(p)` on `Paragraph`, with
`horizontalSpace` and `verticalSpace` on `Block`, all measured with the same
word wrapper `render` uses (`canopy/core/text/wrap`). `WidgetRef` and
`StatefulWidgetRef` are unstable upstream and are not missing stable APIs. Deprecated aliases, Rust ABI/trait
formatting conventions, `no_std`, alternate backend crates and third-party
widgets remain outside the agreed target. Optional stable palette conversion
is included, as is the optional stable calendar widget.

## Evidence limits

The checked-in suites compare finite reference cases. Public field access is
an API mapping, not proof that every value is independently tested. The symbol
catalog and finite merge truth table are exhaustive for their enumerated
inputs; geometry, Unicode sequences, floating-point drawing, text, styles and
widget combinations are not exhaustively enumerable. `todayEvents` depends
on wall-clock local date and does not have a deterministic Rust fixture.

Layout fixtures admit only alternatives actually observed in fresh pinned
upstream processes for tied systems; they do not accept arbitrary equivalent
optima. See `tools/layout/README.md`. Canvas/Chart finite-float coverage
and non-finite JSON limitations are in `tools/chart/README.md`.
## Canopy filled-block extension

`Block.fill`, `withFill` and `filledBlock` paint a block's body and color its border glyphs so
half-block borders form a solid panel with soft corners. They are not Ratatui compatibility
claims; blocks without a fill render exactly as upstream, which the block matrix covers.

## Canopy scroll extension

`canopy/ui/widgets/scroll` adds `ScrollState` (offset, content and viewport length, and
`follow` for logs that stick to their end) with `reveal`, `toScrollbarState`, and the
`visibleSlices` and `itemAt` helpers for items of varying height. It is state, not a widget:
callers draw their own rows. Ratatui has no equivalent, and its `List` and `Table` offsets are
unchanged. `toScrollbarState` sets the scrollbar's content length to the number of offsets,
because a Ratatui scrollbar's position runs to `content_length - 1`.

## Canopy event helpers

`canopy/runtime/terminal/events` adds `isPress`, `mousePosition`, `clickPosition` and `wheel`,
which read presses, clicks and wheel turns over an area from an `Event`. Crossterm leaves these
checks to each application; they are conveniences, not compatibility claims.

## Canopy waker

`canopy/runtime/terminal/waker` adds `Waker` (`initWaker`, `wake`, `drain`, `close`, and
`wakeFd` on POSIX) and `Input.attach`/`detach`, which make `poll` return the new
`EventKind.Wake`. Crossterm offers no way to interrupt its `poll` from another thread; this is
an extension. On Windows the waker is an event object that `poll` waits on together with the
console, and `wakeHandle` returns it for loops that wait on other handles.

## Canopy key events and resize signal

`InputCapabilities.keyEvents` pushes Kitty keyboard flags 1 and 2, which crossterm exposes as
`REPORT_EVENT_TYPES` in `PushKeyboardEnhancementFlags`; Canopy keeps it a separate switch from
`enhancedKeyboard` so existing applications see no releases. `enableResizeSignal` and
`disableResizeSignal` install and remove a SIGWINCH handler on POSIX. Crossterm installs one
whenever its event reader runs; Canopy makes it opt-in, saves and chains the previous action,
and lets one input own it at a time.

## Canopy terminal replies

The input parser keeps terminal replies apart from events: private-prefix CSI replies always,
and DCS, APC and OSC strings while `awaitReplies(true)` is in effect (`nextReply`,
`takeReplies`, `hasReplies`, `Input.receive`). Crossterm reports only the few replies it asks
for itself; this queue is an extension. Legacy key sequences with an event-type
sub-parameter now report repeats and releases, as crossterm does.

## Canopy capabilities

`canopy/runtime/terminal/capabilities` adds `TerminalCapabilities`, `fromEnvironment` and
`queryCapabilities`, which asks for DECRQM 2026, Kitty keyboard flags, Kitty graphics,
XTVERSION and OSC 11 and ends on DA1. Crossterm has separate one-off queries
(`supports_keyboard_enhancement`, `window_size`); this combined query is an extension.

## Canopy underline styles and hyperlinks

`Style` and `Cell` gain `underlineStyle` (`UnderlineStyle`) and `link` (`LinkId`), set with
`withUnderlineStyle` and `withLink`; `link`, `url` and `clearLinks` manage a thread-local URL
table. `Modifier.Underlined` stays the switch, so an upstream-equivalent cell writes the same
bytes. Ratatui has no underline shapes or hyperlinks (crossterm has the shapes as attributes),
so both are extensions. `Style.toJson` writes `underlineStyle` only when set and never writes a
link, because an id is meaningful only on the thread that made it.

## Canopy terminal operations

`AnsiBackend` adds `setCursorStyle` (`CursorStyle`), `setTitle`, `copyToClipboard` and `write`,
and `Terminal` forwards each when the backend has it (`TestBackend` records them). Crossterm
has `SetCursorStyle` and `SetTitle` commands that Ratatui leaves to applications; OSC 52 and the
raw write that joins the synchronized update are extensions. `restore` undoes the cursor shape
and title, which crossterm leaves to the caller.

## Canopy Kitty graphics

`canopy/runtime/terminal/graphics` adds `transmitImage`, `deleteImage`, `placeholderStyle`,
`ImagePlaceholder` and `ImageFormat`: string builders for Kitty Unicode-placeholder images,
sent with `write`. Ratatui and crossterm have no image support (ratatui-image is a third-party
crate), so this is an extension. The builders cover only virtual placements in cells, which
move with the buffer; direct placements by pixel position are left out.

## Canopy pills

`canopy/ui/widgets/pill` builds spans, not a widget: `pill`, `keyHints`, `leftCap` and
`rightCap` with caller-chosen `PillCaps`. Ratatui has no equivalent; the cap glyph choice is
left to the application because no terminal query reports font coverage.

## Canopy hover

`FocusManager` records the pointer from routed mouse events and answers `hovered(fm, id)`
and `hovered(fm, area)`, honoring occlusion and the active modal. `ControlTheme.hovered` styles
a hovered `Button`. Ratatui has no pointer state; this belongs to the interaction extension.

## Canopy theme colors

`ThemeColors` in `canopy/core/styling/theme` gives the color roles an application uses as typed
fields, with JSON load and save beside the string-keyed `Theme`; `controlTheme(colors)` derives
control styles from it. Ratatui leaves palettes to applications, so this is an extension, not a
compatibility claim.

## Canopy TextArea soft wrap

`TextArea.withWrap` wraps with the same word wrapper as `Paragraph`, untrimmed, so each visual
row is a byte range of its line (`VisualRow`, from `visualRows`). The editor moves by row with
`moveRows`, and `columnOf` and `colAtColumn` measure from a row's start. Ratatui has no text
area; this is not a compatibility claim.

## Canopy App

`canopy/ui/app` is an opt-in step object for the loop an application writes: `App.next` merges
the application's deadline with the animator's next frame, polls, advances the animator, drops
`Wake` and records end of input. It is not exported by `canopy`. Ratatui has no counterpart; this
is an extension, not a compatibility claim.

## Canopy scripted input

`canopy/runtime/terminal/scripted` adds `ScriptedInput`, an event source on a virtual clock for
in-process application tests, with `App`. `test` gains `rowText`, `rows` and `findText` for
reading a buffer, and `events` gains `mouseEvent` and `pasteEvent`. Ratatui has no input source;
these are extensions, not compatibility claims.

## Canopy runtime seams

`AnsiBackend` and `Input` gain sink constructors, so both run on a byte stream instead of a
terminal device. `canopy/runtime/terminal/state` adds `TerminalState`, which `App.next` fills
from terminal replies; `canopy/ui/timers` adds `Timers` and `Ticks`, which `App` exposes as
`after`, `every` and `onTick`; `Input` reports lifecycle signals, and `App` restores the
terminal on them and around `suspend`. `ScriptedInput` gains `drag`, `scroll` and `report`.
`canopy/ext/*` modules compile C bundled under `canopy/vendor/`; `canopy/ext/smoke/smoke` is
the first. None of these is exported by `canopy`. Ratatui has no counterpart; the input parser
and tick scheduler are checked against OpenTUI fixtures, and these are extensions, not
compatibility claims.

## Canopy recording backend

`canopy/runtime/backends/recording` adds `RecordingTerminal`, a backend wrapper that keeps each
frame's cell changes, clears, cursor and draw time in a `Recording`, with the events `App.next`
returns once `app.record` is called and the bytes a sink-mode ANSI backend wrote. It replays into
any backend, rebuilds any frame's screen, reports frame stats and exports SVG, asciicast v2 and
JSON. It is not exported by `canopy`. Ratatui and OpenTUI have no counterpart; this is an
extension, not a compatibility claim.

## Canopy choice controls

`canopy/ui/controls/checkbox` adds `Checkbox` and `RadioGroup`, which follow the `Button`
pattern: application-owned state, a per-frame widget and `handle` returning an `EventResult`.
Ratatui has no interactive controls; these are extensions, not compatibility claims.

## Canopy menu and select

`canopy/ui/controls/menu` adds a modal popup and context menu over palette `Command` values, and
`select` a dropdown select built on it. Ratatui has no menus; these are extensions, not
compatibility claims.

## Canopy split pane and toasts

`canopy/ui/controls/splitpane` adds a two-pane layout with a movable divider, and `toast` a
queue of timed notices with a renderer that draws rows or boxes at any corner. Ratatui leaves both to applications; these are
extensions, not compatibility claims.

## Canopy image widget

`canopy/ui/widgets/image` draws raw RGBA pixels with Kitty Unicode placeholders or half
blocks. Ratatui has no image widget; the third-party ratatui-image crate fills that role with
its own decoders and protocols. This is an extension, not a compatibility claim, and it adds no
image decoder or dependency.

## Canopy render seams

Alpha on `Style`, the color math in `canopy/core/styling/colors`, `blit`/`blitIf`, `Offscreen`,
the `measure` contract, frame hooks and the horizontal `ScrollState` axis are Canopy
extensions. Ratatui styles have no alpha and its buffers no compositing; a style without alpha
takes the same path as before, so the pinned oracles are unchanged.

## Canopy animation extension

`canopy/ui/animation/index` adds native tweens, easing, timelines, analytical springs,
scheduling, buffer transitions, spinner frames (`frameAt`, `Spinner`, `wakeIn`), poll-timeout helpers (`earliest`,
`pollTimeout`) and reduced
motion. These are Canopy extensions,
not Ratatui compatibility claims. See [animation contracts](../animation.md) and
[validation](../validation/animation.md).

## Terminal protocols

Mouse shape, notification detection, program reports and theme subscriptions extend the
backend contract. Unsupported optional operations are ignored. The reported width method describes terminal behavior. The application still chooses how to measure text.

## Layered key sequences

The opt-in interaction layer adds timed sequences and focus-aware layers. Existing Keymap
lookups keep their caller-supplied order. ExLine parses arguments without shell quoting.

## ScrollBox

ScrollBox extends ScrollState with child coordinates and input handling. Its half-cell
bar is separate from the Ratatui-compatible Scrollbar.

## Split footer

A split footer extends the inline viewport. Committed rows are no longer interactive.
Output capture is explicit and affects the entire process.

## Selection

Frame hooks map viewport cells to the source for one logical region. Cross-region
selection is unsupported. Clipboard helpers are optional system commands.

## Markdown (roadmap 20)

Tests compare 159 terminal frames from 110 documents, seven task cases and fresh parsing against streaming for 870 inputs. HTML equivalence is unverified.

## Syntax highlighting (roadmap 21)

The companion package under tools/grammars prepares 14 languages from pinned revisions. The query evaluator supports common equality, membership and anchored character tests. It does not implement arbitrary regular expressions or local binding analysis.

## Diff and TextTable (roadmap 22)

The parser displays the first patch. Myers bounds trace memory by rejecting edit distances over 4096. Intraline emphasis covers the changed middle between equal prefix and suffix graphemes.

## Editor annotations (roadmap 23)

Virtual text overlays existing cells and never changes document offsets. Replacing the full document clears extmarks. The UTF-16 limit is independent of maxGraphemes.

## Flexbox (roadmap 24)

Twenty pinned Yoga cases cover flat flex, distribution and alignment. The solver does not infer all intrinsic sizes of nested containers. Scroll overflow preserves child geometry for a caller-owned viewport.

## Small widgets (roadmap 25)

The FIGlet reader loads the 95 printable ASCII glyphs at full width. QR supports numeric, alphanumeric, UTF-8 byte and Shift JIS Kanji encoding with ECI. It does not implement structured append or FNC1.

## Buffer effects (roadmap 26)

The matrix input is RGBA. Terminal colors are opaque RGB, so the output alpha is only available from transform. The animated filters are native Canopy interpretations. Numerical equivalence to every upstream filter is unverified.
