## QR Model 2, versions 1 through 40. Adapted from OpenTUI qrcode.ts at
## c958ac51041445e0ba03ddfa9487d48846f948a5 (MIT). No external encoder.
import std/strutils
from std/unicode import runes, toUTF8, Rune
import ../../internal/qr/data
import ../../core/rendering/buffer

type
  QrEcc* {.pure.} = enum L, M, Q, H
  QrMode* {.pure.} = enum Numeric, Alphanumeric, Byte, Kanji, Eci
  QrSegment* = object
    mode*: QrMode
    count*: int
    bits*: string
  QrCode* = object
    version*, mask*: int
    ecc*: QrEcc
    modules*: seq[seq[bool]]
    codewords*: seq[int]

const
  alphabet = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ $%*+-./:"
  tags = [1,2,4,8,7]
  lengths = [[10,12,14],[9,11,13],[8,16,16],[8,10,12],[0,0,0]]

func put(bits: var string, value, n: int) =
  for i in countdown(n-1,0): bits.add (if ((value shr i) and 1) == 0: '0' else: '1')

func kanji(r: Rune): int =
  var lo = 0
  var hi: int = kanjiMap.high
  while lo <= hi:
    let mid = (lo+hi) div 2
    if kanjiMap[mid][0] == int(r): return kanjiMap[mid][1]
    if kanjiMap[mid][0] < int(r): lo = mid+1
    else: hi = mid-1
  -1

func eci*(assignment: int): QrSegment =
  result.mode = QrMode.Eci
  case assignment
  of 0..127: result.bits.put(assignment,8)
  of 128..16383: result.bits.put(0x8000 or assignment,16)
  of 16384..999999: result.bits.put(0xc00000 or assignment,24)
  else: raise newException(ValueError,"invalid ECI assignment")

func segment*(text: string, mode: QrMode): QrSegment =
  result.mode = mode
  result.count = text.len
  case mode
  of QrMode.Eci: raise newException(ValueError,"use eci for assignment numbers")
  of QrMode.Byte:
    for c in text: result.bits.put(ord(c),8)
  of QrMode.Kanji:
    result.count = 0
    for r in text.runes:
      let code = kanji(r)
      if code < 0: raise newException(ValueError,"not a QR Kanji character")
      result.bits.put(code,13)
      inc result.count
  of QrMode.Numeric, QrMode.Alphanumeric:
    let numeric = mode == QrMode.Numeric
    let n = if numeric: 3 else: 2
    var value = 0
    for i,c in text:
      let digit = alphabet.find(c)
      if digit < 0 or (numeric and digit > 9): raise newException(ValueError,"invalid QR character")
      value = value*(if numeric: 10 else: 45)+digit
      let count = i mod n+1
      if count == n or i == text.high:
        result.bits.put(value,if numeric: count*3+1 else: count*5+1)
        value = 0

func segments*(text: string, version: int, utf8 = true): seq[QrSegment] =
  ## Dynamic programming over digit triplets, alphanumeric pairs, byte and Kanji
  ## states. A state keeps the least costly prefix for its partial group.
  if version notin 1..40: raise newException(ValueError,"invalid QR version")
  if text.len == 0: return
  if text.len > 4*7089: raise newException(ValueError,"QR input too long")
  const modes = [QrMode.Numeric,QrMode.Numeric,QrMode.Numeric,QrMode.Alphanumeric,
                 QrMode.Alphanumeric,QrMode.Byte,QrMode.Kanji]
  const starts = [0,3,5,6]
  const next = [1,2,0,4,3,5,6]
  const inf = int.high div 4
  var costs = [inf,inf,inf,inf,inf,inf,inf]
  var history: seq[array[7,int]]
  var chars: seq[string]
  var best = -1
  for r in text.runes:
    let ch = r.toUTF8
    chars.add ch
    if chars.len > 7089: raise newException(ValueError,"QR input too long")
    var back: array[7,int]
    var updated = [inf,inf,inf,inf,inf,inf,inf]
    for i,mode in modes:
      if mode == QrMode.Numeric and ch[0] notin Digits: continue
      if mode == QrMode.Alphanumeric and ch[0] notin alphabet: continue
      if mode == QrMode.Kanji and kanji(r) < 0: continue
      let extra = [4,3,3,6,5,8*ch.len,13][i]
      let dest = next[i]
      updated[dest] = costs[i]+extra
      back[dest] = i
      if i == starts[ord(mode)]:
        let base = if best == -1: 0 else: costs[best]
        let fresh = base+4+lengths[ord(mode)][(version+7) div 17]+extra
        if fresh < updated[dest]:
          updated[dest] = fresh
          back[dest] = best
    costs = updated
    best = 0
    for i in 1..6:
      if costs[i] < costs[best]: best = i
    history.add back
  var selected = newSeq[QrMode](chars.len)
  for i in countdown(chars.high,0):
    selected[i] = modes[best]
    best = history[i][best]
  var start = 0
  var needsEci = false
  while start < chars.len:
    var stop = start
    var value = ""
    while stop < chars.len and selected[stop] == selected[start]:
      value.add chars[stop]
      if chars[stop].len > 1 and selected[start] == QrMode.Byte: needsEci = true
      inc stop
    result.add segment(value,selected[start])
    start = stop
  if needsEci and utf8: result.insert(eci(26))

func rawBytes(v: int): int =
  var bits = 16*v*v+128*v+64
  if v >= 2:
    let n = v div 7+2
    bits -= (25*n-10)*n-55
    if v >= 7: bits -= 36
  bits div 8

func capacity(v: int, level: QrEcc): int =
  rawBytes(v)-eccSize[ord(level)][v]*blockCount[ord(level)][v]

func multiply(x,y: int): int =
  for i in countdown(7,0):
    result = (result shl 1) xor ((result shr 7)*0x11d)
    if (y and (1 shl i)) != 0: result = result xor x

proc interleave(bits: string, v: int, level: QrEcc): seq[int] =
  let count = blockCount[ord(level)][v]
  let degree = eccSize[ord(level)][v]
  var generator = newSeq[int](degree)
  generator[^1] = 1
  var root = 1
  for i in 0..<degree:
    for j in 0..<degree:
      generator[j] = multiply(generator[j],root)
      if j+1 < degree: generator[j] = generator[j] xor generator[j+1]
    root = multiply(root,2)
  let short = rawBytes(v) div count-degree
  let shortCount = count-rawBytes(v) mod count
  var groups, checks: seq[seq[int]]
  var pos = 0
  for i in 0..<count:
    var group: seq[int]
    var remainder = newSeq[int](degree)
    for j in 0..<short+ord(i >= shortCount):
      var value = 0
      for k in 0..7: value = 2*value+ord(bits[pos+k] == '1')
      pos += 8
      group.add value
      let factor = value xor remainder[0]
      for k in 0..<degree:
        let following = if k+1 < degree: remainder[k+1] else: 0
        remainder[k] = following xor multiply(generator[k],factor)
    groups.add group
    checks.add remainder
  for i in 0..short:
    for g in groups:
      if i < g.len: result.add g[i]
  for i in 0..<degree:
    for g in checks: result.add g[i]

func maskCondition*(mask,x,y: int): bool =
  case mask
  of 0: (x+y) mod 2 == 0
  of 1: y mod 2 == 0
  of 2: x mod 3 == 0
  of 3: (x+y) mod 3 == 0
  of 4: (y div 2+x div 3) mod 2 == 0
  of 5: (x*y mod 2+x*y mod 3) == 0
  of 6: (x*y mod 2+x*y mod 3) mod 2 == 0
  of 7: ((x+y) mod 2+x*y mod 3) mod 2 == 0
  else: raise newException(ValueError,"invalid QR mask")

func formatBits*(level: QrEcc, mask: int): int =
  let data = [1,0,3,2][ord(level)]*8+mask
  var rem = data
  for _ in 0..<10: rem = (rem shl 1) xor ((rem shr 9)*0x537)
  ((data shl 10) or rem) xor 0x5412

func versionBits*(v: int): int =
  var rem = v
  for _ in 0..<12: rem = (rem shl 1) xor ((rem shr 11)*0x1f25)
  (v shl 12) or rem

proc matrix(q: QrCode, mask: int): seq[seq[bool]] =
  let n = q.version*4+17
  var fixed = newSeq[seq[bool]](n)
  result.setLen(n)
  for i in 0..<n:
    fixed[i].setLen(n)
    result[i].setLen(n)
  template mark(x,y: int, color: bool) =
    result[y][x] = color
    fixed[y][x] = true
  for i in 0..<n:
    mark(6,i,i mod 2 == 0)
    mark(i,6,i mod 2 == 0)
  for (cx,cy) in [(3,3),(n-4,3),(3,n-4)]:
    for y in max(0,cy-4)..min(n-1,cy+4):
      for x in max(0,cx-4)..min(n-1,cx+4):
        mark(x,y,max(abs(x-cx),abs(y-cy)) notin [2,4])
  if q.version > 1:
    let count = q.version div 7+2
    let step = if q.version == 32: 26 else: ((4*q.version+2*count+1) div (2*count-2))*2
    var centers = @[6]
    for i in countdown(count-2,0): centers.add n-7-step*i
    for cy in centers:
      for cx in centers:
        if (cx == 6 and cy in [6,n-7]) or (cx == n-7 and cy == 6): continue
        for y in -2..2:
          for x in -2..2: mark(cx+x,cy+y,max(abs(x),abs(y)) != 1)
  let format = formatBits(q.ecc,mask)
  for i in 0..14:
    let dark = ((format shr i) and 1) != 0
    if i < 8:
      mark(8,i+ord(i >= 6),dark)
      mark(n-1-i,8,dark)
    else:
      mark(14-i+ord(i == 8),8,dark)
      mark(8,n-15+i,dark)
  mark(8,n-8,true)
  if q.version >= 7:
    let info = versionBits(q.version)
    for i in 0..<18:
      let a = n-11+i mod 3
      let b = i div 3
      let dark = ((info shr i) and 1) != 0
      mark(a,b,dark)
      mark(b,a,dark)
  var index = 0
  var right = n-1
  while right > 0:
    if right == 6: dec right
    for k in 0..<n:
      let y = if ((right+1) and 2) == 0: n-1-k else: k
      for x in countdown(right,right-1):
        if fixed[y][x]: continue
        let dark = index < 8*q.codewords.len and
          (q.codewords[index div 8] and (128 shr (index mod 8))) != 0
        result[y][x] = dark xor maskCondition(mask,x,y)
        inc index
    right -= 2

func penalty(m: seq[seq[bool]]): int =
  let n = m.len
  var dark = 0
  for y in 0..<n:
    for x in 0..<n:
      if m[y][x]: inc dark
      if y > 0 and x > 0 and m[y][x] == m[y-1][x] and m[y][x] == m[y][x-1] and
          m[y][x] == m[y-1][x-1]: result += 3
    for vertical in [false,true]:
      var prev = false
      var run,bits: int
      for x in 0..<n:
        let color = if vertical: m[x][y] else: m[y][x]
        run = if color == prev: run+1 else: 1
        prev = color
        if run == 5: result += 3
        elif run > 5: inc result
        bits = (2*bits+ord(color)) and 0x7ff
        if x >= 10 and bits in [0x05d,0x5d0]: result += 40
  let total = n*n
  result += ((abs(dark*20-total*10)+total-1) div total-1)*10

proc encodeQr*(text: string, ecc = QrEcc.M, boost = true, mask = -1,
               minVersion = 1, maxVersion = 40, utf8 = true): QrCode =
  ## Select the smallest allowed version, then optionally strengthen ECC.
  if minVersion notin 1..40 or maxVersion notin minVersion..40 or mask notin -1..7:
    raise newException(ValueError,"invalid QR parameters")
  var bits = ""
  var valid = false
  for v in minVersion..maxVersion:
    if v == minVersion or v in [10,27]:
      bits.setLen(0)
      valid = true
      for s in segments(text,v,utf8):
        let width = lengths[ord(s.mode)][(v+7) div 17]
        if s.count >= (1 shl width):
          valid = false
          break
        bits.put(tags[ord(s.mode)],4)
        bits.put(s.count,width)
        bits.add s.bits
    if valid and bits.len <= capacity(v,ecc)*8:
      result.version = v
      break
  if result.version == 0: raise newException(ValueError,"QR input exceeds capacity")
  result.ecc = ecc
  if boost:
    for level in ecc..QrEcc.H:
      if bits.len <= capacity(result.version,level)*8: result.ecc = level
  let room = capacity(result.version,result.ecc)*8
  bits.put(0,min(4,room-bits.len))
  bits.put(0,(8-bits.len mod 8) mod 8)
  var pad = 0xec
  while bits.len < room:
    bits.put(pad,8)
    pad = pad xor 0xfd
  result.codewords = interleave(bits,result.version,result.ecc)
  var best = int.high
  for m in 0..7:
    if mask >= 0 and m != mask: continue
    let modules = result.matrix(m)
    let score = penalty(modules)
    if score < best:
      result.mask = m
      result.modules = modules
      best = score

proc halfBlocks*(q: QrCode): seq[string] =
  ## Black foreground on a white background, with a four-module quiet zone.
  let n = q.modules.len
  template dark(x,y: int): bool = x in 0..<n and y in 0..<n and q.modules[y][x]
  for y in countup(-4,n+3,2):
    var row = ""
    for x in -4..<n+4: row.add [" ","▀","▄","█"][ord(dark(x,y))+2*ord(dark(x,y+1))]
    result.add row

proc svg*(q: QrCode): string =
  let n = $(q.modules.len+8)
  result = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 " & n & " " & n &
    "\" shape-rendering=\"crispEdges\"><rect width=\"100%\" height=\"100%\" fill=\"white\"/><path d=\""
  for y,row in q.modules:
    for x,dark in row:
      if dark: result.add "M" & $(x+4) & " " & $(y+4) & "h1v1h-1z"
  result.add "\"/></svg>"

proc render*(q: QrCode, area: Rect, buf: var Buffer) =
  let n = q.modules.len+8
  if area.width < n or area.height < (n+1) div 2: return
  for i,row in q.halfBlocks:
    buf.setString(area.x,area.y+i,row,initStyle().withFg(ColorKind.Black).withBg(ColorKind.White))

func measure*(q: QrCode,width: int): int = (q.modules.len+9) div 2
