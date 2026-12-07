## Deterministic in-memory backend with operation history and fault injection.
import ../../core/layout/geometry
import std/[options, strutils]

import ../../core/rendering/buffer
import ../../core/text/unicode
import ./types
export types

type
  TestBackend* = object
    ## `operations` records backend calls in order so tests can assert on the sequence, and the
    ## `fail*` flags inject errors to exercise recovery paths.
    buffer*: Buffer
    cursor*: Position
    cursorVisible*: bool
    updates*: seq[CellUpdate]
    flushCount*, drawCount*: int
    operations*: seq[string]
    failDraw*, failFlush*, failCursor*: bool
    scrollback*: seq[seq[Cell]]
    cursorStyle*: CursorStyle
    title*, clipboard*, written*: string

proc initTestBackend*(width, height: int): TestBackend =
  TestBackend(buffer: initBuffer(initRect(0, 0, width, height)), cursorVisible: true)

proc size*(backend: var TestBackend): Size = initSize(backend.buffer.area.width,
    backend.buffer.area.height)
proc windowSize*(backend: var TestBackend): WindowSize = WindowSize(columnsRows: backend.size(),
    pixels: initSize(640, 480))
proc resize*(backend: var TestBackend, width, height: int) =
  ## Reflows scrollback to the new width the way a terminal would, so tests observe realistic
  ## history after a resize.
  backend.buffer.resize(initRect(0, 0, width, height))
  var cells: seq[Cell]
  for row in backend.scrollback: cells.add(row)
  let columns = backend.buffer.area.width
  cells.setLen(columns*backend.scrollback.len)
  for y in 0..<backend.scrollback.len:
    backend.scrollback[y].setLen(columns)
    for x in 0..<columns: backend.scrollback[y][x] = cells[y*columns+x]

proc draw*(backend: var TestBackend, updates: openArray[CellUpdate]) =
  if backend.failDraw: raise newException(IOError, "Injected draw failure")
  inc backend.drawCount
  backend.operations.add("draw")
  for update in updates:
    if backend.buffer.area.contains(update.x, update.y): backend.buffer[update.x,
        update.y] = update.cell
    backend.updates.add(update)

proc flush*(backend: var TestBackend) =
  if backend.failFlush: raise newException(IOError, "Injected flush failure")
  inc backend.flushCount
  backend.operations.add("flush")

proc getCursorPosition*(backend: var TestBackend): Position = backend.cursor
proc setCursorPosition*(backend: var TestBackend, position: Position) =
  if backend.failCursor: raise newException(IOError, "Injected cursor failure")
  backend.cursor = position
  backend.operations.add("cursor")

proc hideCursor*(backend: var TestBackend) =
  if backend.failCursor: raise newException(IOError, "Injected cursor failure")
  backend.cursorVisible = false

proc showCursor*(backend: var TestBackend) =
  if backend.failCursor: raise newException(IOError, "Injected cursor failure")
  backend.cursorVisible = true

proc clear*(backend: var TestBackend) =
  backend.buffer.reset()
  backend.operations.add("clear")

proc clearRegion*(backend: var TestBackend, area: Rect) =
  for p in area.intersection(backend.buffer.area).positions: backend.buffer[p].reset()

proc clearRegion*(backend: var TestBackend, kind: ClearType) =
  let cursor = backend.cursor
  for p in backend.buffer.area.positions:
    let clear = case kind
      of ClearType.All: true
      of ClearType.AfterCursor: p.y > cursor.y or (p.y == cursor.y and p.x >= cursor.x)
      of ClearType.BeforeCursor: p.y < cursor.y or (p.y == cursor.y and p.x <= cursor.x)
      of ClearType.CurrentLine: p.y == cursor.y
      of ClearType.UntilNewLine: p.y == cursor.y and p.x >= cursor.x
    if clear: backend.buffer[p].reset()

proc scrollRegionUp*(backend: var TestBackend, top, bottom, lines: int) =
  let first = max(0, top)
  let last = min(backend.buffer.area.height, bottom)
  let n = clamp(lines, 0, max(0, last-first))
  # Only content scrolled off the top of the screen enters scrollback.
  for y in first..<first+n:
    var row: seq[Cell]
    for x in 0..<backend.buffer.area.width: row.add(backend.buffer[x, y])
    if first == 0: backend.scrollback.add(row)
  for y in first..<last:
    for x in 0..<backend.buffer.area.width:
      backend.buffer[x, y] = if y+n < last: backend.buffer[x, y+n] else: initCell()
  if first == 0:
    for unused in n..<clamp(lines, 0, MaxCoordinate):
      backend.scrollback.add(newSeq[Cell](backend.buffer.area.width))
    if backend.scrollback.len > MaxCoordinate:
      backend.scrollback = backend.scrollback[backend.scrollback.len-MaxCoordinate..^1]
  backend.operations.add("scrollUp")

proc scrollRegionDown*(backend: var TestBackend, top, bottom, lines: int) =
  let first = max(0, top)
  let last = min(backend.buffer.area.height, bottom)
  let n = clamp(lines, 0, max(0, last-first))
  for y in countdown(last-1, first):
    for x in 0..<backend.buffer.area.width:
      backend.buffer[x, y] = if y-n >= first: backend.buffer[x, y-n] else: initCell()
  backend.operations.add("scrollDown")

proc appendLines*(backend: var TestBackend, lines: int) =
  let overflow = max(0, backend.cursor.y+lines-backend.buffer.area.height+1)
  if overflow > 0: backend.scrollRegionUp(0, backend.buffer.area.height, overflow)
  backend.cursor.y = min(max(0, backend.buffer.area.height-1), backend.cursor.y+max(0, lines))
  backend.cursor.x = min(max(0, backend.buffer.area.width-1), backend.cursor.x+1)

proc init*(backend: var TestBackend) = discard
proc restore*(backend: var TestBackend) = backend.cursorVisible = true
proc resetHistory*(backend: var TestBackend) =
  backend.updates.setLen(0)
  backend.operations.setLen(0)
  backend.drawCount = 0
  backend.flushCount = 0

proc setCursorStyle*(backend: var TestBackend, style: CursorStyle) =
  backend.cursorStyle = style
  backend.operations.add("cursorStyle")

proc setTitle*(backend: var TestBackend, title: string) =
  backend.title = title
  backend.operations.add("title")

proc copyToClipboard*(backend: var TestBackend, text: string) =
  backend.clipboard = text
  backend.operations.add("clipboard")

proc write*(backend: var TestBackend, data: string) =
  ## Appends to `written`; the bytes are not interpreted.
  backend.written.add data
  backend.operations.add("write")

proc rowText*(buf: Buffer, y: int): string =
  ## The symbols of row `y`, left to right. The cells a wide cluster covers after its first add
  ## nothing, so the text reads as the terminal shows it.
  var skip = 0
  for x in buf.area.x..<buf.area.right:
    if skip > 0:
      dec skip
      continue
    let s = buf[x, y].symbol
    result.add s
    skip = max(0, cellWidth(s) - 1)

proc rows*(buf: Buffer): seq[string] =
  ## `rowText` of every row, top to bottom.
  for y in buf.area.y..<buf.area.bottom: result.add buf.rowText(y)

proc findText*(buf: Buffer, text: string): Option[Position] =
  ## The cell where `text` first starts, reading rows top to bottom and left to right, or none.
  ## Matches within one row only, and only whole cells: a match must start and end on a cell
  ## boundary, so `"e"` does not match inside `"é"` written as `e` plus a combining accent.
  if text.len == 0: return
  for y in buf.area.y..<buf.area.bottom:
    var line = ""
    var starts: seq[int] ## The column of each byte of `line`.
    var skip = 0
    for cx in buf.area.x..<buf.area.right:
      if skip > 0:
        dec skip
        continue
      let s = buf[cx, y].symbol
      for _ in 0..<s.len: starts.add cx
      line.add s
      skip = max(0, cellWidth(s) - 1)
    var at = line.find(text)
    while at >= 0:
      let stop = at + text.len
      if (at == 0 or starts[at - 1] != starts[at]) and
          (stop == line.len or starts[stop - 1] != starts[stop]):
        return some(initPosition(starts[at], y))
      at = line.find(text, at + 1)
