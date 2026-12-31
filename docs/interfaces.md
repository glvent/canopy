# Shared interfaces (integrated)

All runtime modules live under `src/canopy/`; `src/canopy.nim` re-exports rendering modules, never input. Focused imports include `canopy/core/layout/geometry`, `canopy/core/styling/style`, `canopy/core/text/index`, and `canopy/core/rendering/buffer`. Public objects use value semantics. Coordinates/lengths use `int`, constrained to nonnegative u16 range at geometry boundaries. Nim 2.2.0+, no runtime Rust/C dependency beyond standard OS APIs: core is Nim only; `canopy/ext/*` modules compile bundled C from `src/canopy/vendor/<lib>/`, and nothing outside `ext/` may import them.

## Source organization

Public modules are grouped by responsibility:

- `core/`: `layout/`, `rendering/`, `styling/`, and `text/` provide layout and logical-cell rendering.
- `ui/`: `animation/` and `widgets/` build on those foundations.
- `runtime/`: `backends/` and `terminal/` handle terminal output, input, and lifecycle.

The `index.nim` modules provide the animation, layout, terminal, text, and widget entry points;
use aliases such as `import canopy/core/text/index as text` when importing several
entry points together. `import canopy` remains the rendering umbrella; input
and animation require explicit imports. Implementation-only modules live
under `internal/layout/`, `internal/symbols/`, `internal/terminal/`,
`internal/unicode/`, and `internal/widgets/`. Keep generated tables beside the
algorithms that consume them. `internal/terminal/platform.nim` is shared by input and the
ANSI backend. Applications should import public modules, not `internal/` paths.

## Geometry (lead)
`Rect = object x,y,width,height: int`; `Position = object x,y: int`; `Size = object width,height: int`; `Margin = object horizontal,vertical: int`.
`initRect(x,y,width,height)`, `initPosition(x,y)`, `initSize(width,height)`, `initMargin(horizontal,vertical)`; `right`, `bottom`, `area`, `isEmpty`, `contains`, `intersection`, `union`, `inner(rect,margin)`.
Pure enums `Direction.Horizontal/Vertical`, `Alignment.Left/Center/Right`, `VerticalAlignment.Top/Center/Bottom`.

## Unicode (Unicode worker)
`proc graphemes*(s: string): seq[string]` (extended grapheme clusters); `proc displayWidth*(s: string): int` (unicode-width non-CJK behavior); `proc graphemeWidth*(s: string): int`; `proc truncateWidth*(s: string, maxWidth: int): string`. Invalid UTF-8 must never crash or loop; document handling. Expose pinned Unicode/dependency version constants. Generation allowed in development; checked-in tables required.

## Style (lead)
Pure `ColorKind` enum: Reset, Black, Red, Green, Yellow, Blue, Magenta, Cyan, Gray, DarkGray, LightRed, LightGreen, LightYellow, LightBlue, LightMagenta, LightCyan, White, Indexed, Rgb.
`Color` object: `kind: ColorKind`, `index,r,g,b: uint8`; `color(kind)`, `indexedColor(n)`, `rgbColor(r,g,b)`.
Pure `Modifier` enum: Bold, Dim, Italic, Underlined, SlowBlink, RapidBlink, Reversed, Hidden, CrossedOut; `Modifiers = set[Modifier]`.
`Style` object: `fg,bg,underlineColor: Option[Color]`; `addModifiers,subModifiers: Modifiers`.
`initStyle()`, `resetStyle()`, `patch(base,overlay)`, `withFg`, `withBg`, `withUnderlineColor`, `withAddModifier`, `withRemoveModifier`. `std/options` re-exported by style.

## Text (lead)
`Span` object `content: string, style: Style`; `Line` object `spans: seq[Span], style: Style, alignment: Option[Alignment]`; `Text` object `lines: seq[Line], style: Style, alignment: Option[Alignment]`.
`initSpan(string, style=initStyle())`, `initLine(string)` / `initLine(openArray[Span])`, `initText(string)` / `initText(openArray[Line])`; `width`, `height(Text)`, `withStyle`, `withAlignment`; no implicit string converters.

## Buffer (lead)
`Cell` has a string `symbol` getter/setter, `symbolSet: bool`, `fg,bg,underlineColor: Color`, `modifiers: Modifiers`, legacy `skip: bool`, `diffKind: CellDiffKind`, and `forcedWidth: int`. `CellDiffKind` is `Normal/Skip/AlwaysUpdate/ForcedWidth`. Unset symbols display as a space while retaining the provenance required by border merging; equality compares visible cell values.
`Buffer` object `area: Rect, content: seq[Cell]`; `CellUpdate = tuple[x,y:int,cell:Cell]`.
`initCell()` is unset; `initCell(string)` is explicit. `initBuffer(Rect,cell=initCell())`; mutable/read `buffer[x,y]` or `buffer[position]`; `setStyle(cell,Style)`, `reset(cell)`, `setSymbol(cell,string)`, `setDiffOption`, `mergeSymbol`; `setString(buffer,x,y,string,Style=initStyle()): Position` and `setStringn(...,maxWidth:int,Style=initStyle()): Position` discardable; `setLine(...,Line,maxWidth): Position`; `setStyle(buffer,Rect,Style)`; `reset`, `resize`, `merge`, `diff(previous,next): seq[CellUpdate]`. Buffer writes clip to area. `setStringn` resets wide continuations. Widgets may assign cells directly but must clip render area using intersection.

## Layout (layout worker)
Pure `ConstraintKind.Length/Min/Max/Percentage/Ratio/Fill`; `Constraint` object `kind`, `value,numerator,denominator:int`. Constructors `length`, `minLength`, `maxLength`, `percentage`, `ratio`, `fill` (default weight 1).
Pure `Flex.Legacy/Start/End/Center/SpaceBetween/SpaceAround/SpaceEvenly`.
`Layout` object `direction: Direction, constraints: seq[Constraint], margin: Margin, spacing: int, flex: Flex`.
`initLayout(direction=Direction.Vertical, constraints: openArray[Constraint]=[])`, `withDirection`, `withConstraints`, `withMargin`, `withSpacing` (negative = overlap), `withFlex`; `split(Layout,Rect): seq[Rect]`; `splitWithSpacers(...): tuple[segments,spacers:seq[Rect]]`; cache sizing/clearing public helpers. Follow pinned reference semantics; do not replace solver with a heuristic.

## Widgets (subsequent assignments)
Every widget implements `proc render*(widget: T, area: Rect, buffer: var Buffer)`; stateful overload adds final `state: var State`. Public constructors `initBlock`, `initParagraph`, etc. Chainable `withX` takes/returns a value; rendering preserves value configuration. Stateful selection uses `Option[int]` and clamps according to reference. Shared Block implementation will be established before widget delegation.

## Backend and terminal (subsequent assignments)
Backend generic contract: `draw(var B, openArray[CellUpdate])`, `flush(var B)`, `size(var B): Size`, `getCursorPosition(var B): Position`, `setCursorPosition(var B, Position)`, `hideCursor`, `showCursor`, `clear`, `scrollRegionUp/Down(var B, top,bottom,lines:int)` (bottom exclusive), `appendLines(var B,int)`. Raise on errors. `init`/`restore` manage modes explicitly. Terminal commits previous buffer only after all draw/flush/cursor operations succeed. Backends must not import widgets/terminal.

`canopy/runtime/backends/types` exports `ClearType.All/AfterCursor/BeforeCursor/CurrentLine/UntilNewLine` and `WindowSize(columnsRows:Size,pixels:Size)`. Built-in backends additionally implement `clearRegion(var B,ClearType)`, `clearRegion(var B,Rect)`, and `windowSize(var B): WindowSize`. Terminal uses those capabilities when available, with drawing/cell-size fallbacks for custom backends. The custom-backend example demonstrates the required contract.

`initTerminal(backend,options=TerminalOptions())` initializes the backend. `TerminalOptions.viewport` uses `fullscreenViewport()`, `fixedViewport(Rect)`, or `inlineViewport(height)`. `withTerminal(name,backend[,options])` scopes restoration in `finally`. `Terminal[B]` exposes `backend`, `viewportArea` and `frameCount`; `draw` takes `proc(frame:var Frame)` and returns a `CompletedFrame` whose `buffer` accessor reads the committed buffer in place (copy it to keep a frame).

`Frame` exposes `area`, `count`, and `buffer:ptr Buffer`, plus generic widget renderers and `setCursorPosition`. Keep a frame within its borrow scope. `CompletedFrame.buffer` is the rendered viewport; `CompletedFrame.area` is the last terminal area (the fixed area for a fixed viewport). Count starts at zero and wraps as uint64.

`draw` resets/autoresizes before rendering, as `beginFrame` does on its own; `applyBuffer`/`applyBufferWithCursor` present the existing current buffer. Both commit only after successful output. `getFrame`, `currentBufferMut`, `flush`, and `swapBuffers` support manual presentation: terminal `flush` emits differences only, backend `flush` flushes output, and `swapBuffers` commits without counting a frame. Cursor access, `size`, `windowSize`, `resize`, `autoresize`, `clear`, `invalidate`, and inline `insertBefore(height,proc(buffer:var Buffer))` are public. Initial blank buffers emit only actual differences, matching upstream; `invalidate` requests an explicit repaint.

Render seams (Canopy extensions). `Style.fgAlpha`/`bgAlpha: Option[uint8]` belong to the color beside them: `patch` copies an overlay color with its alpha, and an overlay alpha alone restyles the base color. `Cell.setStyle` blends per channel as `(s*a + d*(255-a) + 127) div 255`, resolving non-RGB colors with `toRgb(color, channel)` through the thread's `TerminalPalette`; alpha 255 and an absent alpha store the color unchanged. `blit(dst, src, srcRect, dstPos, alpha=255)` and `blitIf(..., predicate, alpha)` take absolute coordinates and clip to both buffers. `Offscreen` holds `buffer`; `frame(var Offscreen)` borrows it. `measure(widget, width: int): int` is the height contract, found by `mixin` like `render`. `addFrameHook(terminal, onBegin: proc(frame: var Frame), onEnd: proc(frame: var Frame): bool): FrameHookId`; a frame renders at most twice.

Runtime seams (Canopy extensions). `OutputSink(write, flush)` from `canopy/runtime/backends/sink`; `initAnsiBackend(sink, size, ...)` and `initInput(sink, size, capabilities)` use one in place of a file, with `sinkSize`/`resize` for the size and `feed` for input. `TerminalState.apply(reply): bool` decodes one reply and adds to `changed`; `stateQuerySequence(set[TerminalQuery])` ends with DA1 and is empty for an empty set. `Timers.after/every(now, duration, callback): TimerId`, `nextDue`, `takeDue(now)`; `Ticks.subscribe(now, fps, callback): TickId`, `nextDue`, `run(now)`. Neither reads a clock. `App.next` order after a poll: animator, replies, signals, timers, ticks. A source takes part through `takeReplies(source): seq[string]`, `write(source, data)`, `takeSignals(source): set[LifecycleSignal]` and `inputClock(source)`, each found with `compiles`.

Recording (Canopy extension). `RecordingTerminal[B]` holds `inner: B` and `recording: Recording` (a ref shared with `App.recording`); it forwards every backend call, and optional ones only when `B` has them. A frame opens at the first `draw`, clear or frame-hook begin and closes at `flush`. `RecordedFrame(at, drawTime, size, clear, updates, cursor, bytes, byteCount)`; `RecordedEvent(at, event)`; times are `Duration`s since `restart`, read from `recording.clock`, which `app.record` sets to the event source's `inputClock` when it has one. `paused` drops frames, events and bytes; `restart` keeps `paused`.

## Optional input
`canopy/runtime/terminal/input` exports `Input`, `InputParser`, `Event`, keyboard/mouse enums, and `InputCapabilities`. `initInput`, `init`/`restore` and `withInput` manage native modes and event reporting. `read` blocks; `poll(timeoutMs)` returns `Option[Event]` (zero nonblocking, negative blocking). `feed`, `nextEvent` and `drain` expose the incremental parser. Unsupported sequences retain their raw bytes. `EscapeTimeoutMs` and `SequenceTimeoutMs` bound unfinished sequences; `enableLifecycleSignals`/`takeSignals`/`raiseDefault` report SIGINT, SIGTERM, SIGHUP, SIGTSTP and SIGCONT. See [input](input.md) for event and capability semantics.

## Reference schema (reference worker)
Checked-in JSON fixtures: versioned root with pinned dependencies and cases. Each case has `name`, `kind`, `input`, and `expected`. Rendering expected includes `area`, row-major complete cells (`symbol`, named/tagged colors, modifiers, `skip`), `cursor` nullable, and `state` when applicable. Layout expected includes segments and spacers. Unicode expected includes graphemes and width. Define exact serialization in `docs/reference.md`; reference adapter tests translate JSON explicitly, independent of runtime JSON format.

## Highlighters

Highlighter receives the whole source and normalized language and returns Capture
values with UTF-8 byte offsets. Endpoints are exclusive. The most specific dotted
scope wins overlaps. Retain a treeHighlighter closure between calls on one thread
to reuse syntax trees on append.

A flex tree owns per-frame nodes. Layout returns one rectangle per insertion,
including empty placeholders for hidden nodes and contents wrappers. The cache
uses styles, geometry, child order and explicit measurement revisions. A measured
node with no revision disables caching for that tree.
