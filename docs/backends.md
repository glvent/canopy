# Backends

Canopy renders through a structural backend contract. A backend supplies
`draw`, `flush`, `size`, cursor visibility and positioning, clearing,
scroll-region operations, and `appendLines`. Methods raise their underlying
I/O error. The terminal commits its previous buffer only after the complete
backend operation succeeds.

## ANSI backend

Import `canopy/runtime/backends/ansi` and construct it with:

```nim
var backend = initAnsiBackend(
  output = stdout,
  input = stdin,
  alternateScreen = true,
  rawMode = true,
  colorDepth = detectColorDepth(),
  synchronizedOutput = true,
)
backend.init()
try:
  # use backend through Terminal or call the backend contract directly
  discard
finally:
  backend.restore()
```

`init` and `restore` are explicit and idempotent. Initialization first saves
the native terminal state and then enters the alternate screen when requested.
If initialization fails, it restores any saved native state before re-raising.
Restoration attempts both ANSI cleanup and native mode restoration; it reports
the first error after both cleanup paths have run. Scoped terminal helpers use
this lifecycle for normal returns, exceptions, and handled interrupts.

The backend emits ANSI/VT sequences for named, indexed, and RGB foreground and
background colors, underline color, and every Canopy text modifier. It handles
Unicode cell width, explicit skipped cells, cursor visibility and position,
complete and rectangular clears, bottom-exclusive scrolling regions, and line
insertion for inline viewports. `getCursorPosition` returns the position tracked
from backend operations. Its first call queries an attached terminal and then
tracks later backend operations; applications that write independently to the
same stream must reposition the backend before the next frame. `windowSize`
returns both character-cell and pixel dimensions. `ClearType` exposes whole
screen, before/after cursor, current-line, and until-end-of-line clears.

`draw` writes each batch of updates in a single write. It moves the cursor only
when a cell does not directly follow the previous single-width cell on the same
row, and emits SGR only when the style changes: a color-only change sets just
those colors, while a modifier change emits a complete reset sequence. Cursor
and style tracking start fresh on every `draw` call, so output written between
frames cannot desynchronize them. `ansiStyle(cell)` and
`ansiStyle(cell, depth)` return the complete, reset-prefixed sequence for one
cell; Reset colors add no parameters after the leading reset.

### Writing to a sink

`initAnsiBackend(sink, size, ...)` takes an `OutputSink` from `canopy/runtime/backends/sink`
in place of the output file. Every byte goes to the sink's `write` proc and `flush` calls its
`flush` proc. The backend touches no terminal mode, reports `sinkSize` as its size (assign it
on a resize) and tracks the cursor from what it wrote. `bufferSink(target)` appends to a
`ref string`.

### Recording

`initRecordingTerminal(inner, recording)` from `canopy/runtime/backends/recording` wraps any
backend and passes every call on to it. Each flush that wrote something becomes a
`RecordedFrame` in the shared `Recording`: the cells drawn, whether the screen was cleared
(partial clears become blank cells), the cursor if visible, the size, the time since the
recording started and the time the frame took. `trackFrames(terminal, recording)`, which
`App.record` calls, also keeps frames that changed nothing. To count the bytes a frame wrote,
give an `AnsiBackend` the sink `recordingSink(recording, downstream)`; `keepBytes = false`
counts them without keeping them. A file-mode `AnsiBackend` writes past the sink, so its frames
record no bytes.

`paused` stops recording while calls still reach the inner backend. Frames hold only changed
cells, so after a pause call `restart` and redraw everything (`Terminal.clear`) to make the
next frame a full screen. `frameBuffer(i)` rebuilds the screen after frame `i` and `replay`
draws the frames into another backend, resizing it when it can be resized. Scrolling the
terminal region (`appendLines`, `scrollRegionUp`) reaches the inner backend but is not
rebuilt. `toAsciicast` writes each frame's recorded bytes, or encodes its cells through an
`AnsiBackend` when it has none.

### Synchronized output

With `synchronizedOutput = true` (the default), the first cell a `draw` writes
opens a synchronized update (DEC private mode 2026) and the next `flush` closes
it. `Terminal` draws, positions the cursor and then flushes, so supporting
terminals paint each frame at once instead of showing a partial redraw.
Terminals without support ignore the mode. `restore` closes an update left open
by a failed frame.

### Color depth

`colorDepth` selects `ColorDepth.TrueColor`, `Ansi256`, `Ansi16` or
`Monochrome`. Colors the terminal cannot show are replaced with the nearest
available one before output: RGB maps to the 256-color cube or gray ramp, and
RGB or indexed colors map to the 16 named colors by the xterm default palette.
`Monochrome` emits no colors but keeps modifiers. `downsample`,
`nearestAnsi256`, `nearestAnsi16` and `paletteRgb` in
`canopy/core/styling/colordepth` expose the conversions.

`detectColorDepth()` reads the environment when the backend is constructed:

1. A non-empty `NO_COLOR`, or `TERM=dumb`, selects `Monochrome`.
2. `COLORTERM=truecolor` or `24bit`, a `TERM` ending in `-direct`, a known
   truecolor `TERM` (kitty, Ghostty, WezTerm, Alacritty, foot), a known
   `TERM_PROGRAM` (iTerm2, WezTerm, Ghostty, VS Code) or `WT_SESSION` selects
   `TrueColor`.
3. A `TERM` containing `256color` selects `Ansi256`.
4. Anything else selects `Ansi16`, except that Windows consoles with no `TERM`
   select `TrueColor`.

`detectColorDepth(lookup)` applies the same rules to any variable lookup. Pass
`colorDepth` explicitly to override detection.

Set `alternateScreen = false` for fixed and inline views. Set `rawMode = false`
when another component owns input mode. Output may be redirected to any Nim
`File`; writes and flushes remain observable and failures are never discarded.

## Platform behavior

On POSIX systems Canopy uses `termios`, `poll`, `read`, and terminal-size
`ioctl` calls. Raw mode disables canonical input, echo, signal-generating input
characters, input translations, and output post-processing. Restore applies
the saved state immediately so cleanup cannot block on an undrained terminal
output queue.

Cursor-position replies share the input descriptor with `canopy/runtime/terminal/input`. Bytes
read beside the terminal's reply are retained by the platform layer and are
returned by the next input poll.

On Windows Canopy uses native console handles. It enables virtual-terminal
output and, when raw input is requested, virtual-terminal and window input
while disabling line, echo, and processed input. It saves and restores each
console mode independently. Redirected standard handles remain valid ANSI byte
streams and use an 80 by 24 size fallback when no console window is available.

Custom backends may be value types. They should implement the signatures in
`docs/interfaces.md`, treat `bottom` as exclusive in scrolling methods, and
raise on failed operations.

## Terminal protocols

Use the notification protocol from the capability reply with
    terminal.notify(caps.notification, "Build finished", "Canopy")

CANOPY_NOTIFICATION_PROTOCOL accepts osc99, osc777, osc9 or off. It overrides OSC 99
and iTerm2 replies, which take precedence over XTVERSION and environment hints. An
unknown terminal receives no notification. Set the ANSI backend's transport to Direct,
Tmux or Screen to override local detection. Sink backends default to Direct.

Use setPointer and setThemeUpdates for mouse shape and live scheme changes. Restoration
resets both. App refreshes foreground and background on a scheme report.

reportStatus sends an OSC 7501 ProgramStatus. Only Working and Blocked accept progress
(0 through 100). Only Blocked accepts a kind. reportResume takes a ProgramResume and a
terminal token. Neither report passes through a multiplexer. Resume arguments are visible
in the terminal byte stream and in recordings. Keep secrets out of them. The token itself
is never serialized. Invalid fields raise ValueError before the first byte is written.

## Split footer

Pass splitFooter() as the viewport of a main-screen terminal. Its default height is 12
rows, capped by the screen. setFooterHeight moves the live region. writeToScrollback
queues styled lines or plain strings. A frame drains eight snapshots. Request another
frame while pendingScrollback is positive. A ScrollbackSurface can commit a growing
stable prefix without reprinting previous rows. Restoration drains the queue, clears
the live rows and puts the cursor below the last committed row.

The optional canopy/runtime/terminal/capture module redirects process stdout and stderr
to one pipe. Use startCapture before terminal setup. Pass its output to both initAnsiBackend
and initInput. Call drain while polling and submit the rows from stopCapture before
restoring the terminal. Close the capture after restoration. See examples/agent/agent.nim
for the order. The reader drops overflowing lines at 64 MiB and reports their count.
Capture is process-wide. Child processes that inherit the pipe must exit or close their
writers before stopCapture can finish. Use one capture at a time.

### Width probes and terminal identity

TerminalCapabilities.version retains the raw XTVERSION response. Use terminalName
and terminalVersion for its components and widthMethod for the selected measurement
policy. The optional widthProbeSequence writes two OSC 66 samples on row two. Use
it only on a newly entered alternate screen with at least three rows, request a
cursor report from the input parser and feed the replies into the same capability
object through DA1. Normal startup never writes these samples.

CANOPY_FORCE_WCWIDTH, CANOPY_FORCE_UNICODE and CANOPY_FORCE_NOZWJ override the
reported policy. CANOPY_FORCE_EXPLICIT_WIDTH=0 disables explicit width hints.
CANOPY_GRAPHICS=0 disables graphics inference. Direct probes and identity hints
are separate so a later identity change can discard stale hints.
