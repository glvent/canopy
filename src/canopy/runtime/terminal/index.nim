## Generic immediate-mode terminal. A frame commits only after successful output.
import std/[options, strutils, deques]

import ../../core/layout/geometry
import ../../core/rendering/buffer
import ../backends/types
export geometry, buffer
export types

type
  ScreenMode* {.pure.} = enum Standard, SplitFooter
  ScrollbackSurface* = object
    ## The stable prefix already accepted from an append-only document.
    committedRows*: int
  ViewportKind* {.pure.} = enum Fullscreen, Fixed, Inline
  Viewport* = object
    kind*: ViewportKind
    mode*: ScreenMode
    area*: Rect
    height*: int
  TerminalOptions* = object
    viewport*: Viewport
  Frame* = object
    ## Scoped view of the terminal's current buffer; the pointer is valid only during the draw
    ## callback that produced it.
    buffer*: ptr Buffer
    area*: Rect
    count*: uint64
    cursorPosition*: Option[Position]
  Offscreen* = object
    ## A buffer of its own to draw a frame into, away from the terminal (Canopy extension).
    ## `buffer.area` may start anywhere, so widgets can draw at the coordinates they will have on
    ## screen, or at content coordinates that a later `blit` scrolls into view.
    buffer*: Buffer
  FrameHookId* = distinct int ## Names a hook added with `addFrameHook`, for `removeFrameHook`.
  FrameHook = object
    id: int
    onBegin: proc(frame: var Frame) {.closure.}
    onEnd: proc(frame: var Frame): bool {.closure.}
  CompletedFrame* = object
    ## The frame a draw committed. `buffer` reads the terminal's committed buffer in place, so it
    ## shows the latest committed frame and is valid while the terminal lives at the same address;
    ## copy it (`let kept = completed.buffer`) to keep a frame.
    committed: ptr Buffer
    area*: Rect
    count*: uint64
  Terminal*[B] = object
    ## Double-buffered: widgets draw into `current`, and `previous` holds what the terminal is
    ## believed to show. `invalidated` forces a full repaint because that belief is no longer
    ## trustworthy, after a failed draw or an explicit clear. `dirty` records that `current` was
    ## handed out since it was last cleared, so a frame clears it only when it may hold cells.
    ## `B` is duck-typed: any backend providing the mixin operations used below works.
    backend*: B
    viewport*: Viewport
    previous: Buffer
    current: Buffer
    lastSize: Size
    lastArea: Rect
    lastCursor: Position
    viewportArea*: Rect
    frameCount*: uint64
    invalidated: bool
    dirty: bool
    initialized*: bool
    hooks: seq[FrameHook]
    nextHook: int
    snapshots: Deque[seq[Line]]

var noBuffer: Buffer

proc buffer*(frame: CompletedFrame): lent Buffer =
  ## The committed buffer, or an empty one for a default `CompletedFrame`.
  if frame.committed.isNil: return noBuffer
  frame.committed[]

func fullscreenViewport*(): Viewport = Viewport(kind: ViewportKind.Fullscreen)
func fixedViewport*(area: Rect): Viewport = Viewport(kind: ViewportKind.Fixed, area: area)
func inlineViewport*(height: int): Viewport = Viewport(
    kind: ViewportKind.Inline, height: clamp(height, 0, MaxCoordinate))
func splitFooter*(height = 12): Viewport =
  ## Reserve a footer on the main screen. Use an ANSI backend without alternate screen.
  Viewport(kind: ViewportKind.Inline, mode: ScreenMode.SplitFooter,
    height: clamp(height, 1, MaxCoordinate))

func footerArea(dimensions: Size, height: int): Rect =
  let rows = min(dimensions.height, height)
  initRect(0, dimensions.height-rows, dimensions.width, rows)

proc renderWidget*[W](frame: var Frame, widget: W, area: Rect) =
  mixin render
  render(widget, area, frame.buffer[])

proc renderStatefulWidget*[W, S](frame: var Frame, widget: W, area: Rect,
    state: var S) =
  mixin render
  render(widget, area, frame.buffer[], state)

proc setCursorPosition*(frame: var Frame,
    position: Position) = frame.cursorPosition = some(position)

proc setCursorPosition*(frame: var Frame, x, y: int) = frame.setCursorPosition(
    initPosition(x, y))
proc bufferMut*(frame: var Frame): var Buffer = frame.buffer[]

func `==`*(a, b: FrameHookId): bool {.borrow.}

proc initOffscreen*(area: Rect): Offscreen =
  ## An off-screen surface covering `area`, every cell blank.
  Offscreen(buffer: initBuffer(area))

proc initOffscreen*(width, height: int, origin = Position()): Offscreen =
  ## An off-screen surface of `width` by `height` cells whose top-left cell is at `origin`.
  initOffscreen(initRect(origin.x, origin.y, max(0, width), max(0, height)))

func area*(surface: Offscreen): Rect = surface.buffer.area

proc frame*(surface: var Offscreen): Frame =
  ## A `Frame` over the surface, for `renderWidget` and any code written against a frame. It
  ## points into `surface`, so use it only while `surface` stays where it is. Its cursor position
  ## goes nowhere: an off-screen frame is never committed.
  Frame(buffer: addr surface.buffer, area: surface.buffer.area)

proc clear*(surface: var Offscreen) =
  ## Blanks every cell, keeping the allocation.
  surface.buffer.reset()

proc resize*(surface: var Offscreen, area: Rect) =
  ## Moves and resizes the surface and blanks it; a no-op when `area` is unchanged.
  if surface.buffer.area != area:
    surface.buffer.resize(area)
    surface.buffer.reset()

proc blit*(frame: var Frame, surface: Offscreen, srcRect: Rect, dstPos: Position,
    alpha: uint8 = 255) =
  ## Copies the part of `surface` inside `srcRect` into the frame at `dstPos`; see `Buffer.blit`.
  frame.buffer[].blit(surface.buffer, srcRect, dstPos, alpha)

proc blit*(frame: var Frame, surface: Offscreen, dstPos: Position, alpha: uint8 = 255) =
  ## Copies the whole surface into the frame with its top-left corner at `dstPos`.
  frame.buffer[].blit(surface.buffer, surface.buffer.area, dstPos, alpha)

# Reserves `height` rows below the cursor for an inline viewport, scrolling when the screen ends
# before those rows do; `offset` is how far into the viewport the cursor already sits.
proc inlineArea[B](backend: var B, height: int, dimensions: Size,
    offset: int): tuple[area: Rect, cursor: Position] =
  mixin getCursorPosition, appendLines
  result.cursor = getCursorPosition(backend)
  let lines = max(0, height-offset-1)
  appendLines(backend, lines)
  let available = max(0, dimensions.height-result.cursor.y-1)
  let row = max(0, max(0, result.cursor.y-max(0, lines-available))-offset)
  result.area = initRect(0, row, dimensions.width, min(height,
      dimensions.height))

proc initTerminal*[B](backend: sink B, viewport: Viewport = fullscreenViewport()): Terminal[B] =
  ## Initializes the backend and sizes the viewport. The backend is restored before any
  ## initialization error propagates.
  mixin init, restore, size, getCursorPosition, appendLines
  result.backend = backend
  result.viewport = viewport
  try:
    init(result.backend)
    result.lastSize = if viewport.kind ==
        ViewportKind.Fixed: viewport.area.asSize else: size(result.backend)
    let screen = initRect(0, 0, result.lastSize.width, result.lastSize.height)
    result.lastArea = if viewport.kind ==
        ViewportKind.Fixed: viewport.area else: screen
    case viewport.kind
    of ViewportKind.Fullscreen: result.viewportArea = screen
    of ViewportKind.Fixed:
      result.viewportArea = viewport.area
      result.lastCursor = viewport.area.asPosition
    of ViewportKind.Inline:
      if viewport.mode == ScreenMode.SplitFooter:
        result.viewportArea = footerArea(result.lastSize, viewport.height)
        result.lastCursor = result.viewportArea.asPosition
        result.invalidated = true
      else:
        let computed = inlineArea(result.backend, viewport.height,
            result.lastSize, 0)
        result.viewportArea = computed.area
        result.lastCursor = computed.cursor
    result.previous = initBuffer(result.viewportArea)
    result.current = initBuffer(result.viewportArea)
    result.initialized = true
  except:
    try: restore(result.backend)
    except CatchableError: discard
    raise

proc initTerminal*[B](backend: sink B, options: TerminalOptions): Terminal[
    B] = initTerminal(backend, options.viewport)

proc flushScrollback*[B](terminal: var Terminal[B], limit = 8)
proc finishFooter[B](terminal: var Terminal[B])

proc restore*[B](terminal: var Terminal[B]) =
  mixin restore
  if terminal.initialized:
    try:
      if terminal.viewport.mode == ScreenMode.SplitFooter: terminal.finishFooter()
    finally:
      restore(terminal.backend)
      terminal.initialized = false

proc resume*[B](terminal: var Terminal[B]) =
  ## Takes the terminal back after `restore` gave it up, for a suspended process or an editor
  ## run in between: initializes the backend again and repaints everything on the next draw.
  mixin init
  if not terminal.initialized:
    init(terminal.backend)
    terminal.initialized = true
  terminal.invalidated = true

# Optional backend operations (Canopy extensions). A backend without one ignores the call, so
# custom backends keep compiling. The bytes reach the terminal with the backend's next flush,
# which every draw ends with.

proc setCursorStyle*[B](terminal: var Terminal[B], style: CursorStyle) =
  ## Sets the cursor shape when the backend can (DECSCUSR on `AnsiBackend`).
  mixin setCursorStyle
  when compiles(setCursorStyle(terminal.backend, style)): setCursorStyle(terminal.backend, style)

proc setTitle*[B](terminal: var Terminal[B], title: string) =
  ## Sets the window title when the backend can; `AnsiBackend.restore` puts the old one back.
  mixin setTitle
  when compiles(setTitle(terminal.backend, title)): setTitle(terminal.backend, title)

proc copyToClipboard*[B](terminal: var Terminal[B], text: string) =
  ## Puts `text` on the clipboard when the backend can (OSC 52 on `AnsiBackend`).
  mixin copyToClipboard
  when compiles(copyToClipboard(terminal.backend, text)): copyToClipboard(terminal.backend, text)

proc write*[B](terminal: var Terminal[B], data: string) =
  ## Writes raw bytes when the backend can. Write before `draw` to land in the frame's paint.
  mixin write
  when compiles(write(terminal.backend, data)): write(terminal.backend, data)

proc invalidate*[B](terminal: var Terminal[B]) = terminal.invalidated = true
  ## Forces the next flush to repaint every cell instead of diffing.
proc setViewportArea[B](terminal: var Terminal[B], area: Rect) =
  terminal.viewportArea = area
  terminal.previous.resize(area)
  terminal.current.resize(area)
  terminal.invalidated = true

# Clears only the viewport, preferring whichever clear operations the backend supports and
# falling back to writing blank cells.

proc clearViewport[B](terminal: var Terminal[B]) =
  mixin clear, clearRegion, setCursorPosition, draw, size
  terminal.invalidated = true
  template clearPart(kind: ClearType, area: Rect) =
    when compiles(clearRegion(terminal.backend, kind)): clearRegion(
        terminal.backend, kind)
    elif compiles(clearRegion(terminal.backend, area)): clearRegion(
        terminal.backend, area)
    else:
      var updates: seq[CellUpdate]
      for p in area.positions: updates.add((p.x, p.y, initCell()))
      draw(terminal.backend, updates)
  if terminal.viewport.kind == ViewportKind.Fullscreen:
    when compiles(clearRegion(terminal.backend, ClearType.All)): clearRegion(
        terminal.backend, ClearType.All)
    else: clear(terminal.backend)
  elif terminal.viewport.kind == ViewportKind.Inline:
    setCursorPosition(terminal.backend, terminal.viewportArea.asPosition)
    clearPart(ClearType.AfterCursor, initRect(0, terminal.viewportArea.y,
      terminal.viewportArea.width,
      max(0, terminal.lastSize.height-terminal.viewportArea.y)))
  elif not terminal.viewportArea.isEmpty:
    let area = terminal.viewportArea
    let dimensions = size(terminal.backend)
    if area.x == 0 and area.width == dimensions.width:
      if area.bottom == dimensions.height:
        setCursorPosition(terminal.backend, area.asPosition)
        clearPart(ClearType.AfterCursor, area)
      else:
        for row in area.rows:
          setCursorPosition(terminal.backend, row.asPosition)
          clearPart(ClearType.CurrentLine, row)
    else:
      var updates: seq[CellUpdate]
      for p in area.positions: updates.add((p.x, p.y, initCell()))
      draw(terminal.backend, updates)

proc clear*[B](terminal: var Terminal[B]) =
  mixin getCursorPosition, setCursorPosition, flush
  let cursor = getCursorPosition(terminal.backend)
  terminal.clearViewport()
  setCursorPosition(terminal.backend, cursor)
  flush(terminal.backend)

proc resize*[B](terminal: var Terminal[B], area: Rect) =
  ## Narrowing the terminal reflows what the terminal already printed, so the viewport is moved to
  ## the top and the screen cleared rather than diffed against stale content.
  mixin clear, clearRegion, setCursorPosition
  terminal.invalidated = true
  if terminal.viewport.mode == ScreenMode.SplitFooter:
    let next = footerArea(area.asSize, terminal.viewport.height)
    let old = terminal.viewportArea
    mixin scrollRegionUp
    if next.y < old.y:
      when compiles(scrollRegionUp(terminal.backend, 0, old.y, old.y-next.y)):
        scrollRegionUp(terminal.backend, 0, min(old.y,area.height), old.y-next.y)
    terminal.lastSize = area.asSize
    terminal.lastArea = area
    terminal.setViewportArea(next)
    if next.y > old.y:
      setCursorPosition(terminal.backend, initPosition(0,old.y))
      when compiles(clearRegion(terminal.backend, ClearType.AfterCursor)):
        clearRegion(terminal.backend, ClearType.AfterCursor)
    return
  var next = area
  var cursor = none(Position)
  if terminal.viewport.kind == ViewportKind.Inline:
    let offset = max(0, terminal.lastCursor.y-terminal.viewportArea.y)
    let computed = inlineArea(terminal.backend, terminal.viewport.height,
        area.asSize, offset)
    next = computed.area
    cursor = some(computed.cursor)
  if next.width < terminal.viewportArea.width:
    next.y = 0
    when compiles(clearRegion(terminal.backend, ClearType.All)): clearRegion(
        terminal.backend, ClearType.All)
    else: clear(terminal.backend)
  terminal.setViewportArea(next)
  terminal.lastSize = area.asSize
  terminal.lastArea = area
  terminal.clearViewport()
  if cursor.isSome: setCursorPosition(terminal.backend, cursor.get)

proc autoresize*[B](terminal: var Terminal[B]) =
  ## Resizes when the backend reports a new size; a Fixed viewport never follows the terminal.
  mixin size
  if terminal.viewport.kind == ViewportKind.Fixed: return
  let dimensions = size(terminal.backend)
  if dimensions != terminal.lastSize: terminal.resize(initRect(0, 0,
      dimensions.width, dimensions.height))

proc size*[B](terminal: var Terminal[B]): Size =
  mixin size
  size(terminal.backend)

proc windowSize*[B](terminal: var Terminal[B]): WindowSize =
  mixin windowSize, size
  when compiles(windowSize(terminal.backend)): windowSize(terminal.backend)
  else: WindowSize(columnsRows: size(terminal.backend))

proc getCursorPosition*[B](terminal: var Terminal[B]): Position =
  mixin getCursorPosition
  getCursorPosition(terminal.backend)

proc setCursorPosition*[B](terminal: var Terminal[B], position: Position) =
  mixin setCursorPosition
  setCursorPosition(terminal.backend, position)
  terminal.lastCursor = position

proc hideCursor*[B](terminal: var Terminal[B]) =
  mixin hideCursor
  hideCursor(terminal.backend)

proc showCursor*[B](terminal: var Terminal[B]) =
  mixin showCursor
  showCursor(terminal.backend)

proc getFrame*[B](terminal: var Terminal[B]): Frame =
  terminal.dirty = true
  Frame(buffer: addr terminal.current, area: terminal.viewportArea,
      count: terminal.frameCount)

proc currentBufferMut*[B](terminal: var Terminal[B]): var Buffer =
  terminal.dirty = true
  terminal.current

proc beginFrame*[B](terminal: var Terminal[B]): Frame =
  ## Starts a frame: follows the backend's size, clears the drawing buffer unless it is already
  ## blank, and returns a `Frame` over it. `draw` and `drawInteractive` start this way; a custom
  ## loop draws into the frame and commits with `applyBufferWithCursor`.
  if not terminal.initialized: raise newException(IOError, "Terminal is not initialized")
  terminal.autoresize()
  if terminal.snapshots.len > 0: terminal.flushScrollback()
  if terminal.dirty:
    terminal.current.reset()
    terminal.dirty = false
  terminal.getFrame()

proc addFrameHook*[B](terminal: var Terminal[B],
    onBegin: proc(frame: var Frame) {.closure.} = nil,
    onEnd: proc(frame: var Frame): bool {.closure.} = nil): FrameHookId {.discardable.} =
  ## Registers work to run around every frame that `draw` and `drawInteractive` render (Canopy
  ## extension). `onBegin` runs on the cleared frame before the application draws; `onEnd` runs
  ## after it, on top of what was drawn, and returns true to ask for the frame to be rendered
  ## once more before it is committed (a frame is rendered at most twice). Either may be nil.
  ## Begin hooks run in the order added and end hooks in reverse, so hooks nest.
  inc terminal.nextHook
  terminal.hooks.add FrameHook(id: terminal.nextHook, onBegin: onBegin, onEnd: onEnd)
  FrameHookId(terminal.nextHook)

proc removeFrameHook*[B](terminal: var Terminal[B], id: FrameHookId): bool {.discardable.} =
  ## Removes a hook; false when `id` names none.
  for i, hook in terminal.hooks:
    if hook.id == int(id):
      terminal.hooks.delete(i)
      return true

func frameHookCount*[B](terminal: Terminal[B]): int = terminal.hooks.len

proc runBeginHooks*[B](terminal: var Terminal[B], frame: var Frame) =
  ## Runs every begin hook. A custom loop calls this right after `beginFrame`.
  for i in 0..<terminal.hooks.len:
    if i < terminal.hooks.len and terminal.hooks[i].onBegin != nil: terminal.hooks[i].onBegin(frame)

proc runEndHooks*[B](terminal: var Terminal[B], frame: var Frame): bool =
  ## Runs every end hook, last added first, and returns whether any asked for another pass. A
  ## custom loop calls this before `applyBufferWithCursor`.
  for i in countdown(terminal.hooks.high, 0):
    if i < terminal.hooks.len and terminal.hooks[i].onEnd != nil:
      if terminal.hooks[i].onEnd(frame): result = true

proc flush*[B](terminal: var Terminal[B]) =
  ## Applies cell differences only. Manual users must flush the backend before swapping.
  mixin draw
  var updates: seq[CellUpdate]
  # After a failed draw or forced clear, diff against an empty buffer to repaint everything.
  if terminal.invalidated:
    # An empty symbol matches no real cell, so every cell differs and gets repainted.
    var empty = initBuffer(terminal.current.area)
    for cell in empty.content.mitems: cell.symbol = ""
    updates = diff(empty, terminal.current)
  else: updates = diff(terminal.previous, terminal.current)
  try:
    draw(terminal.backend, updates)
    if updates.len > 0: terminal.lastCursor = initPosition(updates[^1].x,
        updates[^1].y)
  except:
    terminal.invalidated = true
    raise

proc swapBuffers*[B](terminal: var Terminal[B]) =
  ## Promotes the drawn frame to the known terminal state and clears the drawing buffer. The
  ## buffers trade places, so no cells are copied.
  swap(terminal.previous, terminal.current)
  if terminal.current.area != terminal.previous.area:
    terminal.current.resize(terminal.previous.area)
  terminal.current.reset()
  terminal.dirty = false
  terminal.invalidated = false

proc applyBufferWithCursor*[B](terminal: var Terminal[B], cursor: Option[
    Position]): CompletedFrame =
  ## Commits the current frame and swaps buffers only after backend output succeeds.
  mixin flush, hideCursor, showCursor, setCursorPosition
  if not terminal.initialized: raise newException(IOError, "Terminal is not initialized")
  try:
    terminal.flush()
    if cursor.isSome:
      showCursor(terminal.backend)
      setCursorPosition(terminal.backend, cursor.get)
      terminal.lastCursor = cursor.get
    else: hideCursor(terminal.backend)
    flush(terminal.backend)
    terminal.swapBuffers()
    result = CompletedFrame(committed: addr terminal.previous, area: terminal.lastArea,
        count: terminal.frameCount)
    inc terminal.frameCount
  except:
    terminal.invalidated = true
    raise

proc applyBuffer*[B](terminal: var Terminal[
    B]): CompletedFrame = terminal.applyBufferWithCursor(none(Position))

proc draw*[B](terminal: var Terminal[B], callback: proc(
    frame: var Frame) {.closure.}): CompletedFrame =
  ## Renders one frame: autoresize, run `callback` against a cleared buffer, then commit. Any
  ## failure invalidates the terminal so the next frame repaints in full. Frame hooks run around
  ## `callback`, which runs a second time when an end hook asks for another pass.
  if not terminal.initialized: raise newException(IOError, "Terminal is not initialized")
  try:
    for pass in 0..1:
      var frame = terminal.beginFrame()
      terminal.runBeginHooks(frame)
      callback(frame)
      if not terminal.runEndHooks(frame) or pass == 1:
        result = terminal.applyBufferWithCursor(frame.cursorPosition)
        break
  except:
    terminal.invalidated = true
    raise

proc insertBefore*[B](terminal: var Terminal[B], height: int, callback: proc(
    buffer: var Buffer) {.closure.}) =
  ## Inserts lines above an inline viewport using scrolling regions, preserving its cells.
  ## Caller must not assume viewport coordinates stay fixed when the inline block reaches the
  ## screen height.
  mixin draw, flush, scrollRegionUp, scrollRegionDown
  if terminal.viewport.kind != ViewportKind.Inline: return
  var content = initBuffer(initRect(0, 0, terminal.viewportArea.width, clamp(
      height, 0, MaxCoordinate)))
  callback(content)
  let screenHeight = terminal.lastSize.height
  if screenHeight == 0 or content.area.isEmpty: return
  let wasInvalidated = terminal.invalidated
  var written = 0
  # `cleared` states that the target rows are already blank; otherwise the diff runs against
  # unwritable empty symbols so every cell is emitted.
  template drawLines(source: Buffer, sourceRow, targetRow, count: int,
      cleared: bool) =
    block:
      let area = initRect(0, targetRow, content.area.width, count)
      var next = initBuffer(area)
      for y in 0..<count:
        for x in 0..<area.width: next[x, targetRow+y] = source[x, sourceRow+y]
      var old = initBuffer(area)
      if not cleared:
        for cell in old.content.mitems: cell.symbol = ""
      draw(terminal.backend, diff(old, next))
      flush(terminal.backend)
  try:
    # A full-height viewport has no room to scroll into, so each line is printed at the top and
    # scrolled away one at a time, then the viewport's first row is restored.
    if terminal.viewportArea.height == screenHeight:
      for row in 0..<content.area.height:
        drawLines(content, row, 0, 1, row > 0)
        scrollRegionUp(terminal.backend, 0, 1, 1)
      drawLines(terminal.previous, terminal.previous.area.y, 0, 1, true)
    else:
      let room = max(0, screenHeight-terminal.viewportArea.bottom)
      if room > 0:
        let n = min(room, content.area.height)
        let origin = terminal.viewportArea.y
        scrollRegionDown(terminal.backend, origin,
            terminal.viewportArea.bottom+n, n)
        drawLines(content, 0, origin, n, true)
        terminal.setViewportArea(initRect(0, origin+n, content.area.width,
            terminal.viewportArea.height))
        written = n
      let origin = terminal.viewportArea.y
      while written < content.area.height:
        let n = min(origin, content.area.height-written)
        scrollRegionUp(terminal.backend, 0, origin, n)
        drawLines(content, written, origin-n, n, true)
        written += n
    terminal.invalidated = wasInvalidated
  except:
    terminal.invalidated = true
    raise

proc setFooterHeight*[B](terminal: var Terminal[B], height: int) =
  ## Grow or shrink a split footer while retaining the rows above it.
  if terminal.viewport.mode != ScreenMode.SplitFooter:
    raise newException(ValueError, "expected a split footer")
  terminal.viewport.height = clamp(height, 1, MaxCoordinate)
  terminal.resize(terminal.lastArea)

proc writeToScrollback*[B](terminal: var Terminal[B], rows: openArray[Line]) =
  ## Queue a snapshot for insertion above the footer before the next draw.
  if terminal.viewport.mode != ScreenMode.SplitFooter:
    raise newException(ValueError, "expected a split footer")
  var snapshot = @rows
  for row in snapshot.mitems:
    while row.spans.len > 0:
      let last = row.spans.high
      row.spans[last].content = row.spans[last].content.strip(leading = false, chars = {' '})
      if row.spans[last].content.len > 0: break
      row.spans.setLen(last)
  if snapshot.len > 0: terminal.snapshots.addLast(move(snapshot))

proc writeToScrollback*[B](terminal: var Terminal[B], rows: openArray[string]) =
  var lines: seq[Line]
  for row in rows: lines.add initLine(row)
  terminal.writeToScrollback(lines)

proc commit*[B](surface: var ScrollbackSurface, terminal: var Terminal[B],
    rows: openArray[Line], stableRows: int) =
  ## Commit each stable row once. A shrinking stable prefix is a caller error.
  if stableRows < surface.committedRows or stableRows > rows.len:
    raise newException(ValueError, "invalid stable row count")
  if stableRows > surface.committedRows:
    terminal.writeToScrollback(rows.toOpenArray(surface.committedRows, stableRows-1))
    surface.committedRows = stableRows

func pendingScrollback*[B](terminal: Terminal[B]): int = terminal.snapshots.len

proc flushScrollback*[B](terminal: var Terminal[B], limit = 8) =
  ## Drain at most eight snapshots on a normal frame, keeping failed snapshots queued.
  mixin scrollRegionUp, scrollRegionDown
  when compiles(scrollRegionUp(terminal.backend,0,1,1)) and
      compiles(scrollRegionDown(terminal.backend,0,1,1)):
    if terminal.viewportArea.isEmpty: return
    for i in 0..<min(limit,terminal.snapshots.len):
      let rows = terminal.snapshots.peekFirst()
      var offset = 0
      while offset < rows.len:
        let count = min(rows.len-offset, MaxCoordinate)
        terminal.insertBefore(count, proc(buf: var Buffer) =
          for y in 0..<count: buf.setLine(0, y, rows[offset+y], buf.area.width))
        offset += count
      discard terminal.snapshots.popFirst()

proc finishFooter[B](terminal: var Terminal[B]) =
  mixin flush, setCursorPosition
  terminal.flushScrollback(int.high)
  if not terminal.viewportArea.isEmpty:
    terminal.clearViewport()
    setCursorPosition(terminal.backend, terminal.viewportArea.asPosition)
    flush(terminal.backend)

template withTerminal*(name: untyped, backend: untyped, body: untyped) =
  block:
    var name {.inject.} = initTerminal(backend)
    try: body
    finally: name.restore()

template withTerminal*(name: untyped, backend: untyped, viewport: untyped,
    body: untyped) =
  block:
    var name {.inject.} = initTerminal(backend, viewport)
    try: body
    finally: name.restore()

proc setPointer*[B](terminal: var Terminal[B], shape: PointerShape) =
  ## Set the mouse pointer shape.
  mixin setPointer
  when compiles(setPointer(terminal.backend, shape)): setPointer(terminal.backend, shape)

proc setThemeUpdates*[B](terminal: var Terminal[B], enabled: bool) =
  ## Subscribe to color-scheme changes for this terminal session.
  mixin setThemeUpdates
  when compiles(setThemeUpdates(terminal.backend, enabled)): setThemeUpdates(terminal.backend, enabled)

proc notify*[B](terminal: var Terminal[B], protocol: NotificationProtocol, body: string, title = "") =
  ## Send a desktop notification using the selected protocol.
  mixin notify
  when compiles(notify(terminal.backend, protocol, body, title)): notify(terminal.backend, protocol, body, title)

proc reportStatus*[B](terminal: var Terminal[B], status: ProgramStatus) =
  ## Report program status directly to the terminal.
  mixin reportStatus
  when compiles(reportStatus(terminal.backend, status)): reportStatus(terminal.backend, status)

proc reportResume*[B](terminal: var Terminal[B], report: ProgramResume, token: string) =
  ## Report a resume command directly to the terminal.
  mixin reportResume
  when compiles(reportResume(terminal.backend, report, token)): reportResume(terminal.backend, report, token)

proc writeGraphics*[B](terminal: var Terminal[B], data: string) =
  ## Send graphics commands through the configured multiplexer.
  mixin writeGraphics
  when compiles(writeGraphics(terminal.backend, data)): writeGraphics(terminal.backend, data)
