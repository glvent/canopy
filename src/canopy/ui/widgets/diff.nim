## Unified patches and Myers shortest edit scripts. Hunk counts delimit the patch
## independently of trailing context or mail signatures.
import std/[algorithm, strutils, sets]
import ../../core/rendering/buffer
import ../../core/text/[unicode, wrap]
import ./[code, gutter]

type
  Hunk* = object
    oldStart*, newStart*: int
    header*: string
    lines*: seq[string]
  Diff* = object
    hunks*: seq[Hunk]
    split*, intraline*: bool
    gutter*: LineNumbers
    language*: string
    highlighter*: Highlighter
    wrap*: CodeWrap
    offset*: int
    concealed*: HashSet[int] ## Zero-based indices among signed lines across all hunks.
    added*, removed*: Style

func rangeInfo(s: string, sign: char): tuple[start,count: int] =
  if s.len < 2 or s[0] != sign: raise newException(ValueError,"invalid hunk range")
  let parts = s[1..^1].split(',')
  if parts.len > 2: raise newException(ValueError,"invalid hunk count")
  result.start = parseInt(parts[0])
  result.count = if parts.len == 2: parseInt(parts[1]) else: 1
  if result.start < 0 or result.count < 0 or result.start > int.high-result.count:
    raise newException(ValueError,"invalid hunk range")

proc parsePatch*(source: string): seq[Hunk] =
  ## Return only the first file. Raise ValueError for missing or malformed hunks.
  var rows = source.splitLines
  if rows.len > 0 and rows[^1] == "": rows.setLen(rows.len-1)
  var i = 0
  while i < rows.len:
    let raw = rows[i]
    inc i
    if not raw.startsWith("@@"):
      if result.len > 0 and (raw.startsWith("diff ") or raw.startsWith("--- ") or
          raw.startsWith("---\t")): break
      continue
    let parts = raw.splitWhitespace
    if parts.len < 4 or parts[0] != "@@" or parts[3] != "@@":
      raise newException(ValueError,"invalid hunk header")
    var old = rangeInfo(parts[1],'-')
    var new = rangeInfo(parts[2],'+')
    var h = Hunk(oldStart: old.start,newStart: new.start,header: raw)
    while old.count > 0 or new.count > 0:
      if i >= rows.len: raise newException(ValueError,"incomplete hunk")
      let line = if rows[i] == "": " " else: rows[i]
      inc i
      if line == "\\ No newline at end of file": continue
      if line[0] notin {'+','-',' '}: raise newException(ValueError,"invalid hunk line")
      if line[0] != '+': dec old.count
      if line[0] != '-': dec new.count
      if min(old.count,new.count) < 0: raise newException(ValueError,"incorrect hunk counts")
      h.lines.add line
    result.add h
  if result.len == 0: raise newException(ValueError,"no hunks")

proc myers*(a,b: openArray[string]): seq[string] =
  ## Signed lines in edit order. Store only reachable diagonals at each distance.
  var trace: seq[seq[int]]
  var x, y: int
  block search:
    for d in 0..a.len+b.len:
      if d > 4096: raise newException(ValueError,"edit distance exceeds 4096")
      var frontier = newSeq[int](d+1)
      for i in 0..d:
        let k = 2*i-d
        if d == 0: x = 0
        elif i == 0 or (i < d and trace[^1][i-1] < trace[^1][i]): x = trace[^1][i]
        else: x = trace[^1][i-1]+1
        y = x-k
        while x < a.len and y < b.len and a[x] == b[y]:
          inc x
          inc y
        frontier[i] = x
        if x >= a.len and y >= b.len: break search
      trace.add frontier
  for d in countdown(trace.len,1):
    let prev = trace[d-1]
    let i = (x-y+d) div 2
    let insert = i == 0 or (i < d and prev[i-1] < prev[i])
    let px = if insert: prev[i] else: prev[i-1]
    let py = px-(x-y+(if insert: 1 else: -1))
    while x > px and y > py:
      dec x
      dec y
      result.add " " & a[x]
    if insert:
      dec y
      result.add "+" & b[y]
    else:
      dec x
      result.add "-" & a[x]
  while x > 0:
    dec x
    result.add " " & a[x]
  result.reverse()

proc initDiff*(hunks: seq[Hunk], split = false): Diff =
  Diff(hunks: hunks, split: split, intraline: true, gutter: initLineNumbers(),
    wrap: CodeWrap.Char, highlighter: lex, added: initStyle().withFg(ColorKind.Green),
    removed: initStyle().withFg(ColorKind.Red))

proc initDiff*(source: string, split = false): Diff = initDiff(parsePatch(source),split)

proc diffTexts*(before,after: string, split = false): Diff =
  let a = if before.len == 0: @[] else: before.splitLines
  let b = if after.len == 0: @[] else: after.splitLines
  initDiff(@[Hunk(oldStart: 1,newStart: 1,lines: myers(a,b))],split)

proc syncScroll*(a,b: var Diff, offset: int) =
  a.offset = max(0,offset)
  b.offset = a.offset

proc changedSpan*(sign: char, text: string, added,removed: Style, width: int): Span =
  ## A fixed-width preview for permission dialogs.
  let raw = $sign & " " & text
  let shown = if width < 1: "" elif displayWidth(raw) > width: truncateWidth(raw,width-1) & "…" else: raw
  initSpan(shown & spaces(max(0,width-displayWidth(shown))), if sign == '+': added else: removed)

type Side = tuple[text: string, number: int]
proc sideRows(d: Diff, side,other: Side, width, margin: int): seq[Line] =
  if side.text == "" or width < 1: return
  let sign = side.text[0]
  let style = if sign == '+': d.added elif sign == '-': d.removed else: initStyle()
  let body = side.text[1..^1]
  var code = initCode(body,d.language,d.highlighter)
  var source = code.highlighted[0]
  var first, last: int
  if d.intraline and sign != ' ' and other.text.len > 0:
    let a = graphemes(body)
    let b = graphemes(other.text[1..^1])
    while first < min(a.len,b.len) and a[first] == b[first]: inc first
    var suffix = 0
    while suffix < min(a.len,b.len)-first and a[a.high-suffix] == b[b.high-suffix]: inc suffix
    last = a.len-suffix
  var decorated: Line
  var index = 0
  for glyph in source.styledGraphemes(style):
    let s = if index in first..<last: glyph.style.bold.underlined else: glyph.style
    decorated.spans.add initSpan(glyph.symbol,s)
    inc index
  let inset = min(width-1,margin+2)
  for i,row in wrapSource(decorated,width-inset,d.wrap):
    var line = Line()
    if inset >= 2:
      if margin > 0: line.spans.add d.gutter.label(side.number,inset-2,i>0)
      line.spans.add initSpan(if i > 0: "  " else: $sign & " ",style)
    line.spans.add row.spans
    result.add truncateLine(line,initStyle(),Alignment.Left,width).toLine

proc lines*(d: Diff, width: int): seq[Line] =
  if width < 1: return
  var index = 0
  for h in d.hunks:
    if h.header != "": result.add initLine(initSpan(truncateWidth(h.header,width),initStyle().dim))
    var old = h.oldStart
    var new = h.newStart
    let margin = d.gutter.width(max(old,new)+h.lines.len)
    var left,right: seq[Side]
    template emitPair(a,b: Side) =
      if d.split and width >= 3:
        let mid = (width-1) div 2
        let l = d.sideRows(a,b,mid,margin)
        let r = d.sideRows(b,a,width-mid-1,margin)
        for j in 0..<max(l.len,r.len):
          var row = if j < l.len: l[j] else: Line()
          row.spans.add initSpan(spaces(max(0,mid-row.width)) & "│")
          if j < r.len: row.spans.add r[j].spans
          result.add row
      else:
        result.add d.sideRows(a,b,width,margin)
        if b.text != a.text: result.add d.sideRows(b,a,width,margin)
    template flush() =
      if d.split:
        for j in 0..<max(left.len,right.len):
          let a = if j < left.len: left[j] else: default(Side)
          let b = if j < right.len: right[j] else: default(Side)
          emitPair(a,b)
      else:
        for j,a in left: result.add d.sideRows(a,if j < right.len: right[j] else: default(Side),width,margin)
        for j,b in right: result.add d.sideRows(b,if j < left.len: left[j] else: default(Side),width,margin)
      left.setLen(0)
      right.setLen(0)
    for raw in h.lines:
      if raw.len == 0: continue
      if raw[0] == ' ' or (raw[0] == '-' and right.len > 0): flush()
      if index notin d.concealed:
        case raw[0]
        of '-': left.add (raw,old)
        of '+': right.add (raw,new)
        else:
          let a: Side = (raw,old)
          let b: Side = (raw,new)
          emitPair(a,b)
      if raw[0] != '+': inc old
      if raw[0] != '-': inc new
      inc index
    flush()

proc render*(d: Diff, area: Rect, buf: var Buffer) =
  let rows = d.lines(area.width)
  let start = clamp(d.offset,0,rows.len)
  for i in 0..<min(area.height,rows.len-start):
    buf.setLine(area.x,area.y+i,rows[start+i],area.width)

proc measure*(d: Diff,width: int): int = d.lines(width).len
