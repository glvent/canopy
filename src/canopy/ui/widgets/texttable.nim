## A wrapped grid of styled text with rectangular, logical cell selection.
import std/[math, strutils]
import ../../core/rendering/buffer
import ../../core/text/wrap

type
  GridBorder* {.pure.} = enum Single, Double, Rounded, Heavy
  ColumnFit* {.pure.} = enum Proportional, Balanced
  TextTable* = object
    rows*: seq[seq[Text]]
    fullWidth*: bool
    border*: GridBorder
    fit*: ColumnFit
    borderStyle*, selectedStyle*: Style
    selected*: Rect ## Logical cell rectangle, independent of visual wrapping.

proc initTextTable*(rows: seq[seq[string]]): TextTable =
  result.selectedStyle = initStyle().reversed
  for row in rows:
    result.rows.add newSeq[Text]()
    for value in row: result.rows[^1].add initText(value)

proc tsv*(grid: TextTable, selection: Rect): string =
  ## Quote embedded delimiters and quotes, preserving embedded newlines.
  for y in selection.y..<min(grid.rows.len,selection.bottom):
    if y > selection.y: result.add '\n'
    for x in selection.x..<selection.right:
      if x > selection.x: result.add '\t'
      if x >= grid.rows[y].len: continue
      var value = ""
      for i,line in grid.rows[y][x].lines:
        if i > 0: value.add '\n'
        value.add $line
      if value.contains({'\t','\n','"','\r'}): value = "\"" & value.replace("\"","\"\"") & "\""
      result.add value

proc tsv*(grid: TextTable): string = grid.tsv(grid.selected)

proc columnWidths*(grid: TextTable, width: int): seq[int] =
  ## Water-fill until all available cells are assigned or content fits.
  var wanted: seq[int]
  for row in grid.rows:
    for i,cell in row:
      if i >= wanted.len: wanted.add 1
      wanted[i] = max(wanted[i],cell.width)
  let n = wanted.len
  if n == 0 or width < 2*n+1: return
  result = newSeq[int](n)
  var total = 0
  for i,w in wanted:
    total += w
    result[i] = 1
  let budget = min(MaxCoordinate,width)-n-1
  let target = if grid.fullWidth: budget else: min(budget,total)
  var used = n
  while used < target:
    var sum = 0.0
    var weights = newSeq[float](n)
    for i,w in wanted:
      if used >= total or result[i] < w:
        weights[i] = if grid.fit == ColumnFit.Balanced: 1.0 else: sqrt(w.float)
        sum += weights[i]
    let remaining = min(target-used, if used < total: total-used else: target-used)
    var share = 0.0
    for i,weight in weights:
      let before = round(share).int
      share += remaining.float*weight/sum
      var add = round(share).int-before
      if used < total: add = min(wanted[i]-result[i],add)
      result[i] += add
      used += add

const borders = [
  ["┌","┬","┐","├","┼","┤","└","┴","┘","─","│"],
  ["╔","╦","╗","╠","╬","╣","╚","╩","╝","═","║"],
  ["╭","┬","╮","├","┼","┤","╰","┴","╯","─","│"],
  ["┏","┳","┓","┣","╋","┫","┗","┻","┛","━","┃"]]

proc lines*(grid: TextTable,width: int): seq[Line] =
  let sizes = grid.columnWidths(width)
  if sizes.len == 0: return
  let chars = borders[ord(grid.border)]
  proc rule(at: int): Line =
    var s = chars[at]
    for i,w in sizes:
      if i > 0: s.add chars[at+1]
      s.add repeat(chars[9],w)
    initLine(initSpan(s & chars[at+2], grid.borderStyle))
  result.add rule(0)
  for y,row in grid.rows:
    var height = 1
    var wrapped = newSeq[seq[Line]](sizes.len)
    for x,cell in row:
      wrapped[x] = wrap(cell,sizes[x])
      height = max(height,wrapped[x].len)
    for j in 0..<height:
      var line = initLine(initSpan(chars[10],grid.borderStyle))
      for x,w in sizes:
        let overlay = if grid.selected.contains(initPosition(x,y)): grid.selectedStyle else: initStyle()
        var cell = if j < wrapped[x].len: wrapped[x][j] else: Line()
        cell.spans.add initSpan(spaces(max(0,w-cell.width)))
        for span in cell.spans:
          line.spans.add initSpan(span.content,cell.style.patch(span.style).patch(overlay))
        line.spans.add initSpan(chars[10],grid.borderStyle)
      result.add line
    if y < grid.rows.high: result.add rule(3)
  result.add rule(6)

proc render*(grid: TextTable,area: Rect,buf: var Buffer) =
  for i,row in grid.lines(area.width):
    if i >= area.height: break
    buf.setLine(area.x,area.y+i,row,area.width)

proc measure*(grid: TextTable,width: int): int = grid.lines(width).len
