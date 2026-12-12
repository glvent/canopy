## ANSI/VT backend with native terminal mode setup on POSIX and Windows.
import std/[base64, os, strutils]

import ../../core/layout/geometry
import ../../core/styling/[style, colordepth]
import ../../core/rendering/buffer
import ./[types, sink]
import ../../internal/terminal/platform
export types, colordepth, sink

type AnsiBackend* = object
  ## `cursor` is the backend's belief about the terminal cursor; `cursorKnown` is false until a
  ## move or a query establishes it, because the position at startup is unknown.
  ## `synchronizedActive` records an open synchronized update that the next `flush` closes.
  ##
  ## With `sink` set, every byte goes to it and not to `output`, the process's terminal mode is
  ## left alone, and the size is `sinkSize`: see `initAnsiBackend(sink, size)`.
  output*, input*: File
  sink*: OutputSink
  sinkSize*: Size
  alternateScreen*, rawMode*: bool
  colorDepth*: ColorDepth
  synchronizedOutput*: bool
  hyperlinks*, underlineStyles*: bool
  initialized*, cursorVisible*: bool
  cursor*: Position
  cursorKnown: bool
  synchronizedActive: bool
  cursorStyleSet, titlePushed, pointerSet, themeUpdates: bool
  transport*: Passthrough
  notificationId: uint64
  platformState: PlatformTerminalState

const
  BeginSynchronizedUpdate = "\e[?2026h"
  EndSynchronizedUpdate = "\e[?2026l"

proc writeAll(file: File, data: string) =
  if data.len == 0: return
  let written = file.writeBuffer(unsafeAddr data[0], data.len)
  if written != data.len: raise newException(IOError, "short terminal write: " & $written & "/" & $data.len)

proc put(backend: var AnsiBackend, data: string) =
  if backend.sink.isSet: backend.sink.put(data) else: writeAll(backend.output, data)

proc flushOutput(backend: var AnsiBackend) =
  if backend.sink.isSet: backend.sink.flushSink() else: backend.output.flushFile()

proc detectColorDepth*(lookup: proc(name: string): string): ColorDepth =
  ## Color depth from environment conventions, read through `lookup`. A non-empty `NO_COLOR` or
  ## `TERM=dumb` disables color; `COLORTERM=truecolor|24bit` and known truecolor terminals
  ## enable RGB; a `256color` TERM selects the 256-color palette; anything else gets 16 colors.
  let term = lookup("TERM").toLowerAscii
  if lookup("NO_COLOR").len > 0 or term == "dumb": return ColorDepth.Monochrome
  if lookup("COLORTERM").toLowerAscii in ["truecolor", "24bit"]: return ColorDepth.TrueColor
  if term.endsWith("-direct") or term in ["xterm-kitty", "xterm-ghostty", "wezterm", "alacritty", "foot", "foot-extra"]:
    return ColorDepth.TrueColor
  if lookup("TERM_PROGRAM") in ["iTerm.app", "WezTerm", "ghostty", "vscode"] or lookup("WT_SESSION").len > 0:
    return ColorDepth.TrueColor
  if "256color" in term: return ColorDepth.Ansi256
  # Windows 10+ consoles render RGB through virtual-terminal processing and set no TERM.
  if term.len == 0 and defined(windows): ColorDepth.TrueColor else: ColorDepth.Ansi16

proc detectColorDepth*(): ColorDepth = detectColorDepth(proc(name: string): string = getEnv(name))

proc initAnsiBackend*(output: File = stdout, input: File = stdin, alternateScreen = true, rawMode = true,
    colorDepth = detectColorDepth(), synchronizedOutput = true, hyperlinks = true,
    underlineStyles = false): AnsiBackend =
  ## `colorDepth` downsamples colors the terminal cannot show. `synchronizedOutput` brackets each
  ## frame in DEC mode 2026 so supporting terminals paint it at once; others ignore the mode.
  ## `hyperlinks` writes cell links as OSC 8, which terminals without it ignore.
  ## `underlineStyles` writes curly, dotted, dashed and double underlines as `4:n`; it is off by
  ## default because some terminals read `4:3` as plain SGR 4 and 3 and show italics.
  AnsiBackend(output: output, input: input, alternateScreen: alternateScreen, rawMode: rawMode,
    colorDepth: colorDepth, synchronizedOutput: synchronizedOutput, hyperlinks: hyperlinks,
    underlineStyles: underlineStyles, cursorVisible: true, transport: detectPassthrough())

proc initAnsiBackend*(sink: OutputSink, size: Size, alternateScreen = true,
    colorDepth = ColorDepth.TrueColor, synchronizedOutput = true, hyperlinks = true,
    underlineStyles = false): AnsiBackend =
  ## A backend that writes its byte stream to `sink` for a terminal of `size` cells that this
  ## process does not own: a recording, an SSH channel, a foreign caller. It never changes a
  ## terminal mode and reads no file, so `getCursorPosition` starts from the top left corner.
  ## Change `sinkSize` when the far terminal is resized. Raises `ValueError` without a sink.
  if not sink.isSet: raise newException(ValueError, "the output sink has no write proc")
  AnsiBackend(sink: sink, sinkSize: size, alternateScreen: alternateScreen, rawMode: false,
    colorDepth: colorDepth, synchronizedOutput: synchronizedOutput, hyperlinks: hyperlinks,
    underlineStyles: underlineStyles, cursorVisible: true)

proc init*(backend: var AnsiBackend) =
  ## Idempotent. If entering the alternate screen fails, the terminal mode is restored before the
  ## error propagates so the caller's terminal is not left raw.
  if backend.initialized: return
  backend.cursorKnown = false
  backend.synchronizedActive = false
  if not backend.sink.isSet:
    backend.platformState = configureTerminal(backend.input, backend.output, backend.rawMode)
  try:
    if backend.alternateScreen: backend.put("\e[?1049h")
    backend.flushOutput()
    backend.initialized = true
  except CatchableError:
    try: restoreTerminal(backend.platformState)
    except CatchableError: discard
    raise

proc restore*(backend: var AnsiBackend) =
  ## Ends any open synchronized update, then resets styling, cursor visibility, a cursor shape
  ## set with `setCursorStyle` and a title set with `setTitle` before leaving alternate screen and
  ## raw mode.
  if not backend.initialized and not backend.platformState.configured: return
  backend.initialized = false
  var failure: ref CatchableError
  try:
    if backend.synchronizedActive:
      backend.put(EndSynchronizedUpdate); backend.synchronizedActive = false
    backend.put("\e[0m\e[?25h")
    if backend.themeUpdates: backend.put("\e[?2031l"); backend.themeUpdates = false
    if backend.pointerSet: backend.put(pointerSequence(PointerShape.Default)); backend.pointerSet = false
    if backend.cursorStyleSet: backend.put("\e[0 q"); backend.cursorStyleSet = false
    if backend.titlePushed: backend.put("\e[23;0t"); backend.titlePushed = false
    if backend.alternateScreen: backend.put("\e[?1049l")
    backend.flushOutput()
  except CatchableError as e: failure = e
  try: restoreTerminal(backend.platformState)
  except CatchableError as e:
    if failure.isNil: failure = e
  if not failure.isNil: raise failure

# Palette slot for the 16 named colors; SGR builds the final code from it.

func namedIndex(c: ColorKind): int =
  case c
  of ColorKind.Black: 0
  of ColorKind.Red: 1
  of ColorKind.Green: 2
  of ColorKind.Yellow: 3
  of ColorKind.Blue: 4
  of ColorKind.Magenta: 5
  of ColorKind.Cyan: 6
  of ColorKind.Gray: 7
  of ColorKind.DarkGray: 8
  of ColorKind.LightRed: 9
  of ColorKind.LightGreen: 10
  of ColorKind.LightYellow: 11
  of ColorKind.LightBlue: 12
  of ColorKind.LightMagenta: 13
  of ColorKind.LightCyan: 14
  of ColorKind.White: 15
  else: 0

# SGR writers append parameters straight to the output. Each parameter after the first starts
# with `;`; `fullStyle` opens with `0`, so every parameter it adds is a later one.

proc addColor(output: var string, c: Color, foreground: bool) =
  case c.kind
  of ColorKind.Reset: output.add(if foreground: "39" else: "49")
  of ColorKind.Indexed:
    output.add(if foreground: "38;5;" else: "48;5;"); output.addInt(int(c.index))
  of ColorKind.Rgb:
    output.add(if foreground: "38;2;" else: "48;2;")
    output.addInt(int(c.r)); output.add(';'); output.addInt(int(c.g)); output.add(';'); output.addInt(int(c.b))
  else:
    # 30..37/40..47 hold the first eight colors, 90..97/100..107 the bright ones.
    let index = namedIndex(c.kind)
    output.addInt(if index < 8: (if foreground: 30 else: 40)+index else: (if foreground: 90 else: 100)+index-8)

proc addUnderlineColor(output: var string, c: Color) =
  case c.kind
  of ColorKind.Reset: output.add("59")
  of ColorKind.Indexed: output.add("58;5;"); output.addInt(int(c.index))
  of ColorKind.Rgb:
    output.add("58;2;")
    output.addInt(int(c.r)); output.add(';'); output.addInt(int(c.g)); output.add(';'); output.addInt(int(c.b))
  else: output.add("58;5;"); output.addInt(namedIndex(c.kind))

type SgrState = object
  ## What a cell's SGR sets, with colors already downsampled and the underline shape already
  ## reduced to what the backend writes.
  fg, bg, underlineColor: Color
  modifiers: Modifiers
  underlineStyle: UnderlineStyle

func sgrState(cell: Cell, depth: ColorDepth, underlineStyles: bool): SgrState =
  SgrState(fg: downsample(cell.fg, depth), bg: downsample(cell.bg, depth),
    underlineColor: downsample(cell.underlineColor, depth), modifiers: cell.modifiers,
    underlineStyle: if underlineStyles and Modifier.Underlined in cell.modifiers: cell.underlineStyle
      else: UnderlineStyle.Straight)

# `4:n` sets the underline's shape; plain `4` is a straight underline, as before the extension.
proc addUnderline(output: var string, shape: UnderlineStyle) =
  output.add(case shape
    of UnderlineStyle.Straight: "4"
    of UnderlineStyle.Double: "4:2"
    of UnderlineStyle.Curly: "4:3"
    of UnderlineStyle.Dotted: "4:4"
    of UnderlineStyle.Dashed: "4:5")

proc fullStyle(output: var string, state: SgrState) =
  # The leading reset already restores default colors, so Reset colors add no parameters.
  output.add("\e[0")
  if state.fg.kind != ColorKind.Reset: output.add(';'); output.addColor(state.fg, true)
  if state.bg.kind != ColorKind.Reset: output.add(';'); output.addColor(state.bg, false)
  if state.underlineColor.kind != ColorKind.Reset:
    output.add(';'); output.addUnderlineColor(state.underlineColor)
  for (modifier, code) in [(Modifier.Bold, "1"), (Modifier.Dim, "2"), (Modifier.Italic, "3"), (Modifier.Underlined, "4"),
      (Modifier.SlowBlink, "5"), (Modifier.RapidBlink, "6"), (Modifier.Reversed, "7"), (Modifier.Hidden, "8"), (Modifier.CrossedOut, "9")]:
    if modifier in state.modifiers:
      output.add(';')
      if modifier == Modifier.Underlined: output.addUnderline(state.underlineStyle) else: output.add(code)
  output.add('m')

proc styleChange(output: var string, previous, state: SgrState) =
  # Equal styles need nothing; changed colors and underline shapes alone are set directly.
  # Removing a modifier has no general single-attribute undo (22 clears both bold and dim), so
  # modifier changes fall back to a complete reset sequence.
  if previous.modifiers != state.modifiers: output.fullStyle(state); return
  let start = output.len
  template separate() =
    output.add(if output.len == start: "\e[" else: ";")
  if previous.fg != state.fg: separate(); output.addColor(state.fg, true)
  if previous.bg != state.bg: separate(); output.addColor(state.bg, false)
  if previous.underlineColor != state.underlineColor:
    separate(); output.addUnderlineColor(state.underlineColor)
  if previous.underlineStyle != state.underlineStyle: separate(); output.addUnderline(state.underlineStyle)
  if output.len != start: output.add('m')

func ansiStyle*(cell: Cell, depth: ColorDepth, underlineStyles = false): string =
  ## Complete SGR sequence for a cell at `depth`. It always starts with a reset, so the result
  ## does not depend on earlier output. With `underlineStyles`, an underline that is not
  ## straight is written as `4:n`. Hyperlinks are not SGR and never appear here.
  result.fullStyle(sgrState(cell, depth, underlineStyles))

func ansiStyle*(cell: Cell): string = ansiStyle(cell, ColorDepth.TrueColor)

func cursorMove(position: Position): string =
  ## CUP is 1-based, unlike Canopy's 0-based positions.
  "\e[" & $(position.y+1) & ";" & $(position.x+1) & "H"

proc setCursorPosition*(backend: var AnsiBackend, position: Position) =
  let position = initPosition(max(0, position.x), max(0, position.y))
  backend.put(cursorMove(position))
  backend.cursor = position
  backend.cursorKnown = true

# OSC 8 opens a hyperlink for the cells written after it; an empty URI closes it.
const LinkClose = "\e]8;;\e\\"

proc draw*(backend: var AnsiBackend, updates: openArray[CellUpdate]) =
  ## Writes changed cells in one write. A cursor move is emitted only when a cell does not follow
  ## the previous single-width cell on the same row, and SGR only when the style changes. Both
  ## start unknown on every call, so output written between draws cannot desynchronize them.
  ## With `synchronizedOutput`, the first cell opens a synchronized update that `flush` closes.
  ## With `hyperlinks`, OSC 8 opens and closes as the cells' links change, and an open link is
  ## always closed before the write ends, so no later output inherits it.
  var output = ""
  var previous: SgrState
  var written, opened, anchored = false
  var next, last: Position
  var activeLink = NoLink
  for update in updates:
    if update.cell.diffKind == CellDiffKind.Skip or (update.cell.skip and update.cell.diffKind == CellDiffKind.Normal): continue
    if not written and backend.synchronizedOutput and not backend.synchronizedActive:
      output.add(BeginSynchronizedUpdate); opened = true
    let position = initPosition(max(0, update.x), max(0, update.y))
    if not anchored or position != next: output.add(cursorMove(position))
    let target = if backend.hyperlinks: update.cell.link else: NoLink
    if target != activeLink:
      if activeLink != NoLink: output.add(LinkClose)
      activeLink = NoLink
      # An id `clearLinks` forgot has no URL and writes as no link.
      let address = url(target)
      if address.len > 0:
        output.add("\e]8;;"); output.add(address); output.add("\e\\"); activeLink = target
    let state = sgrState(update.cell, backend.colorDepth, backend.underlineStyles)
    if written: output.styleChange(previous, state) else: output.fullStyle(state)
    output.add(update.cell.symbol)
    # Re-anchor after wide or width-forced cells: the terminal's idea of their width may differ.
    let width = update.cell.cellWidth
    anchored = width == 1 and update.cell.diffKind != CellDiffKind.ForcedWidth
    next = initPosition(position.x+1, position.y)
    last = initPosition(position.x+width, position.y)
    previous = state; written = true
  if not written: return
  if activeLink != NoLink: output.add(LinkClose)
  # Marked open before writing: if the write fails part way, `flush` or `restore` still closes
  # it, and closing an update that never opened is harmless.
  if opened: backend.synchronizedActive = true
  backend.put(output)
  backend.cursor = last
  backend.cursorKnown = true

proc flush*(backend: var AnsiBackend) =
  ## Closes a synchronized update opened by `draw`, then flushes the output file.
  if backend.synchronizedActive:
    backend.put(EndSynchronizedUpdate); backend.synchronizedActive = false
  backend.flushOutput()

proc size*(backend: var AnsiBackend): Size =
  if backend.sink.isSet: backend.sinkSize else: terminalSize(backend.output)
proc windowSize*(backend: var AnsiBackend): WindowSize =
  if backend.sink.isSet: result.columnsRows = backend.sinkSize
  else: result = terminalWindowSize(backend.output)
proc getCursorPosition*(backend: var AnsiBackend): Position =
  if not backend.cursorKnown:
    backend.cursor = if backend.sink.isSet: initPosition(0, 0)
      else: terminalCursorPosition(backend.input, backend.output)
    backend.cursorKnown = true
  backend.cursor

proc hideCursor*(backend: var AnsiBackend) =
  backend.put("\e[?25l"); backend.cursorVisible = false

proc showCursor*(backend: var AnsiBackend) =
  backend.put("\e[?25h"); backend.cursorVisible = true

proc clear*(backend: var AnsiBackend) =
  backend.put("\e[2J\e[H"); backend.cursor = initPosition(0, 0); backend.cursorKnown = true

proc clearRegion*(backend: var AnsiBackend, kind: ClearType) =
  backend.put(case kind
    of ClearType.All: "\e[2J"
    of ClearType.AfterCursor: "\e[0J"
    of ClearType.BeforeCursor: "\e[1J"
    of ClearType.CurrentLine: "\e[2K"
    of ClearType.UntilNewLine: "\e[0K")

proc clearRegion*(backend: var AnsiBackend, area: Rect) =
  if area.isEmpty: return
  let spaces = repeat(' ', area.width)
  for y in area.y..<area.bottom:
    backend.setCursorPosition(initPosition(area.x, y)); backend.put("\e[0m" & spaces)
  backend.setCursorPosition(initPosition(area.x, area.y))

proc scrollRegionUp*(backend: var AnsiBackend, top, bottom, lines: int) =
  ## Scrolls rows `top`..`bottom` and resets the scroll region afterwards, leaving the rest of the
  ## screen unaffected.
  let top = max(0, top); let bottom = max(top, bottom); let lines = clamp(lines, 0, bottom-top)
  if lines == 0: return
  backend.put("\e[" & $(top+1) & ";" & $bottom & "r\e[" & $lines & "S\e[r")
  backend.flushOutput()

proc scrollRegionDown*(backend: var AnsiBackend, top, bottom, lines: int) =
  let top = max(0, top); let bottom = max(top, bottom); let lines = clamp(lines, 0, bottom-top)
  if lines == 0: return
  backend.put("\e[" & $(top+1) & ";" & $bottom & "r\e[" & $lines & "T\e[r")
  backend.flushOutput()

proc appendLines*(backend: var AnsiBackend, lines: int) =
  ## Writes newlines to scroll the viewport, then re-derives the cursor from the terminal size
  ## because the terminal, not the backend, decides how far the content moved.
  if lines <= 0: return
  backend.put(repeat('\n', lines))
  backend.flushOutput()
  let dimensions = backend.size
  backend.cursor = initPosition(min(max(0, dimensions.width-1), backend.cursor.x+1), min(max(0, dimensions.height-1), backend.cursor.y+lines))

# Cursor shape, title, clipboard and raw output (Canopy extensions). Like the cursor calls above,
# each writes to the output file; the bytes reach the terminal with the next `flush`.

proc setCursorStyle*(backend: var AnsiBackend, style: CursorStyle) =
  ## Sets the cursor shape with DECSCUSR; `restore` returns it to the user's default.
  backend.put("\e[" & $ord(style) & " q")
  backend.cursorStyleSet = style != CursorStyle.Default

# Control bytes would end the OSC string early, so they are dropped from a title.
func printable(text: string): string =
  for c in text:
    if c >= ' ' and c != '\x7f': result.add c

proc setTitle*(backend: var AnsiBackend, title: string) =
  ## Sets the window title with OSC 2, dropping control characters. The first call saves the
  ## terminal's title on its title stack (XTWINOPS 22), and `restore` brings it back.
  if not backend.titlePushed:
    backend.put("\e[22;0t"); backend.titlePushed = true
  backend.put("\e]2;" & printable(title) & "\e\\")

proc copyToClipboard*(backend: var AnsiBackend, text: string) =
  ## Puts `text` on the system clipboard with OSC 52. The terminal decides whether to allow it,
  ## and many limit the size. Request a read separately with TerminalQuery.Clipboard.
  backend.put(passthrough("\e]52;c;" & encode(text) & "\e\\", backend.transport))

proc write*(backend: var AnsiBackend, data: string) =
  ## Writes raw bytes, such as Kitty graphics commands. With `synchronizedOutput` the bytes open
  ## the synchronized update that the next `flush` closes, so writing before `Terminal.draw`
  ## shows them in the same paint as the frame. The cursor position becomes unknown.
  if data.len == 0: return
  if backend.synchronizedOutput and not backend.synchronizedActive:
    backend.synchronizedActive = true
    backend.put(BeginSynchronizedUpdate & data)
  else: backend.put(data)
  backend.cursorKnown = false

proc setPointer*(backend: var AnsiBackend, shape: PointerShape) =
  ## Set the mouse pointer shape.
  backend.put(pointerSequence(shape))
  backend.pointerSet = shape != PointerShape.Default

proc setThemeUpdates*(backend: var AnsiBackend, enabled: bool) =
  ## Subscribe to color-scheme changes for this terminal session.
  backend.put(if enabled: "\e[?2031h" else: "\e[?2031l")
  backend.themeUpdates = enabled

proc notify*(backend: var AnsiBackend, protocol: NotificationProtocol, body: string, title = "") =
  ## Send a desktop notification using the selected protocol.
  let packet = notificationSequence(protocol, body, title, backend.notificationId+1, backend.transport)
  if packet.len == 0: return
  inc backend.notificationId
  backend.put(packet)

proc reportStatus*(backend: var AnsiBackend, status: ProgramStatus) =
  ## Report program status directly to the terminal.
  backend.put(programStatusSequence(status))

proc reportResume*(backend: var AnsiBackend, report: ProgramResume, token: string) =
  ## Report a resume command directly to the terminal.
  backend.put(programResumeSequence(report, token))

proc writeGraphics*(backend: var AnsiBackend, data: string) =
  ## Send graphics commands through the configured multiplexer.
  backend.write(passthrough(data, backend.transport))
