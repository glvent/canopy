## Large text with an original 3 by 5 pixel alphabet, JSON glyphs or FIGlet fonts.
import std/[strutils, json, tables]
import ../../core/rendering/buffer
import ../../core/text/unicode

type
  BigFont* = object
    height*: int
    chars*: Table[string,seq[string]]
    letterspace*: seq[string]
  BigText* = object
    text*: string
    font*: BigFont
    colors*: seq[Style]

proc pixelFont*(pixel = "█"): BigFont =
  ## Each octal digit encodes three pixels of a row, most significant first.
  const keys = "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 ?!-."
  const patterns = ["25755","65656","34443","65556","74647","74644","34553",
    "55755","72227","11152","55655","44447","57755","57775","25552","65644",
    "25573","65655","34216","72222","55557","55552","55775","55255","55222",
    "71247","75557","26227","71247","71317","55711","74617","64757","71122",
    "75757","75713","00000","71202","22202","00700","00002"]
  result.height = 5
  for i,key in keys:
    var glyph: seq[string]
    for row in patterns[i]:
      var line = ""
      for bit in countdown(2,0):
        line.add (if ((ord(row)-48) and (1 shl bit)) != 0: pixel else: spaces(displayWidth(pixel)))
      glyph.add line
    result.chars[$key] = glyph
  for i in 0..<5: result.letterspace.add " "

proc jsonFont*(source: string): BigFont =
  ## Read the OpenTUI JSON font shape. Color indices start at one.
  let data = parseJson(source)
  result.height = data["lines"].getInt
  if result.height notin 1..1024: raise newException(ValueError,"invalid font height")
  for line in data["letterspace"]: result.letterspace.add line.getStr
  for key,rows in data["chars"]:
    if rows.len != result.height: raise newException(ValueError,"invalid glyph height")
    for line in rows: result.chars.mgetOrPut(key,@[]).add line.getStr

proc figletFont*(source: string): BigFont =
  ## Load the mandatory printable ASCII glyphs of an FLF font at full width.
  let rows = source.splitLines
  if rows.len == 0 or not rows[0].startsWith("flf2a") or rows[0].len < 6:
    raise newException(ValueError,"missing FIGlet signature")
  let header = rows[0].splitWhitespace
  if header.len < 6: raise newException(ValueError,"incomplete FIGlet header")
  let hardblank = rows[0][5]
  result.height = parseInt(header[1])
  let comments = parseInt(header[5])
  if result.height notin 1..1024 or comments < 0 or comments >= rows.len or
      rows.len-1-comments < result.height*95: raise newException(ValueError,"truncated FIGlet font")
  var pos = 1+comments
  for c in ' '..'~':
    var glyph: seq[string]
    for y in 0..<result.height:
      var line = rows[pos]
      inc pos
      if line.len == 0: raise newException(ValueError,"missing FIGlet endmark")
      let mark = line[^1]
      line.setLen(line.len-1)
      if y == result.height-1 and line.len > 0 and line[^1] == mark: line.setLen(line.len-1)
      glyph.add line.replace(hardblank,' ')
    result.chars[$c] = glyph

proc initBigText*(text: string,font = pixelFont(),colors: seq[Style] = @[]): BigText =
  BigText(text: text,font: font,colors: colors)

proc appendTagged(row: var Line,text: string,colors: seq[Style]) =
  var i,index,start: int
  template flush() =
    if i > start:
      let style = if index in 0..<colors.len: colors[index] else: initStyle()
      row.spans.add initSpan(text[start..<i],style)
  while i < text.len:
    let close = text.continuesWith("</c",i)
    if close or text.continuesWith("<c",i):
      let a = i+(if close: 3 else: 2)
      var b = a
      while b < text.len and text[b] in Digits: inc b
      if b > a and b-a < 8 and b < text.len and text[b] == '>':
        flush()
        index = if close: 0 else: max(0,parseInt(text[a..<b])-1)
        i = b+1
        start = i
        continue
    inc i
  flush()

proc lines*(w: BigText): seq[Line] =
  for part in w.text.split('\n'):
    let base = result.len
    result.setLen(base+w.font.height)
    var first = true
    for ch in graphemes(part):
      let key = if ch in w.font.chars: ch elif ch.toUpperAscii in w.font.chars: ch.toUpperAscii else: "?"
      if key notin w.font.chars: continue
      let glyph = w.font.chars[key]
      for i in 0..<min(glyph.len,w.font.height):
        if not first and i < w.font.letterspace.len:
          result[base+i].appendTagged(w.font.letterspace[i],w.colors)
        result[base+i].appendTagged(glyph[i],w.colors)
      first = false

proc render*(w: BigText,area: Rect,buf: var Buffer) =
  for i,row in w.lines:
    if i >= area.height: break
    buf.setLine(area.x,area.y+i,row,area.width)

func measure*(w: BigText,width: int): int = w.font.height*(1+w.text.count('\n'))
