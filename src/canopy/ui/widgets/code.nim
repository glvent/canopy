## Source highlighting without a parser dependency. Capture endpoints are UTF-8 byte
## offsets into the original document. The end is exclusive.
import std/[algorithm, os, strutils, tables]
import ../../core/rendering/buffer
import ../../core/text/[unicode, wrap]
import ./gutter

type
  Capture* = object
    first*, last*: int
    scope*: string
  Highlighter* = proc(source, language: string): seq[Capture] {.closure.}
  SyntaxTheme* = Table[string, Style]
  CodeWrap* {.pure.} = enum None, Char, Word
  Code* = object
    source*, language*: string
    highlighter*: Highlighter
    theme*: SyntaxTheme
    conceal*: Table[string,string] ## Replace matching captures. An empty replacement hides them.
    wrap*: CodeWrap
    gutter*: LineNumbers
    offset*: int

func filetype*(name: string): string =
  ## Accept a filename, extension or Markdown info string.
  let info = name.strip.split(' ', 1)[0].toLowerAscii
  let (_,base,ext) = splitFile(info)
  let key = if ext.len > 0: ext[1..^1] else: base.strip(chars = {'.'})
  case key
  of "js","mjs","cjs","jsx": "javascript"
  of "ts","mts","cts": "typescript"
  of "md","mdown": "markdown"
  of "rs": "rust"
  of "py","pyi": "python"
  of "sh","bashrc","zsh","zshrc","shell": "bash"
  of "nimble","nims": "nim"
  of "yml": "yaml"
  of "h": "c"
  else: key

proc defaultSyntaxTheme*(): SyntaxTheme =
  for (scope,kind) in [("keyword", ColorKind.Magenta), ("string", ColorKind.Green),
      ("number",ColorKind.Cyan),("constant",ColorKind.Cyan),("function",ColorKind.Blue),
      ("type",ColorKind.Yellow), ("comment",ColorKind.DarkGray), ("variable",ColorKind.Yellow)]:
    result[scope] = initStyle().withFg(kind)

proc resolve*(theme: SyntaxTheme, scope: string): Style =
  ## Resolve the full scope, then the first component, then the default style.
  if scope in theme: return theme[scope]
  theme.getOrDefault(scope.split('.',1)[0],theme.getOrDefault("default"))

proc lex*(source, language: string): seq[Capture] =
  ## Small fallback scanner for JSON, Nim and shell scripts.
  let lang = filetype(language)
  if lang notin ["json","nim","bash"]: return
  var i = 0
  while i < source.len:
    let start = i
    let c = source[i]
    inc i
    var scope = ""
    if c == '#' and lang != "json":
      scope = "comment"
      while i < source.len and source[i] != '\n': inc i
    elif c == '"' or (c == '\'' and lang != "json"):
      scope = "string"
      while i < source.len and source[i] != '\n':
        let ch = source[i]
        inc i
        if ch == c: break
        if ch == '\\' and i < source.len: inc i
    elif c in Digits:
      scope = "number"
      while i < source.len and source[i] in Digits+{'.','_','e','E'}: inc i
    elif c in IdentStartChars or (lang == "bash" and c == '$'):
      while i < source.len and source[i] in IdentChars: inc i
      let word = source[start..<i]
      if word in ["true","false","nil","null"]: scope = "constant.builtin"
      elif lang == "nim" and word in ["proc","let","var","func","type","import","from",
          "export","case","of","object","ref","const","iterator","template","macro",
          "return","discard","if","else","elif","for","in","while","try","except","when",
          "and","or","not","do","break","continue","yield","defer","block","enum"]:
        scope = "keyword"
      elif lang == "bash":
        if c == '$': scope = "variable"
        elif word in ["if","then","fi","do","done","for","in","case","esac","else",
            "while","export","echo","exit","return","function"]: scope = "keyword"
    if scope.len > 0: result.add Capture(first: start, last: i, scope: scope)

proc initCode*(source: string, language = "", highlighter: Highlighter = lex): Code =
  Code(source: source, language: filetype(language), highlighter: highlighter,
    theme: defaultSyntaxTheme())

proc highlighted*(code: Code): seq[Line] =
  ## Sweep overlapping captures once. A more specific scope takes priority.
  var captures: seq[Capture]
  if code.highlighter != nil: captures = code.highlighter(code.source, code.language)
  var edges = @[0,code.source.len]
  for c in captures:
    if c.first >= 0 and c.last <= code.source.len and c.first < c.last:
      edges.add c.first
      edges.add c.last
  edges.sort()
  captures.sort(proc(a,b: Capture): int = cmp(a.first,b.first))
  result.add Line()
  var active: seq[int]
  var next, skipUntil: int
  for i in 1..<edges.len:
    let a = edges[i-1]
    let b = edges[i]
    if b <= a or a < skipUntil: continue
    while next < captures.len and captures[next].first <= a:
      if captures[next].first >= 0 and captures[next].last <= code.source.len: active.add next
      inc next
    var best = -1
    var specificity = -1
    for j in countdown(active.high,0):
      let c = captures[active[j]]
      if c.last <= a: active.del(j)
      elif c.scope.count('.') > specificity:
        best = active[j]
        specificity = c.scope.count('.')
    let scope = if best < 0: "default" else: captures[best].scope
    let style = code.theme.resolve(scope)
    var piece = code.source[a..<b]
    if best >= 0 and scope in code.conceal:
      piece = code.conceal[scope]
      skipUntil = captures[best].last
    var first = true
    for part in piece.split('\n'):
      if not first: result.add Line()
      first = false
      if part.len > 0:
        result[^1].spans.add initSpan(part.strip(leading = false, chars = {'\r'}),style)

proc wrapSource*(line: Line, width: int, mode: CodeWrap): seq[Line] =
  if width <= 0: return
  case mode
  of CodeWrap.None: result.add line
  of CodeWrap.Word: result = wrap(initText([line]),width,trim = false)
  of CodeWrap.Char:
    var col = 0
    result.add Line()
    for g in line.styledGraphemes:
      let w = cellWidth(g.symbol)
      if col > 0 and col+w > width:
        result.add Line()
        col = 0
      result[^1].spans.add initSpan(g.symbol,g.style)
      col += w

proc lines*(code: Code, width: int): seq[Line] =
  if width <= 0: return
  let source = code.highlighted
  let margin = min(width-1,code.gutter.width(source.len))
  for i,line in source:
    for j,row in wrapSource(line,width-margin,code.wrap):
      var outRow = row
      if margin > 0: outRow.spans.insert(code.gutter.label(code.gutter.first+i,margin,j>0))
      result.add outRow

proc render*(code: Code, area: Rect, buf: var Buffer) =
  let rows = code.lines(area.width)
  let start = clamp(code.offset,0,rows.len)
  for i in 0..<min(rows.len-start,area.height):
    buf.setLine(area.x,area.y+i,rows[start+i],area.width)

proc measure*(code: Code, width: int): int = code.lines(width).len
