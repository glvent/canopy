## Records what a backend draws, and when (Canopy extension). Not re-exported by `import canopy`.
##
## `RecordingTerminal` wraps any backend and passes every call on to it. Between two flushes it
## collects one `RecordedFrame`: the cells the terminal changed, whether it cleared the screen,
## where the cursor ended up, how long the frame took and, when the inner backend writes to a
## `recordingSink`, the bytes it wrote. `App.record` (in `canopy/ui/app`) also records the
## events the loop returned and starts each frame's clock before the application renders.
##
## A recording can then be:
##
## - replayed into any backend with `replay`,
## - rebuilt into the screen after any frame with `frameBuffer`, and drawn as SVG with `toSvg`,
## - exported as an asciicast v2 file with `toAsciicast`, for asciinema and its players,
## - saved and loaded as JSON with `toJson` and `recordingFromJson`,
## - summed up with `stats`: frames, cells changed, bytes written, draw times and time to first
##   draw.
##
## ```nim
## let recording = newRecording()
## var backend = initRecordingTerminal(initAnsiBackend(recordingSink(recording,
##   initOutputSink(proc(data: string) = stdout.write data)), initSize(80, 24)), recording)
## ```
##
## Scrolling (`appendLines`, `scrollRegionUp`, `scrollRegionDown`) reaches the inner backend and
## its bytes are recorded, but `frameBuffer`, `replay` and `toSvg` do not move rows, so the
## screens they rebuild for an inline viewport that scrolled are approximate. A fullscreen
## viewport never scrolls.
import std/[json, monotimes, options, strutils, times]

import ../../core/layout/geometry
import ../../core/rendering/buffer
import ../../core/styling/[style, colors]
import ../terminal/events
import ../terminal/index as terminal
import ./[types, sink, ansi]
export types, sink, options, monotimes, times

type
  RecordedFrame* = object
    ## One frame: what changed between two flushes of the backend.
    at*: Duration
      ## When the frame began, since the recording started: at its first backend call, or at
      ## `beginFrame` when a frame hook marks it before rendering.
    drawTime*: Duration
      ## From the frame's beginning to its flush.
    size*: Size
      ## The backend's size at the flush.
    clear*: bool
      ## The whole screen was cleared before `updates` were drawn.
    updates*: seq[CellUpdate]
      ## The cells drawn, in order, including the blanks of a partial clear.
    cursor*: Option[Position]
      ## Where the cursor was left, or none when it was hidden.
    bytes*: string
      ## What the inner backend wrote to a `recordingSink` during the frame, when that sink keeps
      ## bytes. Bytes written between frames, such as entering the alternate screen, go with the
      ## next frame.
    byteCount*: int
      ## How many bytes it wrote, whether kept or not.
  RecordedEvent* = object
    at*: Duration ## Since the recording started.
    event*: Event
  Recording* = ref object
    ## Shared by the `RecordingTerminal`, a `recordingSink` and `App.record`.
    size*: Size
      ## The screen size when the recording started; each frame has its own.
    started*: MonoTime
    clock*: proc(): MonoTime {.closure.}
      ## Where time comes from; nil means `getMonoTime`. `App.record` sets the event source's
      ## clock, so a recording made on a `ScriptedInput` runs in its virtual time.
    keepBytes*: bool
      ## Whether a `recordingSink` keeps the bytes or only counts them. On by default.
    paused*: bool
      ## While set, nothing is recorded: calls still reach the inner backend, but no frame,
      ## event or byte is kept. Resuming leaves a gap, so `restart` and redraw the whole screen
      ## (`Terminal.clear`) when the screens must be rebuilt.
    frames*: seq[RecordedFrame]
    events*: seq[RecordedEvent]
    open: bool
    pending: RecordedFrame
    pendingStart: MonoTime
    pendingBytes: string
    pendingByteCount: int
    cursor: Position
    cursorVisible: bool
  RecordingTerminal*[B] = object
    ## A backend that passes every call on to `inner` and records it in `recording`.
    inner*: B
    recording*: Recording
  FrameStats* = object
    frames*: int
    cellsChanged*: int ## Cells drawn in all frames.
    bytesWritten*: int ## Bytes counted by a `recordingSink`; 0 without one.
    firstDraw*: Option[Duration]
      ## From the start of the recording to the end of the first frame that drew a cell.
    totalDrawTime*, meanDrawTime*, maxDrawTime*: Duration

proc now(recording: Recording): MonoTime =
  if recording.clock != nil: recording.clock() else: getMonoTime()

proc newRecording*(size = initSize(0, 0), clock: proc(): MonoTime {.closure.} = nil): Recording =
  ## An empty recording that starts now. `initRecordingTerminal` fills in an empty size.
  result = Recording(size: size, clock: clock, keepBytes: true, cursorVisible: true)
  result.started = result.now()

proc restart*(recording: Recording) =
  ## Forgets every frame and event and starts the clock again. `paused` stays as it is.
  recording.frames.setLen(0)
  recording.events.setLen(0)
  recording.open = false
  recording.pending = RecordedFrame()
  recording.pendingBytes.setLen(0)
  recording.pendingByteCount = 0
  recording.started = recording.now()

proc beginFrame*(recording: Recording) =
  ## Marks the start of a frame, so `drawTime` covers rendering as well as output. Does nothing
  ## when a frame is already open. `trackFrames` calls it from a frame hook.
  if recording.open or recording.paused: return
  recording.open = true
  recording.pendingStart = recording.now()

proc recordEvent*(recording: Recording, event: Event) =
  ## Adds an event at the current time, unless paused. `App.record` adds every event `next`
  ## returns.
  if recording.paused: return
  recording.events.add RecordedEvent(at: recording.now() - recording.started, event: event)

proc endFrame(recording: Recording, size: Size) =
  if not recording.open: return
  var frame = move recording.pending
  frame.at = recording.pendingStart - recording.started
  frame.drawTime = recording.now() - recording.pendingStart
  frame.size = size
  frame.cursor = if recording.cursorVisible: some(recording.cursor) else: none(Position)
  frame.bytes = move recording.pendingBytes
  frame.byteCount = recording.pendingByteCount
  recording.frames.add frame
  recording.pending = RecordedFrame()
  recording.pendingBytes = ""
  recording.pendingByteCount = 0
  recording.open = false

proc recordingSink*(recording: Recording, downstream = OutputSink()): OutputSink =
  ## A sink that counts, and with `keepBytes` keeps, every byte for the frame being recorded,
  ## then passes it on to `downstream` when that is set. Give it to `initAnsiBackend(sink, size)`
  ## and wrap that backend in a `RecordingTerminal` over the same recording.
  OutputSink(
    write: proc(data: string) =
      if recording.paused:
        if downstream.isSet: downstream.write(data)
        return
      recording.pendingByteCount += data.len
      if recording.keepBytes: recording.pendingBytes.add data
      if downstream.isSet: downstream.write(data),
    flush: proc() = downstream.flushSink())

proc trackFrames*[B](terminal: var Terminal[B], recording: Recording): FrameHookId {.discardable.} =
  ## Adds a frame hook that starts each frame's clock before the application renders. Every
  ## frame `Terminal.draw` renders is then recorded, even one that changes nothing.
  terminal.addFrameHook(onBegin = proc(frame: var Frame) = recording.beginFrame())

proc initRecordingTerminal*[B](inner: sink B, recording: Recording): RecordingTerminal[B] =
  ## Wraps `inner`. When `recording.size` is empty it becomes `inner`'s size.
  mixin size
  result = RecordingTerminal[B](inner: inner, recording: recording)
  if recording.size.width == 0 and recording.size.height == 0:
    recording.size = size(result.inner)

# The backend interface. Every call goes to `inner`; those that change the screen open a frame,
# and `flush` closes it.

proc size*[B](backend: var RecordingTerminal[B]): Size =
  mixin size
  size(backend.inner)

proc draw*[B](backend: var RecordingTerminal[B], updates: openArray[CellUpdate]) =
  mixin draw
  if updates.len > 0: backend.recording.beginFrame()
  if backend.recording.open:
    for update in updates: backend.recording.pending.updates.add update
  draw(backend.inner, updates)

proc flush*[B](backend: var RecordingTerminal[B]) =
  mixin flush, size
  flush(backend.inner)
  backend.recording.endFrame(size(backend.inner))

proc getCursorPosition*[B](backend: var RecordingTerminal[B]): Position =
  mixin getCursorPosition
  result = getCursorPosition(backend.inner)
  backend.recording.cursor = result

proc setCursorPosition*[B](backend: var RecordingTerminal[B], position: Position) =
  mixin setCursorPosition
  setCursorPosition(backend.inner, position)
  backend.recording.cursor = position

proc hideCursor*[B](backend: var RecordingTerminal[B]) =
  mixin hideCursor
  hideCursor(backend.inner)
  backend.recording.cursorVisible = false

proc showCursor*[B](backend: var RecordingTerminal[B]) =
  mixin showCursor
  showCursor(backend.inner)
  backend.recording.cursorVisible = true

proc clearAll(recording: Recording) =
  recording.beginFrame()
  if not recording.open: return
  recording.pending.clear = true
  recording.pending.updates.setLen(0)

proc clear*[B](backend: var RecordingTerminal[B]) =
  mixin clear
  clear(backend.inner)
  backend.recording.clearAll()
  backend.recording.cursor = initPosition(0, 0)

proc clearCells(recording: Recording, area: Rect) =
  recording.beginFrame()
  if not recording.open: return
  for p in area.positions: recording.pending.updates.add (p.x, p.y, initCell())

proc clearRegion*[B](backend: var RecordingTerminal[B], area: Rect) =
  mixin clearRegion, size
  clearRegion(backend.inner, area)
  let dimensions = size(backend.inner)
  backend.recording.clearCells(area.intersection(initRect(0, 0, dimensions.width,
    dimensions.height)))

proc clearRegion*[B](backend: var RecordingTerminal[B], kind: ClearType) =
  mixin clearRegion, size
  clearRegion(backend.inner, kind)
  let recording = backend.recording
  if kind == ClearType.All:
    recording.clearAll()
    return
  let dimensions = size(backend.inner)
  let cursor = recording.cursor
  let width = dimensions.width
  let below = max(0, dimensions.height - cursor.y - 1)
  case kind
  of ClearType.All: discard
  of ClearType.AfterCursor:
    recording.clearCells(initRect(cursor.x, cursor.y, max(0, width - cursor.x), 1))
    recording.clearCells(initRect(0, cursor.y + 1, width, below))
  of ClearType.BeforeCursor:
    recording.clearCells(initRect(0, 0, width, cursor.y))
    recording.clearCells(initRect(0, cursor.y, min(width, cursor.x + 1), 1))
  of ClearType.CurrentLine:
    recording.clearCells(initRect(0, cursor.y, width, 1))
  of ClearType.UntilNewLine:
    recording.clearCells(initRect(cursor.x, cursor.y, max(0, width - cursor.x), 1))

proc init*[B](backend: var RecordingTerminal[B]) =
  mixin init
  init(backend.inner)

proc restore*[B](backend: var RecordingTerminal[B]) =
  mixin restore
  restore(backend.inner)

proc appendLines*[B](backend: var RecordingTerminal[B], lines: int) =
  mixin appendLines
  backend.recording.beginFrame()
  appendLines(backend.inner, lines)

proc scrollRegionUp*[B](backend: var RecordingTerminal[B], top, bottom, lines: int) =
  mixin scrollRegionUp
  backend.recording.beginFrame()
  scrollRegionUp(backend.inner, top, bottom, lines)

proc scrollRegionDown*[B](backend: var RecordingTerminal[B], top, bottom, lines: int) =
  mixin scrollRegionDown
  backend.recording.beginFrame()
  scrollRegionDown(backend.inner, top, bottom, lines)

# Optional calls. Each compiles only when `inner` has it, so `Terminal`'s `when compiles` checks
# see the same set of calls through the wrapper as on the inner backend.

proc windowSize*[B](backend: var RecordingTerminal[B]): WindowSize =
  mixin windowSize
  windowSize(backend.inner)

proc setCursorStyle*[B](backend: var RecordingTerminal[B], style: CursorStyle) =
  mixin setCursorStyle
  setCursorStyle(backend.inner, style)

proc setTitle*[B](backend: var RecordingTerminal[B], title: string) =
  mixin setTitle
  setTitle(backend.inner, title)

proc copyToClipboard*[B](backend: var RecordingTerminal[B], text: string) =
  mixin copyToClipboard
  copyToClipboard(backend.inner, text)

proc write*[B](backend: var RecordingTerminal[B], data: string) =
  mixin write
  backend.recording.beginFrame()
  write(backend.inner, data)

# Rebuilding, replaying and summing up.

proc apply(buffer: var Buffer, frame: RecordedFrame) =
  let area = initRect(0, 0, frame.size.width, frame.size.height)
  if buffer.area != area: buffer.resize(area)
  if frame.clear: buffer.reset()
  for update in frame.updates:
    if buffer.area.contains(update.x, update.y): buffer[update.x, update.y] = update.cell

iterator screens*(recording: Recording): (int, Buffer) =
  ## Yields each frame's index and the screen after it, rebuilt from an empty screen.
  var buffer = initBuffer(initRect(0, 0, recording.size.width, recording.size.height))
  for i, frame in recording.frames:
    buffer.apply(frame)
    yield (i, buffer)

proc frameBuffer*(recording: Recording, index = -1): Buffer =
  ## The screen after frame `index`, rebuilt from an empty screen; a negative index counts from
  ## the end, so -1 is the last frame. With no frames, an empty screen of `recording.size`.
  ## Raises `IndexDefect` for an index out of range.
  result = initBuffer(initRect(0, 0, recording.size.width, recording.size.height))
  if recording.frames.len == 0: return
  let last = if index < 0: recording.frames.len + index else: index
  if last < 0 or last >= recording.frames.len:
    raise newException(IndexDefect, "no frame " & $index & " in " & $recording.frames.len)
  for i in 0..last: result.apply(recording.frames[i])

proc replay*[B](recording: Recording, backend: var B,
    wait: proc(delay: Duration) {.closure.} = nil) =
  ## Draws every frame into `backend`, which must be initialized: a resize when the frame's
  ## size differs and the backend has `resize(width, height)`, a clear, the cells, the cursor and
  ## a flush. `wait`, when given, is called with the time between one frame's start and the
  ## next, so `proc(d: Duration) = sleep(d.inMilliseconds.int)` replays at the recorded pace.
  mixin draw, flush, clear, size, setCursorPosition, hideCursor, showCursor
  var previous = initDuration()
  for i, frame in recording.frames:
    if wait != nil and i > 0: wait(frame.at - previous)
    previous = frame.at
    when compiles(resize(backend, frame.size.width, frame.size.height)):
      if size(backend) != frame.size: resize(backend, frame.size.width, frame.size.height)
    if frame.clear: clear(backend)
    if frame.updates.len > 0: draw(backend, frame.updates)
    if frame.cursor.isSome:
      setCursorPosition(backend, frame.cursor.get)
      showCursor(backend)
    else: hideCursor(backend)
    flush(backend)

proc stats*(recording: Recording): FrameStats =
  ## Sums up the frames.
  result.frames = recording.frames.len
  for frame in recording.frames:
    result.cellsChanged += frame.updates.len
    result.bytesWritten += frame.byteCount
    result.totalDrawTime += frame.drawTime
    if frame.drawTime > result.maxDrawTime: result.maxDrawTime = frame.drawTime
    if result.firstDraw.isNone and frame.updates.len > 0:
      result.firstDraw = some(frame.at + frame.drawTime)
  if result.frames > 0:
    result.meanDrawTime = initDuration(nanoseconds = result.totalDrawTime.inNanoseconds div
      result.frames)

proc `$`*(stats: FrameStats): string =
  ## One line, with times in microseconds.
  let first = if stats.firstDraw.isSome: $stats.firstDraw.get.inMicroseconds & "us" else: "none"
  $stats.frames & " frames, " & $stats.cellsChanged & " cells, " & $stats.bytesWritten &
    " bytes, first draw " & first & ", mean draw " & $stats.meanDrawTime.inMicroseconds &
    "us, max draw " & $stats.maxDrawTime.inMicroseconds & "us"

# asciicast v2: https://docs.asciinema.org/manual/asciicast/v2/

func keyBytes(key: KeyEvent): string =
  if key.kind == KeyEventKind.Release: return ""
  case key.code
  of KeyCode.Character: key.text
  of KeyCode.Enter: "\r"
  of KeyCode.Tab: "\t"
  of KeyCode.BackTab: "\e[Z"
  of KeyCode.Backspace: "\x7f"
  of KeyCode.Escape: "\e"
  of KeyCode.Up: "\e[A"
  of KeyCode.Down: "\e[B"
  of KeyCode.Right: "\e[C"
  of KeyCode.Left: "\e[D"
  of KeyCode.Home: "\e[H"
  of KeyCode.End: "\e[F"
  of KeyCode.PageUp: "\e[5~"
  of KeyCode.PageDown: "\e[6~"
  of KeyCode.Insert: "\e[2~"
  of KeyCode.Delete: "\e[3~"
  of KeyCode.Function: ""

func seconds(at: Duration): string =
  formatFloat(at.inNanoseconds.float / 1e9, ffDecimal, 6)

proc castLine(at: Duration, code, data: string): string =
  "[" & seconds(at) & ", " & $(%code) & ", " & $(%data) & "]\n"

proc toAsciicast*(recording: Recording, term = "xterm-256color"): string =
  ## The recording as an asciicast v2 file: a header, then one `"o"` line per frame that wrote
  ## something, an `"r"` line per `Resize` event and an `"i"` line per key or paste event, in
  ## time order. A frame's output is its recorded bytes; a frame recorded without a
  ## `recordingSink` is encoded with an `AnsiBackend` in true color. The header has no timestamp,
  ## so the same recording always gives the same file.
  result = $(%*{"version": 2, "width": recording.size.width, "height": recording.size.height,
    "env": {"TERM": term}}) & "\n"
  let encoded = new string
  var encoder = initAnsiBackend(bufferSink(encoded), recording.size, alternateScreen = false,
    synchronizedOutput = false)
  var e = 0
  proc addEvents(output: var string, until: Duration, inclusive: bool) =
    while e < recording.events.len and (recording.events[e].at < until or
        (inclusive and recording.events[e].at == until)):
      let item = recording.events[e]
      case item.event.kind
      of EventKind.Resize:
        output.add castLine(item.at, "r", $item.event.width & "x" & $item.event.height)
      of EventKind.Key:
        let data = keyBytes(item.event.key)
        if data.len > 0: output.add castLine(item.at, "i", data)
      of EventKind.Paste: output.add castLine(item.at, "i", item.event.text)
      else: discard
      inc e
  for frame in recording.frames:
    result.addEvents(frame.at, inclusive = true)
    var data = frame.bytes
    if data.len == 0:
      encoded[].setLen(0)
      encoder.sinkSize = frame.size
      if frame.clear: encoded[].add "\e[0m\e[2J"
      if frame.updates.len > 0: encoder.draw(frame.updates)
      if frame.cursor.isSome:
        encoder.setCursorPosition(frame.cursor.get); encoder.showCursor()
      elif frame.clear or frame.updates.len > 0: encoder.hideCursor()
      data = encoded[]
    if data.len > 0: result.add castLine(frame.at + frame.drawTime, "o", data)
  result.addEvents(initDuration(days = 365_000), inclusive = true)

# SVG.

func hex(rgb: Rgb): string =
  "#" & toHex(rgb[0].int, 2).toLowerAscii & toHex(rgb[1].int, 2).toLowerAscii &
    toHex(rgb[2].int, 2).toLowerAscii

func escapeXml(text: string): string =
  for c in text:
    case c
    of '&': result.add "&amp;"
    of '<': result.add "&lt;"
    of '>': result.add "&gt;"
    of '"': result.add "&quot;"
    of '\'': result.add "&apos;"
    elif c < ' ' or c == '\x7f': discard
    else: result.add c

proc colorsOf(cell: Cell): tuple[fg, bg: Rgb] =
  result = (toRgb(cell.fg, ColorChannel.Foreground), toRgb(cell.bg, ColorChannel.Background))
  if Modifier.Reversed in cell.modifiers: swap(result.fg, result.bg)
  if Modifier.Hidden in cell.modifiers: result.fg = result.bg

proc toSvg*(buffer: Buffer, palette = terminalPalette(), cellWidth = 9, cellHeight = 18,
    fontSize = 14, fontFamily = "ui-monospace, Menlo, Consolas, monospace"): string =
  ## Draws `buffer` as a standalone SVG image: one rectangle per run of cells with the same
  ## background, and one text element per glyph at its cell, so wide characters and missing
  ## fonts cannot shift the columns after them. Colors resolve through `palette`. Bold, Italic,
  ## Underlined, CrossedOut, Dim, Reversed and Hidden are drawn; blinking is not.
  let saved = terminalPalette()
  setTerminalPalette(palette)
  defer: setTerminalPalette(saved)
  let area = buffer.area
  let width = area.width * cellWidth
  let height = area.height * cellHeight
  let baseline = cellHeight - (cellHeight - fontSize) div 2 - fontSize div 5
  result = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"" & $width & "\" height=\"" &
    $height & "\" viewBox=\"0 0 " & $width & " " & $height & "\" font-family=\"" &
    escapeXml(fontFamily) & "\" font-size=\"" & $fontSize & "\">\n"
  result.add "<rect width=\"100%\" height=\"100%\" fill=\"" & hex(palette.bg) & "\"/>\n"
  for row in 0..<area.height:
    let y = area.y + row
    var x = 0
    while x < area.width:
      let bg = colorsOf(buffer[area.x + x, y]).bg
      var run = 1
      while x + run < area.width and colorsOf(buffer[area.x + x + run, y]).bg == bg: inc run
      if bg != palette.bg:
        result.add "<rect x=\"" & $(x * cellWidth) & "\" y=\"" & $(row * cellHeight) &
          "\" width=\"" & $(run * cellWidth) & "\" height=\"" & $cellHeight & "\" fill=\"" &
          hex(bg) & "\"/>\n"
      x += run
  for row in 0..<area.height:
    let y = area.y + row
    var x = 0
    while x < area.width:
      let cell = buffer[area.x + x, y]
      let step = max(1, cell.cellWidth)
      let symbol = cell.symbol
      if not cell.skip and symbol.strip.len > 0 and Modifier.Hidden notin cell.modifiers:
        var attributes = " fill=\"" & hex(colorsOf(cell).fg) & "\""
        if Modifier.Bold in cell.modifiers: attributes.add " font-weight=\"bold\""
        if Modifier.Italic in cell.modifiers: attributes.add " font-style=\"italic\""
        var decoration: seq[string]
        if Modifier.Underlined in cell.modifiers: decoration.add "underline"
        if Modifier.CrossedOut in cell.modifiers: decoration.add "line-through"
        if decoration.len > 0:
          attributes.add " text-decoration=\"" & decoration.join(" ") & "\""
        if Modifier.Dim in cell.modifiers: attributes.add " opacity=\"0.5\""
        result.add "<text x=\"" & $(x * cellWidth) & "\" y=\"" & $(row * cellHeight + baseline) &
          "\"" & attributes & ">" & escapeXml(symbol) & "</text>\n"
      x += step
  result.add "</svg>\n"

proc toSvg*(recording: Recording, frame = -1, palette = terminalPalette()): string =
  ## The screen after `frame` (-1: the last) as SVG; see `frameBuffer`.
  toSvg(recording.frameBuffer(frame), palette)

# JSON, version 1. Cells keep their symbol and style; hyperlinks are dropped, as in `Style` JSON.

proc modifiersJson(modifiers: KeyModifiers): JsonNode =
  result = newJArray()
  for m in modifiers: result.add %($m)

proc modifiersFromJson(node: JsonNode): KeyModifiers =
  for m in node: result.incl parseEnum[KeyModifier](m.getStr)

proc eventJson(event: Event): JsonNode =
  ## Only the fields that belong to the event's kind are kept.
  result = %*{"kind": $event.kind}
  case event.kind
  of EventKind.Key:
    result["key"] = %*{"code": $event.key.code, "kind": $event.key.kind, "text": event.key.text,
      "functionKey": event.key.functionKey, "modifiers": modifiersJson(event.key.modifiers)}
  of EventKind.Mouse:
    let m = event.mouse
    result["mouse"] = %*{"kind": $m.kind,
      "button": (if m.button.isSome: %($m.button.get) else: newJNull()),
      "column": m.column, "row": m.row, "modifiers": modifiersJson(m.modifiers)}
  of EventKind.Resize:
    result["width"] = %event.width
    result["height"] = %event.height
  of EventKind.Paste: result["text"] = %event.text
  of EventKind.Unsupported: result["raw"] = %event.raw
  of EventKind.FocusGained, EventKind.FocusLost, EventKind.Wake: discard

proc eventFromJson(node: JsonNode): Event =
  result.kind = parseEnum[EventKind](node["kind"].getStr)
  case result.kind
  of EventKind.Key:
    let k = node["key"]
    result.key = KeyEvent(code: parseEnum[KeyCode](k["code"].getStr),
      kind: parseEnum[KeyEventKind](k["kind"].getStr), text: k["text"].getStr,
      functionKey: k["functionKey"].getInt, modifiers: modifiersFromJson(k["modifiers"]))
  of EventKind.Mouse:
    let m = node["mouse"]
    result.mouse = MouseEvent(kind: parseEnum[MouseEventKind](m["kind"].getStr),
      column: m["column"].getInt, row: m["row"].getInt,
      modifiers: modifiersFromJson(m["modifiers"]))
    if m["button"].kind == JString:
      result.mouse.button = some(parseEnum[MouseButton](m["button"].getStr))
  of EventKind.Resize:
    result.width = node["width"].getInt
    result.height = node["height"].getInt
  of EventKind.Paste: result.text = node["text"].getStr
  of EventKind.Unsupported: result.raw = node["raw"].getStr
  of EventKind.FocusGained, EventKind.FocusLost, EventKind.Wake: discard

proc toJson*(recording: Recording): JsonNode =
  ## The frames and events as JSON, for saving a recording and loading it with
  ## `recordingFromJson`. Times are in nanoseconds.
  var frames = newJArray()
  for frame in recording.frames:
    var updates = newJArray()
    for update in frame.updates:
      updates.add %*[update.x, update.y, update.cell.symbol, toJson(update.cell.style)]
    let cursor = if frame.cursor.isSome: %*[frame.cursor.get.x, frame.cursor.get.y]
      else: newJNull()
    frames.add %*{"at": frame.at.inNanoseconds, "drawTime": frame.drawTime.inNanoseconds,
      "width": frame.size.width, "height": frame.size.height, "clear": frame.clear,
      "cursor": cursor, "byteCount": frame.byteCount, "bytes": frame.bytes, "updates": updates}
  var events = newJArray()
  for item in recording.events:
    events.add %*{"at": item.at.inNanoseconds, "event": eventJson(item.event)}
  %*{"version": 1, "width": recording.size.width, "height": recording.size.height,
    "frames": frames, "events": events}

proc recordingFromJson*(node: JsonNode): Recording =
  ## Loads what `toJson` saved. Raises `ValueError` for another version and `KeyError` or
  ## `JsonKindError` for a malformed document.
  if node{"version"}.getInt(-1) != 1:
    raise newException(ValueError, "not a version 1 Canopy recording")
  result = newRecording(initSize(node["width"].getInt, node["height"].getInt))
  for item in node["frames"]:
    var frame = RecordedFrame(at: initDuration(nanoseconds = item["at"].getBiggestInt),
      drawTime: initDuration(nanoseconds = item["drawTime"].getBiggestInt),
      size: initSize(item["width"].getInt, item["height"].getInt),
      clear: item["clear"].getBool, byteCount: item["byteCount"].getInt,
      bytes: item["bytes"].getStr)
    if item["cursor"].kind == JArray:
      frame.cursor = some(initPosition(item["cursor"][0].getInt, item["cursor"][1].getInt))
    for update in item["updates"]:
      var cell = initCell(update[2].getStr)
      cell.setStyle(styleFromJson(update[3]))
      frame.updates.add (update[0].getInt, update[1].getInt, cell)
    result.frames.add frame
  for item in node["events"]:
    result.events.add RecordedEvent(at: initDuration(nanoseconds = item["at"].getBiggestInt),
      event: eventFromJson(item["event"]))

proc setPointer*[B](backend: var RecordingTerminal[B], shape: PointerShape) =
  ## Set the mouse pointer shape.
  mixin setPointer
  when compiles(setPointer(backend.inner, shape)): setPointer(backend.inner, shape)

proc setThemeUpdates*[B](backend: var RecordingTerminal[B], enabled: bool) =
  ## Subscribe to color-scheme changes for this terminal session.
  mixin setThemeUpdates
  when compiles(setThemeUpdates(backend.inner, enabled)): setThemeUpdates(backend.inner, enabled)

proc notify*[B](backend: var RecordingTerminal[B], protocol: NotificationProtocol, body: string, title = "") =
  ## Send a desktop notification using the selected protocol.
  mixin notify
  when compiles(notify(backend.inner, protocol, body, title)): notify(backend.inner, protocol, body, title)

proc reportStatus*[B](backend: var RecordingTerminal[B], status: ProgramStatus) =
  ## Report program status directly to the terminal.
  mixin reportStatus
  when compiles(reportStatus(backend.inner, status)): reportStatus(backend.inner, status)

proc reportResume*[B](backend: var RecordingTerminal[B], report: ProgramResume, token: string) =
  ## Report a resume command directly to the terminal.
  mixin reportResume
  when compiles(reportResume(backend.inner, report, token)): reportResume(backend.inner, report, token)

proc writeGraphics*[B](backend: var RecordingTerminal[B], data: string) =
  ## Send graphics commands through the configured multiplexer.
  mixin writeGraphics
  when compiles(writeGraphics(backend.inner, data)): writeGraphics(backend.inner, data)
