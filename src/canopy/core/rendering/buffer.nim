## Logical terminal cells and incremental frame differences.
## Diff behavior derived from ratatui-core 0.1.2 (MIT; see licenses/ratatui.txt).
import std/[options, strutils]

import ../layout/geometry
import ../styling/style
import ../styling/colors
import ../text/index as text
import ../text/unicode
import ../../internal/symbols/merge as symbol_merge
export geometry, style, text
export symbol_merge.MergeStrategy

type
  CellDiffKind* {.pure.} = enum Normal, Skip, AlwaysUpdate, ForcedWidth
  Cell* = object
    ## `symbolSet` distinguishes a never-written cell from one holding a blank; `symbol` reports
    ## `" "` for both, but border merging needs the difference. `measured` caches the symbol's
    ## cell width, so diffing never measures a grapheme twice.
    symbolValue: string
    measured: int16
    symbolSet*: bool
    fg*, bg*, underlineColor*: Color
    modifiers*: Modifiers
    underlineStyle*: UnderlineStyle ## Shapes the underline when `Underlined` is set.
    link*: LinkId                   ## A hyperlink from `link`, or `NoLink`.
    skip*: bool
    diffKind*: CellDiffKind
    forcedWidth*: int
  Buffer* = object
    ## `content` is row-major over `area`; index 0 is the cell at `area`'s origin, not at (0, 0).
    area*: Rect
    content*: seq[Cell]
  CellUpdate* = tuple[x, y: int, cell: Cell]

func toMeasured(width: int): int16 = int16(min(width, int(high(int16))))
func toMeasured(symbol: string): int16 = toMeasured(unicode.cellWidth(symbol))

func initCell*(): Cell = Cell()
func initCell*(symbol: string): Cell =
  Cell(symbolValue: symbol, measured: toMeasured(symbol), symbolSet: true)
func symbol*(cell: Cell): string =
  if cell.symbolSet: cell.symbolValue else: " "

proc `symbol=`*(cell: var Cell, symbol: string) =
  cell.symbolValue = symbol
  cell.measured = toMeasured(symbol)
  cell.symbolSet = true

func sameSymbol(a, b: Cell): bool {.inline.} =
  ## `a.symbol == b.symbol` without building either string.
  if a.symbolSet and b.symbolSet: a.symbolValue == b.symbolValue
  elif a.symbolSet: a.symbolValue == " "
  elif b.symbolSet: b.symbolValue == " "
  else: true

func `==`*(a, b: Cell): bool =
  ## Compares what a cell shows; the cached width follows from the symbol.
  a.fg == b.fg and a.bg == b.bg and a.underlineColor == b.underlineColor and
    a.modifiers == b.modifiers and a.underlineStyle == b.underlineStyle and a.link == b.link and
    a.skip == b.skip and a.diffKind == b.diffKind and
    a.forcedWidth == b.forcedWidth and sameSymbol(a, b)

proc reset*(cell: var Cell) =
  ## Same as `cell = initCell()`, but keeps the symbol's allocation for the next write.
  cell.symbolValue.setLen(0)
  cell.measured = 0
  cell.symbolSet = false
  cell.fg = default(Color)
  cell.bg = default(Color)
  cell.underlineColor = default(Color)
  cell.modifiers = {}
  cell.underlineStyle = UnderlineStyle.Straight
  cell.link = NoLink
  cell.skip = false
  cell.diffKind = CellDiffKind.Normal
  cell.forcedWidth = 0
proc setSymbol*(cell: var Cell, symbol: string) = cell.symbol = symbol
proc setChar*(cell: var Cell, symbol: char) = cell.symbol = $symbol
proc setFg*(cell: var Cell, color: Color) = cell.fg = color
proc setBg*(cell: var Cell, color: Color) = cell.bg = color
proc setUnderlineColor*(cell: var Cell, color: Color) = cell.underlineColor = color
proc setSkip*(cell: var Cell, skip: bool) =
  ## Marks trailing cells of wide graphemes; backends omit skipped cells from diffs.
  cell.skip = skip
  cell.diffKind = if skip: CellDiffKind.Skip else: CellDiffKind.Normal
  cell.forcedWidth = 0

proc setDiffOption*(cell: var Cell, kind: CellDiffKind, width = 1) =
  ## `width` applies only to ForcedWidth, which overrides the measured grapheme width during diff.
  cell.diffKind = kind
  cell.forcedWidth = if kind == CellDiffKind.ForcedWidth: clamp(width, 1, 65535) else: 0

proc mergeSymbol*(cell: var Cell, symbol: string, strategy: MergeStrategy) =
  cell.symbol = if cell.symbolSet: symbol_merge.mergeSymbol(cell.symbol, symbol,
      strategy) else: symbol

# The first code point of a Kitty Unicode placeholder (U+10EEEE). Its foreground carries the
# image id, so it must reach the terminal exactly as written.
const PlaceholderPrefix = "\xF4\x8E\xBB\xAE"

func isPlaceholder(cell: Cell): bool {.inline.} =
  cell.symbolValue.len >= 4 and cell.symbolSet and cell.symbolValue.startsWith(PlaceholderPrefix)

func hasGlyph(cell: Cell): bool {.inline.} =
  cell.symbolSet and cell.symbolValue != " "

proc composite(cell: var Cell, style: Style) =
  ## The translucent path of `setStyle`: blends the style's colors into the cell.
  let placeholder = cell.isPlaceholder
  let bgAlpha = style.bgAlpha.get(255)
  if style.bg.isSome:
    # A translucent background tints the glyph it covers, unless the style brings its own
    # foreground for that glyph.
    if bgAlpha < 255 and style.fg.isNone and not placeholder and cell.hasGlyph:
      cell.fg = blend(style.bg.get, cell.fg, bgAlpha, ColorChannel.Background,
          ColorChannel.Foreground)
    cell.bg = blend(style.bg.get, cell.bg, bgAlpha, ColorChannel.Background,
        ColorChannel.Background)
  if style.fg.isSome:
    cell.fg =
      if placeholder: style.fg.get
      else: blend(style.fg.get, cell.bg, style.fgAlpha.get(255), ColorChannel.Foreground,
          ColorChannel.Background)

proc setStyle*(cell: var Cell, style: Style) =
  ## Applies `style` as a patch: absent colors keep the cell's current ones.
  ##
  ## A color with an alpha below 255 is blended, so the cell ends up holding an opaque color. A
  ## translucent background is blended over the cell's background, and also tints the cell's
  ## glyph when the style has no foreground of its own. A translucent foreground is blended over
  ## the cell's new background. Default, named and indexed colors resolve through
  ## `terminalPalette`. The foreground of a Kitty image placeholder is never blended, because it
  ## holds the image id.
  if style.fgAlpha.isSome or style.bgAlpha.isSome: cell.composite(style)
  else:
    if style.fg.isSome: cell.fg = style.fg.get
    if style.bg.isSome: cell.bg = style.bg.get
  if style.underlineColor.isSome: cell.underlineColor = style.underlineColor.get
  if style.underlineStyle.isSome: cell.underlineStyle = style.underlineStyle.get
  if style.link.isSome: cell.link = style.link.get
  cell.modifiers = (cell.modifiers + style.addModifiers) - style.subModifiers

func style*(cell: Cell): Style = Style(fg: some(cell.fg), bg: some(cell.bg), underlineColor: some(
    cell.underlineColor), addModifiers: cell.modifiers, underlineStyle: some(cell.underlineStyle),
    link: some(cell.link))
func cellWidth*(cell: Cell): int {.inline.} =
  ## `forcedWidth` overrides the measured width of a ForcedWidth cell; an unset cell is one
  ## blank cell wide.
  if cell.diffKind == CellDiffKind.ForcedWidth: max(1, cell.forcedWidth)
  elif cell.symbolSet: int(cell.measured)
  else: 1

proc initBuffer*(area: Rect, cell: Cell = initCell()): Buffer =
  result.area = area
  result.content = newSeq[Cell](area.area)
  for item in result.content.mitems: item = cell

func indexOf*(buffer: Buffer, x, y: int): int =
  ## Coordinates are absolute, not area-relative; out-of-bounds access is an assertion failure.
  assert buffer.area.contains(x, y), "Cell outside buffer"
  (y-buffer.area.y)*buffer.area.width + x-buffer.area.x

func posOf*(buffer: Buffer, index: int): Position =
  assert index >= 0 and index < buffer.content.len, "Index outside buffer"
  Position(x: buffer.area.x+index mod buffer.area.width,
      y: buffer.area.y+index div buffer.area.width)

proc `[]`*(buffer: var Buffer, x, y: int): var Cell = buffer.content[buffer.indexOf(x, y)]
func `[]`*(buffer: Buffer, x, y: int): Cell = buffer.content[buffer.indexOf(x, y)]
proc `[]=`*(buffer: var Buffer, x, y: int, cell: Cell) = buffer.content[buffer.indexOf(x, y)] = cell
proc `[]`*(buffer: var Buffer, p: Position): var Cell = buffer[p.x, p.y]
func `[]`*(buffer: Buffer, p: Position): Cell = buffer[p.x, p.y]
proc `[]=`*(buffer: var Buffer, p: Position, cell: Cell) = buffer[p.x, p.y] = cell
func cell*(buffer: Buffer, p: Position): Option[Cell] =
  ## Bounds-checked alternative to `[]`, which asserts instead.
  if buffer.area.contains(p): some(buffer[p]) else: none(Cell)

proc setStringn*(buffer: var Buffer, x, y: int, content: string, maxWidth: int,
    style: Style = initStyle()): Position {.discardable.} =
  ## Writes graphemes until `maxWidth` cells are used, skipping control and zero-width clusters,
  ## and returns the position just past the last written cell. A grapheme that does not fit whole
  ## is dropped rather than truncated.
  ##
  ## A space written with a translucent background (`bgAlpha` below 255) leaves the cell's glyph
  ## in place and only tints it, so a translucent panel can be filled over existing text.
  result = Position(x: x, y: y)
  if y < buffer.area.y or y >= buffer.area.bottom: return
  let limit = min(buffer.area.right, x+max(0, maxWidth))
  # Index of the cell at column `x` is `row + x`; every written column lies inside the area.
  let row = (y-buffer.area.y)*buffer.area.width - buffer.area.x
  # Other clusters are measured from `symbol`, a scratch string reused for every cluster, and
  # copied into the cell's own string, so a write allocates nothing once the cells hold symbols.
  var symbol = ""
  let veil = style.bg.isSome and style.bgAlpha.get(255) < 255
  let veilStyle = if veil: Style(bg: style.bg, bgAlpha: style.bgAlpha, underlineColor: style.underlineColor,
      underlineStyle: style.underlineStyle, link: style.link) else: style
  for bounds in graphemeBounds(content):
    let size = bounds.b-bounds.a+1
    let ascii = size == 1 and content[bounds.a] in ' '..'~'
    var width = 1
    if not ascii:
      symbol.setLen(size)
      copyMem(addr symbol[0], unsafeAddr content[bounds.a], size)
      if hasControl(symbol): continue
      width = unicode.cellWidth(symbol)
      if width == 0: continue
    if width > limit-result.x: break
    if result.x >= buffer.area.x:
      template cell: untyped = buffer.content[row+result.x]
      if veil and ascii and content[bounds.a] == ' ':
        cell.setStyle(veilStyle)
        result.x += 1
        continue
      if ascii:
        # `add` is inlined; a reset cell is empty, so this is the usual path.
        if cell.symbolValue.len == 0: cell.symbolValue.add content[bounds.a]
        else:
          cell.symbolValue.setLen(1)
          cell.symbolValue[0] = content[bounds.a]
      else:
        cell.symbolValue.setLen(size)
        copyMem(addr cell.symbolValue[0], addr symbol[0], size)
      cell.measured = toMeasured(width)
      cell.symbolSet = true
      cell.setStyle(style)
      # Wide graphemes occupy trailing cells that must stay blank for terminal width math.
      for trailing in 1..<width: buffer.content[row+result.x+trailing].reset()
    result.x += width

proc setString*(buffer: var Buffer, x, y: int, content: string, style: Style = initStyle()): Position {.discardable.} =
  buffer.setStringn(x, y, content, MaxCoordinate, style)

proc setLine*(buffer: var Buffer, x, y: int, line: Line, maxWidth: int): Position {.discardable.} =
  result = Position(x: x, y: y)
  var remaining = max(0, maxWidth)
  for span in line.spans:
    if remaining == 0: break
    let next = buffer.setStringn(result.x, y, span.content, remaining, line.style.patch(span.style))
    remaining -= max(0, next.x-result.x)
    result = next

proc setSpan*(buffer: var Buffer, x, y: int, span: Span,
    maxWidth: int): Position {.discardable.} = buffer.setStringn(x, y, span.content, maxWidth, span.style)

proc setStyle*(buffer: var Buffer, area: Rect, style: Style) =
  for p in buffer.area.intersection(area).positions: buffer[p].setStyle(style)

proc reset*(buffer: var Buffer) =
  for cell in buffer.content.mitems: cell.reset()

proc resize*(buffer: var Buffer, area: Rect) =
  ## Keeps existing cells by index, so content shifts when the width changes.
  let oldLen = buffer.content.len
  buffer.content.setLen(area.area)
  for i in oldLen..<buffer.content.len: buffer.content[i] = initCell()
  buffer.area = area

proc merge*(buffer: var Buffer, other: Buffer) =
  ## Expands to the union area; `other` wins on overlapping cells.
  var merged = initBuffer(buffer.area.union(other.area))
  for p in buffer.area.positions: merged[p] = buffer[p]
  for p in other.area.positions: merged[p] = other[p]
  buffer = move(merged)

proc initBuffer*(lines: openArray[string]): Buffer =
  var w = 0
  for line in lines: w = max(w, displayWidth(line))
  result = initBuffer(initRect(0, 0, w, lines.len))
  for y, line in lines: result.setString(0, y, line)

proc rowText*(buf: Buffer, y: int): string =
  ## The symbols of row `y` (an absolute row, like `buf[x, y]`), left to right. The cells a wide cluster covers after its first add
  ## nothing, so the text reads as the terminal shows it.
  var skip = 0
  for x in buf.area.x..<buf.area.right:
    if skip > 0:
      dec skip
      continue
    let s = buf[x, y].symbol
    result.add s
    skip = max(0, unicode.cellWidth(s) - 1)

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
      skip = max(0, unicode.cellWidth(s) - 1)
    var at = line.find(text)
    while at >= 0:
      let stop = at + text.len
      if (at == 0 or starts[at - 1] != starts[at]) and
          (stop == line.len or starts[stop - 1] != starts[stop]):
        return some(initPosition(starts[at], y))
      at = line.find(text, at + 1)

proc blitCell(target: var Cell, source: Cell, alpha: uint8) =
  if alpha == 255 or source.isPlaceholder:
    target = source
    return
  let bg = blend(source.bg, target.bg, alpha, ColorChannel.Background, ColorChannel.Background)
  if source.hasGlyph:
    target.symbolValue = source.symbolValue
    target.measured = source.measured
    target.symbolSet = true
    target.fg = blend(source.fg, target.bg, alpha, ColorChannel.Foreground, ColorChannel.Background)
    target.underlineColor = source.underlineColor
    target.underlineStyle = source.underlineStyle
    target.modifiers = source.modifiers
    target.link = source.link
    target.skip = source.skip
    target.diffKind = source.diffKind
    target.forcedWidth = source.forcedWidth
  elif target.hasGlyph and not target.isPlaceholder:
    target.fg = blend(source.bg, target.fg, alpha, ColorChannel.Background, ColorChannel.Foreground)
  target.bg = bg

template blitImpl(dst: var Buffer, src: Buffer, srcRect: Rect, dstPos: Position, alpha: uint8,
    keep: untyped) =
  let source = srcRect.intersection(src.area)
  if alpha > 0 and not source.isEmpty:
    # Where the clipped source rectangle lands, after the same clipping moved its origin.
    let dx = dstPos.x + (source.x-srcRect.x) - source.x
    let dy = dstPos.y + (source.y-srcRect.y) - source.y
    for y in source.y..<source.bottom:
      let ty = y+dy
      if ty < dst.area.y or ty >= dst.area.bottom: continue
      var x = source.x
      while x < source.right:
        let tx = x+dx
        let cell {.inject.} = src.content[src.indexOf(x, y)]
        let width = max(1, cell.cellWidth)
        # A grapheme is copied whole or not at all: one cut by either rectangle's edge would
        # leave half a glyph behind.
        if tx >= dst.area.x and tx+width <= dst.area.right and x+width <= source.right and keep:
          blitCell(dst.content[dst.indexOf(tx, ty)], cell, alpha)
          for trailing in 1..<width:
            blitCell(dst.content[dst.indexOf(tx+trailing, ty)], src.content[src.indexOf(x+trailing, y)],
                alpha)
        x += width

proc blit*(dst: var Buffer, src: Buffer, srcRect: Rect, dstPos: Position, alpha: uint8 = 255) =
  ## Copies the cells of `src` inside `srcRect` into `dst` with the rectangle's top-left corner
  ## at `dstPos`. Both are absolute coordinates; anything outside either buffer is clipped.
  ##
  ## At `alpha` 255 cells are copied as they are. Below that the source is blended over what
  ## `dst` already shows: backgrounds mix, a source glyph replaces the destination's with its
  ## foreground faded toward the old background, and a blank source cell keeps the destination's
  ## glyph and tints it. At 0 nothing is copied. A wide grapheme that does not fit whole is
  ## skipped, and Kitty image placeholders are copied unblended.
  blitImpl(dst, src, srcRect, dstPos, alpha, true)

proc blit*(dst: var Buffer, src: Buffer, dstPos: Position, alpha: uint8 = 255) =
  ## Copies all of `src` into `dst` with its top-left corner at `dstPos`.
  dst.blit(src, src.area, dstPos, alpha)

proc blitIf*(dst: var Buffer, src: Buffer, srcRect: Rect, dstPos: Position,
    predicate: proc(cell: Cell): bool, alpha: uint8 = 255) =
  ## `blit` for the source cells `predicate` accepts; the others leave `dst` untouched. Use it to
  ## copy a sprite without its blank cells, for example `proc(c: Cell): bool = c.symbolSet`.
  blitImpl(dst, src, srcRect, dstPos, alpha, predicate(cell))

# Skip can come from the explicit diff kind or from the legacy `skip` flag left at Normal.

func isSkipped(cell: Cell): bool = cell.diffKind == CellDiffKind.Skip or (cell.skip and
    cell.diffKind == CellDiffKind.Normal)
iterator diffIter*(previous, next: Buffer): CellUpdate =
  ## Yields cell updates for backends; areas must share origin and width so indices align.
  assert previous.area.x == next.area.x and previous.area.y == next.area.y and
      previous.area.width == next.area.width, "Buffer areas must have same x, y and width"
  let length = min(previous.content.len, next.content.len)
  var i = 0
  while i < length:
    # Read both cells in place; only emitted updates copy a cell.
    let at = i
    template current: untyped = next.content[at]
    template old: untyped = previous.content[at]
    if current.isSkipped:
      inc i
      continue
    let width = current.cellWidth
    if current.diffKind == CellDiffKind.ForcedWidth:
      if current != old:
        let p = next.posOf(i)
        yield (p.x, p.y, current)
      i += max(1, width)
      continue
    if current == old and current.diffKind != CellDiffKind.AlwaysUpdate:
      i += max(1, width)
      continue
    let p = next.posOf(i)
    yield (p.x, p.y, current)
    let oldWidth = old.cellWidth
    # A wide grapheme's trailing cells were never emitted, so a shrink or a VS16 sequence can
    # leave the terminal showing stale glyphs; re-emit the covered cells in those two cases.
    let vs16 = width > 1 and current.symbolValue.contains("\xEF\xB8\x8F")
    const visibleOnBlank = {Modifier.Reversed, Modifier.Underlined, Modifier.SlowBlink,
        Modifier.RapidBlink, Modifier.CrossedOut}
    let force = width <= 1 and oldWidth > width and (old.bg.kind != ColorKind.Reset or (
        old.modifiers * visibleOnBlank) != {})
    if vs16 or force:
      var j = i+1
      var finish = min(length, i+(if force: oldWidth else: width))
      while j < finish:
        let covered = j
        j += max(1, next.content[covered].cellWidth)
        finish = min(length, max(finish, j))
        if not next.content[covered].isSkipped and (force or
            not sameSymbol(previous.content[covered], next.content[covered])):
          let pos = next.posOf(covered)
          yield (pos.x, pos.y, next.content[covered])
      i = finish
    else: i += max(1, width)

proc diff*(previous, next: Buffer): seq[CellUpdate] =
  for update in previous.diffIter(next): result.add(update)

proc render*(span: Span, area: Rect, buffer: var Buffer) =
  let clipped = area.intersection(buffer.area)
  if not clipped.isEmpty: buffer.setSpan(clipped.x, clipped.y, span, clipped.width)

proc render*(line: Line, area: Rect, buffer: var Buffer) =
  ## Renders one row: content wider than the area is trimmed from the side the alignment scrolls
  ## away from, so centered and right-aligned lines keep their trailing text visible.
  var clipped = area.intersection(buffer.area)
  if clipped.isEmpty: return
  clipped.height = 1
  let width = line.width
  if width == 0: return
  buffer.setStyle(clipped, line.style)
  let remaining = max(0, clipped.width-width)
  let alignment = line.alignment.get(Alignment.Left)
  var x = clipped.x + (case alignment
    of Alignment.Left: 0
    of Alignment.Center: remaining div 2
    of Alignment.Right: remaining)
  var skip = case alignment
    of Alignment.Left: 0
    of Alignment.Center: max(0, width-clipped.width) div 2
    of Alignment.Right: max(0, width-clipped.width)
  for span in line.spans:
    let spanWidth = span.width
    if skip >= spanWidth:
      skip -= spanWidth
      continue
    var content = span.content
    var actualWidth = spanWidth
    if skip > 0:
      # Rebuild the span from its end so a partially skipped wide grapheme is dropped whole.
      let available = spanWidth-skip
      let clusters = graphemes(content)
      content = ""
      actualWidth = 0
      for i in countdown(clusters.high, 0):
        let w = displayWidth(clusters[i])
        if actualWidth+w > available: break
        content = clusters[i] & content
        actualWidth += w
      x += available-actualWidth
      skip = 0
    if x >= clipped.right: break
    buffer.setStringn(x, clipped.y, content, clipped.right-x, span.style)
    x += actualWidth

proc render*(text: Text, area: Rect, buffer: var Buffer) =
  let clipped = area.intersection(buffer.area)
  buffer.setStyle(clipped, text.style)
  for i, line in text.lines:
    if i >= clipped.height: break
    var styled = line
    if styled.alignment.isNone: styled.alignment = text.alignment
    styled.render(initRect(clipped.x, clipped.y+i, clipped.width, 1), buffer)
