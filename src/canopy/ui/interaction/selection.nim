## Logical text selection independent of wrapping and viewport clipping. The word boundary
## set follows OpenTUI c958ac5 packages/native/src/text-buffer-view.zig (MIT).
import std/[monotimes, options, strutils, times]
import ../../runtime/terminal/[events, index]
import ../../core/text/unicode
import ../controls/editing
import ./ids

type
  CellOffset* = object
    ## One visible grapheme and its half-open byte range in the original text.
    area*: Rect
    first*, last*: int
  Region = object
    id: ControlId
    text: string
    cells: seq[CellOffset]
    enabled: bool
  Selection* = ref object
    regions: seq[Region]
    id: ControlId
    anchor, first, last: int
    lastClick: MonoTime
    clicks: int
    point: Position
    pressed, wholeLine, pendingCell: bool
    style*: Style

proc newSelection*(style = initStyle()): Selection =
  ## Pass a ControlTheme's selection style, or leave it unset for reverse video.
  Selection(style: style)

proc clear*(s: Selection) =
  s.id = ControlId("")
  s.clicks = 0
  s.pressed = false
  s.pendingCell = false
  s.wholeLine = false
  s.first = 0
  s.last = 0

func selectCells*(text: string, first, last: int): string =
  ## Return all graphemes intersecting the half-open document cell range.
  if last <= first: return
  var x = 0
  for bounds in graphemeBounds(text):
    let glyph = text[bounds]
    let w = cellWidth(glyph)
    if x >= last: break
    if x+w > first: result.add glyph
    x += w

func lineRange(text: string, offset: int): tuple[first,last: int] =
  var a = clamp(offset,0,text.len)
  var b = a
  while a > 0 and text[a-1] != '\n': dec a
  while b < text.len and text[b] != '\n': inc b
  while a < b and text[a] in {' ', '\t'}: inc a
  while b > a and text[b-1] in {' ', '\t'}: dec b
  (a,b)

func wordRange(text: string, offset: int): tuple[first,last: int] =
  func boundary(s: string): bool =
    s == "│" or (s.len > 0 and s[0] in {' ', '\t', '\'', '"', '\x60', '|', ':', ';',
      ',', '(', ')', '[', ']', '{', '}', '<', '>', '$'})
  let breaks = boundaries(text)
  var i = 0
  while i < breaks.high and breaks[i] < offset: inc i
  if i == breaks.high: return (offset,offset)
  let group = boundary(text[breaks[i]..<breaks[i+1]])
  var j = i+1
  while i > 0 and text[breaks[i-1]] != '\n' and
      boundary(text[breaks[i-1]..<breaks[i]]) == group: dec i
  while j < breaks.high and text[breaks[j]] != '\n' and
      boundary(text[breaks[j]..<breaks[j+1]]) == group: inc j
  (breaks[i],breaks[j])

proc beginFrame*(s: Selection) = s.regions.setLen(0)

proc register*(s: Selection, id: ControlId, text: string, cells: openArray[CellOffset],
    enabled = true) =
  ## The map may omit any offscreen rows. A selection keeps its source offsets across frames.
  if id.len == 0: raise newException(ValueError, "empty selection id")
  for r in s.regions:
    if r.id == id: raise newException(ValueError, "duplicate selection id")
  for cell in cells:
    if cell.first < 0 or cell.last > text.len or cell.first >= cell.last:
      raise newException(ValueError, "invalid source range")
  s.regions.add Region(id: id, text: text, cells: @cells, enabled: enabled)
  if s.id == id:
    s.anchor = min(s.anchor, text.len)
    if s.wholeLine: (s.first,s.last) = lineRange(text,s.anchor)
    else:
      s.first = min(s.first,text.len)
      s.last = min(s.last,text.len)

proc registerText*(s: Selection, id: ControlId, text: string, area: Rect, scroll = 0,
    wrap = true, enabled = true, scrollX = 0) =
  ## Register a word-wrapped or unwrapped text viewport, excluding its border and gutter.
  var cells: seq[CellOffset]
  var y = area.y - max(0,scroll)
  var start = 0
  for line in text.split('\n'):
    let rows = if wrap: visualRows(line,0,area.width) else: @[(line: 0, first: 0, last: line.len)]
    for row in rows:
      if y >= area.bottom: break
      if y >= area.y:
        var x = area.x - max(0,scrollX)
        for bounds in graphemeBounds(line[row.first..<row.last]):
          let a = row.first+bounds.a
          let b = row.first+bounds.b+1
          let w = cellWidth(line[a..<b])
          if x >= area.x and x+w <= area.right and w > 0:
            cells.add CellOffset(area: initRect(x,y,w,1), first: start+a, last: start+b)
          x += w
          if x >= area.right: break
      inc y
    if y >= area.bottom: break
    start += line.len+1
  s.register(id,text,cells,enabled)

func selectedText*(s: Selection): string =
  if s.pendingCell: return
  for r in s.regions:
    if r.id == s.id: return r.text[s.first..<s.last]

proc handle*(s: Selection, event: Event, now: MonoTime): bool =
  ## Handle a pointer gesture. Double click selects a word and triple click the logical line.
  if event.kind != EventKind.Mouse: return
  let m = event.mouse
  if m.kind == MouseEventKind.Up:
    result = s.pressed
    s.pendingCell = false
    s.pressed = false
    return
  let down = event.clickPosition.isSome
  if not down and (not s.pressed or m.kind != MouseEventKind.Drag): return
  let p = event.mousePosition
  for i in countdown(s.regions.high,0):
    let r = s.regions[i]
    if not r.enabled or (not down and r.id != s.id): continue
    for cell in r.cells:
      if not cell.area.contains(p): continue
      let extend = s.id == r.id and KeyModifier.Control in m.modifiers
      if down and not extend:
        let dt = now - s.lastClick
        if r.id == s.id and dt >= initDuration() and dt <= initDuration(milliseconds = 500) and
            abs(s.point.x-p.x) <= 1 and abs(s.point.y-p.y) <= 1:
          s.clicks = s.clicks mod 3+1
        else: s.clicks = 1
        s.point = p
        s.lastClick = now
        s.id = r.id
        s.anchor = cell.first
        s.pendingCell = s.clicks == 1
        s.wholeLine = s.clicks == 3
        case s.clicks
        of 2: (s.first,s.last) = wordRange(r.text,cell.first)
        of 3: (s.first,s.last) = lineRange(r.text,cell.first)
        else: (s.first,s.last) = (cell.first,cell.last)
      else:
        s.wholeLine = false
        s.pendingCell = false
        s.first = min(s.anchor,cell.first)
        s.last = max(nextBoundary(r.text,s.anchor),cell.last)
      s.pressed = true
      return true
  if down: s.clear()

proc paint*(s: Selection, frame: var Frame) =
  if s.pendingCell: return
  let style = if s.style == initStyle(): initStyle().withAddModifier(Modifier.Reversed) else: s.style
  for r in s.regions:
    if r.id != s.id or not r.enabled: continue
    for c in r.cells:
      if c.first < s.last and c.last > s.first: frame.buffer[].setStyle(c.area,style)

proc attach*[B](s: Selection, t: var Terminal[B]): FrameHookId {.discardable.} =
  ## Register source regions during the frame. An end hook paints only mapped cells.
  t.addFrameHook(onBegin = proc(f: var Frame) = s.beginFrame(),
    onEnd = proc(f: var Frame): bool =
      s.paint(f)
      false)
