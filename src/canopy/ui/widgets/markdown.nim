## Styled Markdown blocks for immediate-mode rendering. Task markers and link boundaries
## follow OpenTUI c958ac5 (markdown.zig, markdown-inline.zig, MIT).
import std/[options, strutils, tables]
from std/unicode import Rune, toUTF8, runeAt, isWhiteSpace
import ../../core/rendering/buffer
import ../../core/text/[wrap, unicode]
import ../../internal/markdown/entities
import ./code
from ../../runtime/terminal/index import ScrollbackSurface, Terminal, commit
import ../../internal/links
export links.detectLinks, links.LinkRange

type
  MarkdownKind* {.pure.} = enum Paragraph, Heading, Quote, Item, Code, Rule, Table, Math, Blank
  MarkdownBlock* = object
    kind*: MarkdownKind
    body*, prefix*, language*: string
    level*: int
  Markdown* = object
    ## Append to a streaming document with append, and seal its last block with finish.
    conceal*, concealCode*, math*, grid*, fullWidth*: bool
    unchecked*, checked*: string
    style*, codeStyle*, linkStyle*: Style
    highlighter*: Highlighter
    codeReplacements*: Table[string,string] ## Concealed syntax scopes when concealCode is enabled.
    inlineHook*: proc(span: Span): Span {.closure.}
    renderBlock*: proc(item: MarkdownBlock, width: int): seq[Line] {.closure.}
    blocks*: seq[MarkdownBlock]
    committedBlockCount*: int
    sealedItems, sealedGroups: int
    tail: string
    total: int
    streaming: bool
    definitions: Table[string,string]

const MarkdownLimit* = 64*1024*1024

func entity(name: string): string =
  if name.len == 0: return
  if name[0] == '#':
    let hex = name.len >= 2 and name[1] in {'x','X'}
    let digits = name[(if hex: 2 else: 1)..^1]
    if digits.len == 0 or digits.len > (if hex: 6 else: 7) or
        not digits.allCharsInSet(if hex: HexDigits else: Digits): return
    let n = if hex: parseHexInt(digits) else: parseInt(digits)
    return Rune(if n in 1..0x10ffff and n notin 0xd800..0xdfff: n else: 0xfffd).toUTF8
  var lo = 0
  var hi = entityTable.len
  while lo < hi:
    let mid = (lo+hi) div 2
    let (key,a,b) = entityTable[mid]
    if key == name:
      result = Rune(a).toUTF8
      if b != 0: result.add Rune(b).toUTF8
      return
    if key < name: lo = mid+1
    else: hi = mid

proc inlineSpans(md: Markdown, text: string, base: Style, depth: int): seq[Span] =
  if depth >= 32: return @[initSpan(text,base)]
  var plain = ""
  template flush() =
    if plain.len > 0:
      result.add initSpan(plain,base)
      plain = ""
  var i = 0
  while i < text.len:
    let ch = text[i]
    if ch == '\\' and i+1 < text.len and text[i+1] in {'!'..'~'}-IdentChars:
      plain.add text[i+1]
      i += 2
      continue
    if ch == '&':
      let stop = text.find(';',i+1,min(text.high,i+34))
      if stop > i:
        let value = entity(text[i+1..<stop])
        if value != "":
          plain.add value
          i = stop+1
          continue
    if ch == '[':
      let endLabel = text.find(']',i+1)
      if endLabel > i:
        let label = text[i+1..<endLabel]
        var stop = endLabel+1
        var target = ""
        if stop < text.len and text[stop] in {'(','['}:
          let direct = text[stop] == '('
          let endTarget = text.find(if direct: ')' else: ']',stop+1)
          if endTarget > stop:
            let value = text[stop+1..<endTarget].strip
            if direct: target = value.split(' ',1)[0].strip(chars = {'<','>'})
            else: target = md.definitions.getOrDefault((if value == "": label else: value).toLowerAscii)
            stop = endTarget+1
        else: target = md.definitions.getOrDefault(label.toLowerAscii)
        if target.len > 0:
          flush()
          result.add initSpan(if md.conceal: label & " (" & target & ")" else: text[i..<stop],
            base.patch(md.linkStyle).withLink(target))
          i = stop
          continue
    if ch in {'h','w','f','<'}:
      let hit = linkAt(text,i+ord(ch == '<'))
      if hit.last > i:
        flush()
        result.add initSpan(text[hit.first..<hit.last],base.patch(md.linkStyle).withLink(hit.url))
        i = hit.last
        if ch == '<' and i < text.len and text[i] == '>': inc i
        continue
    if ch in {'*','_','~','\x60'} or (ch == '$' and md.math):
      var n = 1
      while i+n < text.len and text[i+n] == ch: inc n
      if (ch == '~' and n != 2) or (ch == '_' and i > 0 and text[i-1] in Letters):
        plain.add text[i..<i+n]
        i += n
        continue
      let delimiter = text[i..<i+n]
      if md.streaming and ch == '\x60' and i+n == text.len:
        break
      var close = text.find(delimiter,i+n)
      if n == 1 and ch in {'*','_'}:
        while close >= 0 and close+1 < text.len and text[close+1] == ch:
          close = text.find(delimiter, close+2)
      if ch == '$' and ((close > i+n and close+1 < text.len and text[close+1] in Digits) or
          (md.streaming and (close < 0 or close+n == text.len))):
        plain.add delimiter
        i += n
        continue
      if close > i+n and ch in {'*','_','~'} and (text[i+n] in Whitespace or
          text[close-1] in Whitespace or text.runeAt(i+n).isWhiteSpace):
        plain.add delimiter
        i += n
        continue
      if close > i+n or (close < 0 and md.streaming and i+n < text.len):
        let body = text[i+n..<(if close < 0: text.len else: close)]
        var style = base
        case ch
        of '\x60', '$': style = style.patch(md.codeStyle)
        of '~': style = style.crossedOut()
        else:
          if n >= 2: style = style.bold()
          if n mod 2 == 1: style = style.italic()
        flush()
        if not md.conceal: result.add initSpan(delimiter,base)
        if ch in {'\x60','$'}: result.add initSpan(body,style)
        else: result.add md.inlineSpans(body,style,depth+1)
        if not md.conceal and close >= 0: result.add initSpan(delimiter,base)
        i = if close < 0: text.len else: close+n
        continue
      plain.add delimiter
      i += n
      continue
    plain.add ch
    inc i
  flush()

proc inlineMarkdown*(md: Markdown, text: string, base = initStyle()): seq[Span] =
  result = md.inlineSpans(text,md.style.patch(base),0)
  if md.inlineHook != nil:
    for span in result.mitems: span = md.inlineHook(span)

func listPrefix(line: string): int =
  var i = 0
  while i < line.len and line[i] == ' ': inc i
  let first = i
  while i < line.len and line[i] in Digits: inc i
  if i+1 >= line.len or line[i+1] != ' ': return
  if (i == first and line[i] in {'-','+','*'}) or
      (i > first and i-first <= 9 and line[i] in {'.',')'}): return i+2

func tableSeparator(line: string): bool =
  if '|' notin line: return false
  for col in line.strip(chars = {' ','|'}).split('|'):
    let s = col.strip.strip(chars = {':'})
    if s.len == 0 or not s.allCharsInSet({'-'}): return false
  true

proc parseTail(md: var Markdown, final: bool) =
  let previousSeal = md.sealedItems
  md.blocks.setLen(previousSeal)
  var start = 0
  var pos = 0
  var fence = ""
  var item: MarkdownBlock
  var hasItem = false
  template emit() =
    if hasItem:
      md.blocks.add item
      hasItem = false
      item = MarkdownBlock()
  while pos < md.tail.len:
    let nl = md.tail.find('\n',pos)
    let stop = if nl < 0: md.tail.len else: nl
    var line = md.tail[pos..<stop]
    if line.endsWith("\r"): line.setLen(line.len-1)
    pos = stop+1
    let stripped = line.strip
    if fence != "":
      if not final and nl < 0 and stripped.len > 0 and fence.startsWith(stripped):
        break
      if stripped.startsWith(fence) and stripped.allCharsInSet({fence[0]}):
        fence = ""
        emit()
      else:
        if item.body.len > 0: item.body.add '\n'
        item.body.add line
      continue
    if stripped == "":
      emit()
      if nl >= 0:
        start = pos
        md.sealedItems = md.blocks.len
      continue
    if stripped.startsWith("\x60\x60\x60") or stripped.startsWith("~~~") or (md.math and stripped == "$$"):
      emit()
      var n = 1
      while n < stripped.len and stripped[n] == stripped[0]: inc n
      fence = stripped[0..<n]
      item = MarkdownBlock(kind: if fence == "$$": MarkdownKind.Math else: MarkdownKind.Code,
        language: stripped[n..^1].strip, prefix: fence)
      hasItem = true
      continue
    if not final and stripped.startsWith("[") and stripped.endsWith("]:") and pos >= md.tail.len:
      break
    if stripped.startsWith("[") and stripped.endsWith("]:") and pos < md.tail.len:
      let next = md.tail.find('\n',pos)
      let target = md.tail[pos..<(if next == -1: md.tail.len else: next)].strip
      if target != "" and md.definitions.len < 4096:
        emit()
        if final or next >= 0: md.definitions[stripped[1..^3].toLowerAscii] = target
        pos = if next == -1: md.tail.len else: next+1
        continue
    if stripped.startsWith("[") and "]:" in stripped:
      let cut = stripped.find("]:")
      if cut > 1 and cut+2 < stripped.len and md.definitions.len < 4096:
        emit()
        if final or nl >= 0:
          let key = stripped[1..<cut].toLowerAscii
          if not md.definitions.hasKey(key):
            md.definitions[key] = stripped[cut+2..^1].strip.split(' ',1)[0]
        continue
    if hasItem and item.kind == MarkdownKind.Paragraph and
        (stripped.allCharsInSet({'='}) or stripped.allCharsInSet({'-'})):
      if not final and nl < 0: break
      item.body.add "\n" & stripped
      item.kind = MarkdownKind.Heading
      item.level = if stripped[0] == '=': 1 else: 2
      emit()
      continue
    if hasItem and item.kind == MarkdownKind.Paragraph and '|' in item.body and line.tableSeparator:
      if not final and nl < 0: break
      item.kind = MarkdownKind.Table
      item.prefix = line
      continue
    if hasItem and item.kind == MarkdownKind.Table and '|' in line:
      item.body.add "\n" & line
      continue
    let marker = listPrefix(line)
    var level = 0
    while level < stripped.len and stripped[level] == '#': inc level
    if level in 1..6 and (level == stripped.len or stripped[level] == ' '):
      emit()
      md.blocks.add MarkdownBlock(kind: MarkdownKind.Heading, level: level, body: stripped[level..^1].strip)
    elif marker > 0:
      emit()
      md.blocks.add MarkdownBlock(kind: MarkdownKind.Item, prefix: line[0..<marker],body: line[marker..^1])
    elif stripped.len >= 3 and stripped[0] in {'-','*','_'} and stripped.allCharsInSet({stripped[0]}):
      emit()
      md.blocks.add MarkdownBlock(kind: MarkdownKind.Rule)
    elif stripped[0] == '>':
      emit()
      var body = stripped[1..^1]
      if body.startsWith(" "): body = body[1..^1]
      if md.blocks.len > md.sealedItems and md.blocks[^1].kind == MarkdownKind.Quote:
        md.blocks[^1].body.add "\n" & body
      else: md.blocks.add MarkdownBlock(kind: MarkdownKind.Quote, prefix: "│ ",body: body)
    elif line.startsWith("  ") and md.blocks.len > md.sealedItems and
        md.blocks[^1].kind == MarkdownKind.Item and not hasItem:
      md.blocks[^1].body.add "\n" & stripped
    elif line.startsWith("    ") and not hasItem:
      md.blocks.add MarkdownBlock(kind: MarkdownKind.Code,body: line[4..^1])
    else:
      if hasItem and item.kind != MarkdownKind.Paragraph: emit()
      if hasItem: item.body.add '\n'
      item.body.add stripped
      hasItem = true
  # A trailing line containing a pipe can still turn into a table. Show only
  # its unambiguous leading text until the separator line is complete.
  if not final and hasItem and item.kind == MarkdownKind.Paragraph and
      '\n' notin item.body and '|' in item.body:
    item.body.setLen(item.body.find('|'))
    if item.body.len == 0: hasItem = false
  emit()
  if final:
    md.sealedItems = md.blocks.len
    md.tail = ""
  elif start > 0: md.tail = md.tail[start..^1]
  for i in previousSeal..<md.sealedItems:
    let kind = md.blocks[i].kind
    if i == 0 or kind notin {MarkdownKind.Item, MarkdownKind.Quote} or md.blocks[i-1].kind != kind:
      inc md.sealedGroups
  # A list may still receive an indented continuation after a blank line.
  let openList = not final and md.sealedItems > 0 and md.blocks[md.sealedItems-1].kind == MarkdownKind.Item
  md.committedBlockCount = max(md.committedBlockCount,md.sealedGroups-ord(openList))

proc initMarkdown*(source = "", streaming = false, math = false): Markdown =
  if source.len > MarkdownLimit: raise newException(ValueError, "Markdown exceeds 64 MiB")
  result = Markdown(conceal: true, grid: true, math: math, streaming: streaming, tail: source,
    total: source.len, checked: "☑", unchecked: "☐", linkStyle: initStyle().underlined(),
    codeStyle: initStyle().withFg(ColorKind.Cyan))
  result.parseTail(not streaming)

proc append*(md: var Markdown, chunk: string) =
  ## Only the uncommitted tail is parsed again.
  if not md.streaming: raise newException(ValueError, "Markdown stream is closed")
  if chunk.len > MarkdownLimit-md.total: raise newException(ValueError, "Markdown exceeds 64 MiB")
  md.total += chunk.len
  md.tail.add chunk
  md.parseTail(false)

proc finish*(md: var Markdown) =
  if md.streaming:
    md.streaming = false
    md.parseTail(true)

func columnsOf(line: string): seq[string] =
  var value = ""
  var i = 0
  let raw = line.strip.strip(chars = {'|'})
  while i < raw.len:
    if raw[i] == '|' and result.len < 127:
      result.add value.strip
      value = ""
    elif raw[i] == '\\' and i+1 < raw.len and raw[i+1] == '|':
      value.add '|'
      inc i
    else: value.add raw[i]
    inc i
  result.add value.strip

proc tableLines(md: Markdown, item: MarkdownBlock, width: int): seq[Line] =
  let alignment = columnsOf(item.prefix)
  let columns = alignment.len
  if columns == 0: return
  var rows: seq[seq[Line]]
  var widths = newSeq[int](columns)
  for line in item.body.split('\n'):
    let fields = columnsOf(line)
    var row = newSeq[Line](columns)
    for i in 0..<columns:
      if i < fields.len:
        row[i] = initLine(md.inlineMarkdown(fields[i],if rows.len == 0: initStyle().bold() else: initStyle()))
      widths[i] = max(widths[i],max(1,row[i].width))
    rows.add row
  var total = 0
  for w in widths: total += w
  let room = max(columns,width-columns-1)
  if total > room:
    var low = 1
    var high = room
    while low < high:
      let mid = (low+high+1) div 2
      var used = 0
      for w in widths: used += min(w,mid)
      if used <= room: low = mid
      else: high = mid-1
    for w in widths.mitems: w = min(w,low)
  elif md.fullWidth:
    for i,w in widths.mpairs:
      w += (room-total) div columns + ord(i < (room-total) mod columns)
  let sep = if md.grid: "│" else: " "
  proc rule(a,b,c: string): Line =
    var text = a
    for i,w in widths:
      if i > 0: text.add b
      text.add repeat("─",w)
    initLine(text & c)
  if md.grid: result.add rule("┌","┬","┐")
  for index,row in rows:
    var cells: seq[seq[Line]]
    var height = 1
    for i,cell in row:
      cells.add wrap(initText([cell]),widths[i])
      height = max(height,cells[^1].len)
    for y in 0..<height:
      var line = initLine(sep)
      for x in 0..<columns:
        let cell = if y < cells[x].len: cells[x][y] else: Line()
        let pad = max(0,widths[x]-cell.width)
        let left = if not alignment[x].endsWith(":"): 0
          elif alignment[x].startsWith(":"): pad div 2 else: pad
        if left > 0: line.spans.add initSpan(repeat(' ',left))
        line.spans.add cell.spans
        line.spans.add initSpan(repeat(' ',pad-left) & sep)
      result.add line
    if md.grid and index < rows.high: result.add rule("├","┼","┤")
  if md.grid: result.add rule("└","┴","┘")

proc wrapCode*(line: string, width: int): seq[string] =
  ## Prefer a word or path delimiter. Keep indentation on continuation rows.
  if width < 1: return
  let leading = min(width-1,line.len-line.strip(trailing = false).len)
  var bounds: seq[Slice[int]]
  for glyph in graphemeBounds(line): bounds.add glyph
  var first, pos: int
  while pos < line.len:
    let indent = if pos == 0: "" else: repeat(' ',leading)
    var finish = pos
    var breakpoint = pos
    var cells = indent.len
    for i in first..<bounds.len:
      let glyph = line[bounds[i]]
      let w = cellWidth(glyph)
      if cells+w > width: break
      cells += w
      finish = bounds[i].b+1
      if glyph in [" ", ":", "/", "-"]: breakpoint = finish
    if finish == pos: finish = bounds[first].b+1
    if finish < line.len and breakpoint > pos+leading: finish = breakpoint
    result.add indent & line[pos..<finish].strip(leading = false)
    pos = finish
    while first < bounds.len and bounds[first].b < finish: inc first
  if line.len == 0: result.add ""

type BlockRows* = tuple[first,last: int] ## Half-open visual row range.

proc layout(md: Markdown, width, depth: int, ranges: ptr seq[BlockRows] = nil): seq[Line] =
  ## Lay out a document at the supplied width. Custom renderers may return no rows to defer.
  if width <= 0: return
  var previous = MarkdownKind.Blank
  var orderedWidth = 0
  for idx,item in md.blocks:
    if item.kind == MarkdownKind.Item and previous != MarkdownKind.Item:
      orderedWidth = 0
      var j = idx
      while j < md.blocks.len and md.blocks[j].kind == MarkdownKind.Item:
        let marker = md.blocks[j].prefix
        if marker[0] in Digits:
          orderedWidth = max(orderedWidth,marker.len)
          if md.streaming and j == md.blocks.high and md.tail.endsWith("\n"):
            # Reserve space for the next marker before it grows another digit.
            let number = parseInt(marker[0..^3])
            orderedWidth = max(orderedWidth,($(number+1)).len+2)
        inc j
    let group = previous == item.kind and item.kind in {MarkdownKind.Item,MarkdownKind.Quote}
    if not group:
      if ranges != nil and ranges[].len > 0: ranges[][^1].last = result.len
      if result.len > 0 and (item.kind != MarkdownKind.Code or item.body.len > 0): result.add Line()
      if ranges != nil: ranges[].add (result.len,result.len)
    if item.kind == MarkdownKind.Code and item.body.len == 0: continue
    previous = item.kind
    if md.renderBlock != nil:
      let custom = md.renderBlock(item,width)
      if custom.len > 0:
        result.add custom
        continue
    var prefix = item.prefix
    var body = item.body
    var style = md.style
    case item.kind
    of MarkdownKind.Table:
      result.add md.tableLines(item,width)
      continue
    of MarkdownKind.Rule:
      result.add initLine(repeat("─",width))
      continue
    of MarkdownKind.Code, MarkdownKind.Math:
      if item.kind == MarkdownKind.Code and md.highlighter != nil:
        var source = initCode(body,item.language,md.highlighter)
        source.wrap = CodeWrap.Word
        if md.concealCode: source.conceal = md.codeReplacements
        for row in source.lines(width):
          var styled = row
          styled.style = style.patch(md.codeStyle)
          result.add styled
        continue
      for row in body.split('\n'):
        for part in wrapCode(row.replace("\t","    "),width):
          result.add initLine(initSpan(part,style.patch(md.codeStyle)))
      continue
    of MarkdownKind.Heading:
      style = style.bold()
      if not md.conceal and '\n' notin body: prefix = repeat('#',item.level) & " "
    of MarkdownKind.Item:
      if prefix[0] in Digits: prefix = align(prefix,orderedWidth)
      elif prefix[0] == ' ' and orderedWidth > 0: prefix = repeat(' ',orderedWidth) & prefix
      if body.len >= 3 and body[0] == '[' and body[1] in {' ', 'x', 'X'} and body[2] == ']' and
          (body.len == 3 or body[3] == ' '):
        let done = body[1] != ' '
        prefix.add (if not md.conceal: (if done: "[x]" else: "[ ]")
          elif done: md.checked else: md.unchecked) & " "
        body = body[3..^1].strip
    of MarkdownKind.Quote:
      if body.len == 0:
        result.add initLine(prefix)
        continue
      if depth < 32:
        var nested = initMarkdown(body,math = md.math)
        nested.codeStyle = md.codeStyle
        nested.linkStyle = md.linkStyle
        nested.style = md.style
        nested.conceal = md.conceal
        nested.grid = md.grid
        nested.highlighter = md.highlighter
        nested.concealCode = md.concealCode
        nested.codeReplacements = md.codeReplacements
        nested.inlineHook = md.inlineHook
        nested.renderBlock = md.renderBlock
        for row in nested.layout(max(1,width-2),depth+1):
          result.add initLine(@[initSpan(prefix,style)] & row.spans)
        continue
    else: discard
    let indent = displayWidth(prefix)
    var wrapped: seq[Line]
    for part in body.split('\n'):
      let spans = md.inlineMarkdown(if part.len > 0 and part.runeAt(0).isWhiteSpace and part == part.runeAt(0).toUTF8: "" else: part,style)
      wrapped.add wrap(initText([initLine(spans)]),max(1,width-indent))
    for i,row in wrapped:
      var line = initLine(if i == 0: prefix else: repeat(' ',indent))
      line.spans.add row.spans
      result.add line

  if ranges != nil and ranges[].len > 0: ranges[][^1].last = result.len

proc blockRows*(md: Markdown, width: int): seq[BlockRows] =
  ## Measure top-level blocks, treating a list as one block.
  discard md.layout(width,0,addr result)

proc commit*[B](surface: var ScrollbackSurface, terminal: var Terminal[B], md: Markdown, width: int) =
  ## Commit only finalized blocks. Keep the same width throughout this surface's lifetime.
  if width < 1: return
  var ranges: seq[BlockRows]
  let rows = md.layout(width,0,addr ranges)
  let count = min(md.committedBlockCount,ranges.len)
  if count > 0: surface.commit(terminal,rows,ranges[count-1].last)

proc lines*(md: Markdown, width: int): seq[Line] = md.layout(width,0)

proc render*(md: Markdown, area: Rect, buf: var Buffer) =
  for i,line in md.lines(area.width):
    if i >= area.height: break
    buf.setLine(area.x,area.y+i,line,area.width)

proc measure*(md: Markdown, width: int): int = md.lines(width).len

proc targetAt*(md: Markdown, x,y,width: int): Option[string] =
  ## Resolve a document-relative cell, with the same width used to draw it.
  if x notin 0..<width or y < 0: return
  let rows = md.lines(width)
  if y >= rows.len: return
  var left = 0
  for span in rows[y].spans:
    left += span.width
    if x < left:
      if span.style.link.isSome and span.style.link.get != NoLink:
        return some(span.style.link.get.url)
      return
