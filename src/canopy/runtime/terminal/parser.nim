## Incremental VT input decoder. Incomplete UTF-8 and escape sequences stay buffered.
##
## Terminal replies are kept apart from events. CSI sequences with a private prefix (`?`, `>`,
## `=`), cursor position reports and window size reports go to the reply queue. DCS (`ESC P`),
## APC (`ESC _`) and OSC (`ESC ]`) strings are framed as replies only while `awaitReplies(true)`
## is in effect; otherwise those bytes stay `Alt+P`, `Alt+_` and `Alt+]`, as typed keys produce
## them.
##
## The decoder has no clock. Its owner calls `timeout` when buffered bytes have waited long
## enough, which resolves a lone `ESC` as the Escape key and gives up on a sequence that was cut
## short. Decoding follows OpenTUI's parser conformance vectors; tools/opentui/README.md lists
## the rows where Canopy differs on purpose.
import std/[options, parseutils, sequtils, strutils]

import ./events
export events

type
  InputParser* = object
    ## `pending` keeps bytes that cannot yet be decoded, so a sequence split across reads is
    ## resolved on the next `feed`.
    pending*: string
    kittyKeyboard*: bool
      ## Set while the Kitty keyboard protocol is on. `CSI R` is then always a cursor position
      ## report, and a `CSI u` key cut by a pause is completed by the bytes that follow.
    queued: seq[Event]
    replies: seq[string]
    order: seq[bool] # one entry per undelivered output, oldest first; true for a reply
    pasteMode, awaitingReplies, queryCursorPending: bool
    cursorReports, pixelReports: int
    recovering: bool # a lone ESC just timed out, so `[<...` or `[M...` may be its mouse report
    deferred: int # length of a cut-off CSI that one timeout let wait; 0 when there is none
    lastButton: Option[MouseButton] # the button an X10 release belongs to
  ParsedItem* = object
    ## One decoded output, in arrival order: an event, or a terminal reply's raw bytes.
    isReply*: bool
    event*: Event
    reply*: string

const maxReplies = 64
  ## Older replies are dropped beyond this, so an application that never reads them stays bounded.

func initInputParser*(): InputParser = InputParser()
func pendingBytes*(parser: InputParser): int = parser.pending.len
func hasEvents*(parser: InputParser): bool = parser.queued.len > 0

proc consume(s: var string, count: int) =
  if count >= s.len: s.setLen(0)
  else: s = s[count..^1]

proc nextEvent*(parser: var InputParser): Option[Event] =
  if parser.queued.len == 0: return none(Event)
  result = some(parser.queued[0]); parser.queued.delete(0)
  parser.order.delete(parser.order.find(false))

proc drain*(parser: var InputParser): seq[Event] =
  ## Takes every decoded event; bytes still awaiting more input stay buffered.
  result = parser.queued; parser.queued.setLen(0)
  parser.order.keepItIf(it)

func hasReplies*(parser: InputParser): bool = parser.replies.len > 0

proc nextReply*(parser: var InputParser): Option[string] =
  ## The oldest undelivered terminal reply, as its raw bytes.
  if parser.replies.len == 0: return none(string)
  result = some(parser.replies[0]); parser.replies.delete(0)
  parser.order.delete(parser.order.find(true))

proc takeReplies*(parser: var InputParser): seq[string] =
  result = parser.replies; parser.replies.setLen(0)
  parser.order.keepItIf(not it)

proc takeAll*(parser: var InputParser): seq[ParsedItem] =
  ## Takes every decoded event and reply, interleaved in the order their bytes arrived.
  var event, reply = 0
  for isReply in parser.order:
    if isReply: result.add ParsedItem(isReply: true, reply: parser.replies[reply]); inc reply
    else: result.add ParsedItem(event: parser.queued[event]); inc event
  parser.queued.setLen(0); parser.replies.setLen(0); parser.order.setLen(0)

proc emit(parser: var InputParser, event: Event) =
  parser.queued.add event; parser.order.add false

proc addReply(parser: var InputParser, raw: string) =
  if parser.replies.len >= maxReplies:
    parser.replies.delete(0); parser.order.delete(parser.order.find(true))
  parser.replies.add raw; parser.order.add true

proc pushResize*(parser: var InputParser, width, height: int) = parser.emit resizeEvent(width, height)

# xterm and Kitty encode modifiers as a bitmask plus one, so 1 means "no modifier".
func xtermModifiers(value: int): KeyModifiers =
  let bits = max(0, value-1)
  if (bits and 1) != 0: result.incl KeyModifier.Shift
  if (bits and 2) != 0: result.incl KeyModifier.Alt
  if (bits and 4) != 0: result.incl KeyModifier.Control
  if (bits and 8) != 0: result.incl KeyModifier.Super
  if (bits and 16) != 0: result.incl KeyModifier.Hyper
  if (bits and 32) != 0: result.incl KeyModifier.Meta
  if (bits and 64) != 0: result.incl KeyModifier.CapsLock
  if (bits and 128) != 0: result.incl KeyModifier.NumLock

# Mouse flags carry modifiers in bits 2..4, unlike the xterm key encoding.

func mouseModifiers(value: int): KeyModifiers =
  if (value and 4) != 0: result.incl KeyModifier.Shift
  if (value and 8) != 0: result.incl KeyModifier.Alt
  if (value and 16) != 0: result.incl KeyModifier.Control

# Sequence length implied by a UTF-8 lead byte; 0 rejects continuation bytes and the
# overlong/out-of-range leads C0, C1, and F5..FF.

func utf8Length(first: int): int =
  if first < 0x80: 1 elif first in 0xC2..0xDF: 2 elif first in 0xE0..0xEF: 3 elif first in 0xF0..0xF4: 4 else: 0

# Rejects overlong encodings, surrogates, and codepoints past U+10FFFF, which the lead byte
# alone cannot exclude.

func validUtf8At(s: string, length: int): bool =
  if length <= 1: return length == 1
  for i in 1..<length:
    if (ord(s[i]) and 0xC0) != 0x80: return false
  let a = ord(s[0]); let b = ord(s[1])
  if a == 0xE0 and b < 0xA0: return false
  if a == 0xED and b >= 0xA0: return false
  if a == 0xF0 and b < 0x90: return false
  if a == 0xF4 and b >= 0x90: return false
  true

func parseNumber(s: string, default = 0): int =
  if s.len == 0: return default
  var consumed = parseInt(s, result)
  if consumed != s.len: return default

# A C0 control or DEL as the key that sends it.
func controlKey(code: int, mods: KeyModifiers = {}): Event =
  case code
  of 0: keyEvent(KeyCode.Character, " ", mods+{KeyModifier.Control})
  of 8, 127: keyEvent(KeyCode.Backspace, modifiers = mods)
  of 9: keyEvent(KeyCode.Tab, modifiers = mods)
  of 10, 13: keyEvent(KeyCode.Enter, modifiers = mods)
  of 27: keyEvent(KeyCode.Escape, modifiers = mods)
  of 28..31: keyEvent(KeyCode.Character, $char(code+64), mods+{KeyModifier.Control})
  else: keyEvent(KeyCode.Character, $char(ord('a')+code-1), mods+{KeyModifier.Control})

# A byte above 0x7F that is not UTF-8 is a terminal's eight-bit Alt: the key with its high bit set.
func eightBitKey(code: int): Event =
  let key = code-0x80
  if key < 32 or key == 127: controlKey(key, {KeyModifier.Alt})
  else: keyEvent(KeyCode.Character, $char(key), {KeyModifier.Alt})

func keyFromFinal(final: char, mods: KeyModifiers = {}): Event =
  case final
  of 'A': keyEvent(KeyCode.Up, modifiers = mods)
  of 'B': keyEvent(KeyCode.Down, modifiers = mods)
  of 'C': keyEvent(KeyCode.Right, modifiers = mods)
  of 'D': keyEvent(KeyCode.Left, modifiers = mods)
  of 'H': keyEvent(KeyCode.Home, modifiers = mods)
  of 'F': keyEvent(KeyCode.End, modifiers = mods)
  of 'Z': keyEvent(KeyCode.BackTab, modifiers = mods+{KeyModifier.Shift})
  of 'P', 'Q', 'R', 'S': keyEvent(KeyCode.Function, modifiers = mods, functionKey = ord(final)-ord('P')+1)
  else: unsupportedEvent("")

# CSI <n> ~ keys. The function-key offsets are not contiguous: upstream skips the codes that
# terminals never assigned, so each range subtracts a different base.

func tildeKey(code: int, mods: KeyModifiers = {}): Event =
  case code
  of 1, 7: keyEvent(KeyCode.Home, modifiers = mods)
  of 2: keyEvent(KeyCode.Insert, modifiers = mods)
  of 3: keyEvent(KeyCode.Delete, modifiers = mods)
  of 4, 8: keyEvent(KeyCode.End, modifiers = mods)
  of 5: keyEvent(KeyCode.PageUp, modifiers = mods)
  of 6: keyEvent(KeyCode.PageDown, modifiers = mods)
  of 11..15: keyEvent(KeyCode.Function, modifiers = mods, functionKey = code-10)
  of 17..21: keyEvent(KeyCode.Function, modifiers = mods, functionKey = code-11)
  of 23..24: keyEvent(KeyCode.Function, modifiers = mods, functionKey = code-12)
  of 25, 26: keyEvent(KeyCode.Function, modifiers = mods, functionKey = code-12)
  of 28, 29: keyEvent(KeyCode.Function, modifiers = mods, functionKey = code-13)
  of 31..34: keyEvent(KeyCode.Function, modifiers = mods, functionKey = code-14)
  else: unsupportedEvent("")

func validCodepoint(code: int): bool = code in 0..0x10FFFF and code notin 0xD800..0xDFFF

func codepointUtf8(code: int): string =
  if not validCodepoint(code): return "�"
  if code < 0x80: return $char(code)
  if code < 0x800: return $char(0xC0 or code shr 6) & $char(0x80 or code and 0x3F)
  if code < 0x10000: return $char(0xE0 or code shr 12) & $char(0x80 or code shr 6 and 0x3F) & $char(0x80 or code and 0x3F)
  $char(0xF0 or code shr 18) & $char(0x80 or code shr 12 and 0x3F) & $char(0x80 or code shr 6 and 0x3F) & $char(0x80 or code and 0x3F)

# Kitty keyboard protocol: 57344..63743 are its private-use functional keys. Keypad keys decode
# as the key they stand for. Lock, media and modifier keys have no `KeyCode`, so they come back
# Unsupported instead of as private-use text.

func enhancedKey(code: int, mods: KeyModifiers, kind: KeyEventKind): Event =
  const keypad = [".", "/", "*", "-", "+"]
  case code
  of 13, 57345, 57414: keyEvent(KeyCode.Enter, modifiers = mods, kind = kind)
  of 27, 57344: keyEvent(KeyCode.Escape, modifiers = mods, kind = kind)
  of 9, 57346: keyEvent(KeyCode.Tab, modifiers = mods, kind = kind)
  of 127, 57347: keyEvent(KeyCode.Backspace, modifiers = mods, kind = kind)
  of 57348, 57425: keyEvent(KeyCode.Insert, modifiers = mods, kind = kind)
  of 57349, 57426: keyEvent(KeyCode.Delete, modifiers = mods, kind = kind)
  of 57350, 57417: keyEvent(KeyCode.Left, modifiers = mods, kind = kind)
  of 57351, 57418: keyEvent(KeyCode.Right, modifiers = mods, kind = kind)
  of 57352, 57419: keyEvent(KeyCode.Up, modifiers = mods, kind = kind)
  of 57353, 57420: keyEvent(KeyCode.Down, modifiers = mods, kind = kind)
  of 57354, 57421: keyEvent(KeyCode.PageUp, modifiers = mods, kind = kind)
  of 57355, 57422: keyEvent(KeyCode.PageDown, modifiers = mods, kind = kind)
  of 57356, 57423: keyEvent(KeyCode.Home, modifiers = mods, kind = kind)
  of 57357, 57424: keyEvent(KeyCode.End, modifiers = mods, kind = kind)
  of 57364..57387: keyEvent(KeyCode.Function, modifiers = mods, kind = kind, functionKey = code-57363)
  of 57399..57408: keyEvent(KeyCode.Character, $char(ord('0')+code-57399), mods, kind)
  of 57409..57413: keyEvent(KeyCode.Character, keypad[code-57409], mods, kind)
  of 57415: keyEvent(KeyCode.Character, "=", mods, kind)
  of 57416: keyEvent(KeyCode.Character, ",", mods, kind)
  of 57358..57363, 57388..57398, 57427..63743: unsupportedEvent("")
  else:
    if validCodepoint(code): keyEvent(KeyCode.Character, codepointUtf8(code), mods, kind)
    else: unsupportedEvent("")

# xterm's modifyOtherKeys, `CSI 27 ; mods ; code ~`, sends a plain code point, so the Kitty
# private-use codes are ordinary characters here.

func otherKey(code: int, mods: KeyModifiers, kind: KeyEventKind): Event =
  if code in {8, 9, 13, 27, 127}:
    result = controlKey(code, mods); result.key.kind = kind
  elif code >= 32 and validCodepoint(code): result = keyEvent(KeyCode.Character, codepointUtf8(code), mods, kind)
  else: result = unsupportedEvent("")

# A modifier field may carry the event type as a sub-parameter, `mods:type`, when the Kitty
# keyboard protocol reports event types; 2 is a repeat and 3 a release.

func keyDetail(field: string): tuple[modifiers: KeyModifiers, kind: KeyEventKind] =
  let detail = field.split(':')
  result.modifiers = xtermModifiers(parseNumber(detail[0], 1))
  if detail.len > 1:
    case parseNumber(detail[1], 1)
    of 2: result.kind = KeyEventKind.Repeat
    of 3: result.kind = KeyEventKind.Release
    else: result.kind = KeyEventKind.Press

func withKind(event: Event, kind: KeyEventKind): Event =
  result = event
  if result.kind == EventKind.Key: result.key.kind = kind

const mouseButtons = [MouseButton.Left, MouseButton.Middle, MouseButton.Right]

# One mouse report from its flag byte and 0-based cell. Bit 5 marks motion, bit 6 the wheel and
# bit 7 an extended button; the low two bits select the button. Motion wins over a release, so
# a drag reported with the release final is still a drag. `ok` is false for a wheel release,
# which terminals do not send.

func mouseFrom(flags, x, y: int, release: bool, ok: var bool): Event =
  let base = flags and 3
  var mouse = MouseEvent(column: x, row: y, modifiers: mouseModifiers(flags))
  let button =
    if (flags and 128) != 0: some(MouseButton.Other)
    elif base < 3: some(mouseButtons[base])
    else: none(MouseButton)
  ok = true
  if (flags and 32) != 0:
    if (flags and 64) != 0 or base == 3: mouse.kind = MouseEventKind.Moved
    else: mouse.kind = MouseEventKind.Drag; mouse.button = button
  elif (flags and 64) != 0:
    ok = not release
    mouse.kind = [MouseEventKind.ScrollUp, MouseEventKind.ScrollDown, MouseEventKind.ScrollLeft,
      MouseEventKind.ScrollRight][base]
    mouse.button = button
  else:
    mouse.kind = if release: MouseEventKind.Up else: MouseEventKind.Down
    mouse.button = button
  Event(kind: EventKind.Mouse, mouse: mouse)

# An SGR report body, `flags;column;row`, with 1-based cells. Unsupported with an empty `raw`
# when it is not a report.

func parseMouse(body: string, release: bool): Event =
  let fields = body.split(';')
  if fields.len != 3: return unsupportedEvent("")
  let flags = parseNumber(fields[0], -1); let x = parseNumber(fields[1], 0)-1; let y = parseNumber(fields[2], 0)-1
  if flags < 0 or x < 0 or y < 0: return unsupportedEvent("")
  var ok: bool
  result = mouseFrom(flags, x, y, release, ok)
  if not ok: result = unsupportedEvent("")

type Decoded = tuple[event: Event, reply: bool]

# One complete CSI sequence without a private prefix. `cursor` says a cursor position request
# is outstanding. An Unsupported result with an empty `raw` means "not a key".

func decodeCsi(raw: string, kitty, cursor: bool): Decoded =
  let final = raw[^1]; let body = raw[2..^2]
  if body.len > 0 and body[0] == '<':
    if final in {'M', 'm'}: return (parseMouse(body[1..^1], final == 'm'), false)
    return (unsupportedEvent(""), false)
  if body.len == 0:
    case final
    of 'I': return (Event(kind: EventKind.FocusGained), false)
    of 'O': return (Event(kind: EventKind.FocusLost), false)
    # rxvt sends lower-case finals for Shift+arrow.
    of 'a'..'d': return (keyFromFinal(toUpperAscii(final), {KeyModifier.Shift}), false)
    of 'R':
      if kitty: return (unsupportedEvent(""), true)
      return (keyFromFinal(final), false)
    else: return (keyFromFinal(final), false)
  for c in body:
    if c notin {'0'..'9', ';', ':'}: return (unsupportedEvent(""), false)
  let fields = body.split(';')
  case final
  of 'u':
    let code = parseNumber(fields[0].split(':')[0], -1)
    let detail = if fields.len > 1: keyDetail(fields[1]) else: ({}, KeyEventKind.Press)
    if code == 0 and fields.len > 2:
      # No key code, only the text the key produced, as code points.
      var text = ""
      for part in fields[2].split(':'):
        let point = parseNumber(part, -1)
        if not validCodepoint(point): return (unsupportedEvent(""), false)
        text.add codepointUtf8(point)
      return (keyEvent(KeyCode.Character, text, detail.modifiers, detail.kind), false)
    if code < 0: return (unsupportedEvent(""), false)
    result.event = enhancedKey(code, detail.modifiers, detail.kind)
  of '~':
    if fields.len >= 3 and fields[0] == "27":
      let detail = keyDetail(fields[1])
      return (otherKey(parseNumber(fields[2], -1), detail.modifiers, detail.kind), false)
    let detail = if fields.len > 1: keyDetail(fields[^1]) else: ({}, KeyEventKind.Press)
    result.event = tildeKey(parseNumber(fields[0].split(':')[0], -1), detail.modifiers).withKind(detail.kind)
  # rxvt marks Ctrl and Ctrl+Shift on the editing keys with these finals.
  of '^': result.event = tildeKey(parseNumber(body, -1), {KeyModifier.Control})
  of '@': result.event = tildeKey(parseNumber(body, -1), {KeyModifier.Control, KeyModifier.Shift})
  of 'A', 'B', 'C', 'D', 'H', 'F', 'Z', 'P', 'Q', 'S':
    let detail = if fields.len > 1: keyDetail(fields[^1]) else: ({}, KeyEventKind.Press)
    if final in {'P', 'Q', 'S'} and (fields.len < 2 or fields[0] != "1"): return (unsupportedEvent(""), false)
    result.event = keyFromFinal(final, detail.modifiers).withKind(detail.kind)
  of 'R':
    # `CSI 1 ; mods R` is a modified F3 unless a cursor position report is expected. Modifier 1
    # is never sent with a key, so `CSI 1 ; 1 R` is always the cursor at home.
    if fields.len == 2 and fields[0] == "1" and ':' notin body and not kitty and not cursor and
        parseNumber(fields[1], 0) in 2..256:
      result.event = keyFromFinal(final, xtermModifiers(parseNumber(fields[1], 1)))
    else: return (unsupportedEvent(""), true)
  of 't': return (unsupportedEvent(""), true)
  else: result.event = unsupportedEvent("")

# The end of a DCS, APC or OSC string that starts `pending`: just past its ST (`ESC \`), or past
# a BEL for an OSC. Any other escape ends a cut-off string before it. -1 while the end has not
# arrived.

func stringEnd(s: string): int =
  for i in 2..<s.len:
    if s[i] == '\a' and s[1] == ']': return i+1
    if s[i] == '\e':
      if i+1 >= s.len: return -1
      return if s[i+1] == '\\': i+2 else: i
  -1

func ss3Key(final: char): Event =
  const keypad = "*+,-./0123456789"
  case final
  # rxvt sends lower-case finals for Ctrl+arrow.
  of 'a'..'d': keyFromFinal(toUpperAscii(final), {KeyModifier.Control})
  of 'M': keyEvent(KeyCode.Enter)
  of 'X': keyEvent(KeyCode.Character, "=")
  # Application keypad mode: `j`..`y` are the keypad's `*` to `9`.
  of 'j'..'y': keyEvent(KeyCode.Character, $keypad[ord(final)-ord('j')])
  else: keyFromFinal(final)

proc x10Mouse(parser: var InputParser, payload: string): Event =
  # X10 biases each byte by 32 and cells by a further 1; a cell byte wraps, so byte 0 is 223.
  let flags = ord(payload[0])-32
  if flags < 0: return unsupportedEvent("")
  var ok: bool
  result = mouseFrom(flags, (ord(payload[1])-33) and 255, (ord(payload[2])-33) and 255, false, ok)
  # A release does not say which button; it is the one last pressed.
  if (flags and 0x63) == 3: result.mouse.kind = MouseEventKind.Up; result.mouse.button = parser.lastButton
  elif result.mouse.kind == MouseEventKind.Down: parser.lastButton = result.mouse.button

func paramBytes(s: string, first: int): bool =
  for i in first..<s.len:
    if ord(s[i]) notin 0x20..0x3F: return false
  true

# Decodes one unit from the front of `pending`. False means the unit needs more bytes, which
# stay buffered; only `timeout` and `finish` resolve them without more input.

proc step(parser: var InputParser): bool =
  template pending: untyped = parser.pending
  template emitRaw(event: Event, bytes: string) =
    var decoded = event
    if decoded.kind == EventKind.Unsupported: decoded.raw = bytes
    parser.emit decoded
  if parser.pasteMode:
    let finish = pending.find("\e[201~")
    if finish < 0: return false
    parser.emit Event(kind: EventKind.Paste, text: pending[0..<finish])
    pending.consume(finish+6); parser.pasteMode = false
    return true
  if parser.recovering:
    # The Escape key was just reported for a lone ESC. If the rest of a mouse report follows,
    # the ESC was its first byte arriving early, so the report is still decoded.
    if pending[0] != '[': parser.recovering = false
    elif pending.len == 1: return false
    elif pending[1] == 'M':
      if pending.len < 5: return false
      emitRaw(parser.x10Mouse(pending[2..4]), pending[0..4])
      pending.consume(5); parser.recovering = false
      return true
    elif pending[1] == '<':
      var i = 2
      while i < pending.len and pending[i] in {'0'..'9', ';'}: inc i
      if i == pending.len: return false
      parser.recovering = false
      if pending[i] in {'M', 'm'}:
        emitRaw(parseMouse(pending[2..<i], pending[i] == 'm'), pending[0..i]); pending.consume(i+1)
      else: parser.emit unsupportedEvent(pending[0..<i]); pending.consume(i)
      return true
    else: parser.recovering = false
  let first = ord(pending[0])
  if first != 27:
    if first < 32 or first == 127: parser.emit controlKey(first); pending.consume(1)
    else:
      let length = utf8Length(first)
      if length == 0: parser.emit eightBitKey(first); pending.consume(1)
      elif pending.len < length:
        # A lead byte followed by something that cannot continue it never completes.
        for i in 1..<pending.len:
          if (ord(pending[i]) and 0xC0) != 0x80:
            parser.emit eightBitKey(first); pending.consume(1)
            return true
        return false
      elif not validUtf8At(pending, length): parser.emit eightBitKey(first); pending.consume(1)
      else: parser.emit keyEvent(KeyCode.Character, pending[0..<length]); pending.consume(length)
    return true
  if pending.len == 1: return false
  if pending.startsWith("\e[200~"):
    pending.consume(6); parser.pasteMode = true
    return true
  let second = pending[1]
  if second == '\e':
    # ESC before a key sequence is Alt with that key. Before anything else it is the Escape key.
    if pending.len == 2: return false
    if pending[2] in {'[', 'O'}:
      var probe = InputParser(pending: pending[1..^1], kittyKeyboard: parser.kittyKeyboard,
        cursorReports: parser.cursorReports, pixelReports: parser.pixelReports)
      if not probe.step(): return false
      if probe.queued.len == 1 and probe.queued[0].kind == EventKind.Key:
        var event = probe.queued[0]
        event.key.modifiers.incl KeyModifier.Alt
        parser.emit event
        pending.consume(pending.len-probe.pending.len)
        return true
    parser.emit keyEvent(KeyCode.Escape); pending.consume(1)
    return true
  if parser.awaitingReplies and second in {'P', '_', ']'}:
    let finish = stringEnd(pending)
    if finish < 0: return false
    parser.addReply(pending[0..<finish]); pending.consume(finish)
    return true
  if pending.startsWith("\e[M"):
    for i in 3..<min(pending.len, 6):
      if pending[i] == '\e':
        parser.emit unsupportedEvent(pending[0..<i]); pending.consume(i); parser.deferred = 0
        return true
    if pending.len < 6: return false
    emitRaw(parser.x10Mouse(pending[3..5]), pending[0..5])
    pending.consume(6); parser.deferred = 0
    return true
  if second == '[':
    if pending.len > 2 and pending[2] == '[':
      # The Linux console sends `ESC [ [ A`..`E` for F1..F5 and doubles the bracket elsewhere.
      if pending.len < 4: return false
      if pending[3] in {'A'..'E'}:
        parser.emit keyEvent(KeyCode.Function, functionKey = ord(pending[3])-ord('A')+1); pending.consume(4)
      else: pending.delete(2..2)
      return true
    var finish = -1
    # A CSI sequence is parameter and intermediate bytes, then one final byte, 0x40..0x7E.
    for i in 2..<pending.len:
      let c = pending[i]
      if ord(c) in 0x40..0x7E: finish = i; break
      if c == '$' and i > 2 and allCharsInSet(pending[2..<i], {'0'..'9'}):
        # rxvt ends Shift with an editing key in `$`, which is not a final byte.
        let event = tildeKey(parseNumber(pending[2..<i], -1), {KeyModifier.Shift})
        if event.kind == EventKind.Key:
          parser.emit event; pending.consume(i+1); parser.deferred = 0
          return true
      if ord(c) notin 0x20..0x3F:
        # Another escape or a control byte cuts the sequence short.
        parser.emit unsupportedEvent(pending[0..<i]); pending.consume(i); parser.deferred = 0
        return true
    if finish < 0: return false
    let raw = pending[0..finish]; let final = raw[^1]
    let private = raw.len > 3 and raw[2] in {'?', '>', '='}
    if parser.deferred > 0:
      # This sequence waited through a timeout. It is kept only if its end shows it is what the
      # wait was for; otherwise the part that waited is given up and the rest is typed text.
      let waited = parser.deferred
      parser.deferred = 0
      let expected = private or raw[2] == '<' or
        (parser.kittyKeyboard and (final == 'u' or ':' in raw)) or
        (parser.cursorReports > 0 and final == 'R') or (parser.pixelReports > 0 and final == 't')
      if not expected:
        parser.emit unsupportedEvent(pending[0..<waited]); pending.consume(waited)
        return true
    pending.consume(finish+1)
    if private: parser.addReply(raw)
    else:
      let decoded = decodeCsi(raw, parser.kittyKeyboard, parser.cursorReports > 0 or parser.queryCursorPending)
      if decoded.reply:
        if final == 'R':
          if parser.queryCursorPending: parser.queryCursorPending = false
          elif parser.cursorReports > 0: dec parser.cursorReports
        if final == 't' and parser.pixelReports > 0: dec parser.pixelReports
        parser.addReply(raw)
      else: emitRaw(decoded.event, raw)
    return true
  if second == 'O':
    if pending.len < 3: return false
    if pending[2] == '\e': parser.emit unsupportedEvent(pending[0..<2]); pending.consume(2)
    else: emitRaw(ss3Key(pending[2]), pending[0..<3]); pending.consume(3)
    return true
  # ESC before a control is Alt with the key that control stands for.
  if ord(second) < 32 or ord(second) == 127:
    parser.emit controlKey(ord(second), {KeyModifier.Alt}); pending.consume(2)
    return true
  # ESC followed by a printable character is Alt+that character; anything else is a bare Escape.
  let length = utf8Length(ord(second))
  if length == 0: parser.emit keyEvent(KeyCode.Escape); pending.consume(1)
  elif pending.len < 1+length: return false
  elif validUtf8At(pending[1..^1], length):
    parser.emit keyEvent(KeyCode.Character, pending[1..length], {KeyModifier.Alt}); pending.consume(length+1)
  else: parser.emit keyEvent(KeyCode.Escape); pending.consume(1)
  true

proc parsePending(parser: var InputParser) =
  while parser.pending.len > 0 and parser.step(): discard

const feedChunk = 1024

proc feed*(parser: var InputParser, data: string) =
  ## Adds bytes and decodes every unit that is complete. Bytes of an unfinished sequence stay
  ## pending for the next call.
  # Decoding takes units off the front of `pending`, which copies the rest, so a large block
  # goes in by pieces to keep that copy small.
  var start = 0
  while true:
    # A paste is found by one search for its end, so its bytes go in whole.
    let stop = if parser.pasteMode: data.len else: min(data.len, start+feedChunk)
    parser.pending.add(data[start..<stop])
    parser.parsePending()
    start = stop
    if start >= data.len: break

func awaitingReplies*(parser: InputParser): bool = parser.awaitingReplies

proc awaitReplies*(parser: var InputParser, waiting: bool) =
  ## While waiting, DCS, APC and OSC strings are framed as replies. Turning it off decodes any
  ## unfinished string as the keys its bytes spell.
  parser.awaitingReplies = waiting
  if not waiting:
    parser.queryCursorPending = false
    parser.parsePending()

proc queryCursor*(parser: var InputParser, pending: bool) =
  ## Expect CPR only for the duration of the current query.
  parser.queryCursorPending = pending

proc feed*(parser: var InputParser, data: openArray[byte]) =
  var text = newString(data.len); for i, b in data: text[i] = char(b)
  parser.feed(text)

proc expectCursorReport*(parser: var InputParser) =
  ## Call after writing a cursor position request (`CSI 6 n`). Until the report arrives,
  ## `CSI 1 ; n R` is read as that report and not as a modified F3.
  inc parser.cursorReports

proc expectPixelReport*(parser: var InputParser) =
  ## Call after writing a window size request (`CSI 14 t`), so a report cut by a pause is kept.
  inc parser.pixelReports

func awaitsEscape*(parser: InputParser): bool =
  ## True when the buffered bytes are an `ESC` that may be the Escape key, alone or after
  ## another `ESC`, or the start of a mouse report after one. These resolve on the short
  ## escape timeout; other buffered bytes wait for the longer reply timeout.
  parser.pending == "\e" or parser.pending == "\e\e" or (parser.recovering and parser.pending.len > 0)

proc timeout*(parser: var InputParser) =
  ## Resolves buffered bytes that have waited too long for the rest of their sequence.
  ##
  ## - A lone `ESC` is the Escape key, and `ESC ESC` is Alt+Escape.
  ## - `ESC [`, `ESC O` and a string introducer with nothing after it are Alt with that key.
  ## - A cut-off sequence becomes one Unsupported event carrying its bytes.
  ## - An SGR mouse report, and a parameter-only CSI while the Kitty keyboard protocol is on or
  ##   a report is expected, get one more timeout to complete.
  ## - An incomplete UTF-8 character and an unfinished paste keep waiting.
  if parser.pasteMode: return
  if parser.recovering:
    parser.recovering = false
    parser.parsePending()
  if parser.pending.len == 0 or parser.pending[0] != '\e': return
  template pending: untyped = parser.pending
  if pending.len == 1:
    parser.emit keyEvent(KeyCode.Escape); pending.setLen(0); parser.recovering = true
    return
  case pending[1]
  of '\e':
    if pending.len == 2: parser.emit keyEvent(KeyCode.Escape, modifiers = {KeyModifier.Alt}); pending.setLen(0)
    else:
      parser.emit keyEvent(KeyCode.Escape); pending.consume(1)
      parser.timeout()
  of '[':
    let mouse = pending.startsWith("\e[M") or
      (pending.startsWith("\e[<") and allCharsInSet(pending[3..^1], {'0'..'9', ';'}))
    let expected = (parser.kittyKeyboard or parser.cursorReports > 0 or parser.pixelReports > 0) and
      pending.len > 2 and paramBytes(pending, 2)
    if parser.deferred == 0 and (mouse or expected): parser.deferred = pending.len
    else:
      parser.deferred = 0
      if pending.len == 2: parser.emit keyEvent(KeyCode.Character, "[", {KeyModifier.Alt})
      else: parser.emit unsupportedEvent(pending)
      pending.setLen(0)
  of 'O', 'P', '_', ']':
    if pending.len == 2: parser.emit keyEvent(KeyCode.Character, $pending[1], {KeyModifier.Alt})
    else: parser.emit unsupportedEvent(pending)
    pending.setLen(0)
  else: discard

proc finishEscape*(parser: var InputParser) =
  ## Resolves a lone ESC as the Escape key. `timeout` does this and more.
  if parser.pending == "\e": parser.timeout()

proc finish*(parser: var InputParser) =
  ## Resolve buffered bytes when their source has reached EOF.
  if parser.pasteMode:
    parser.emit unsupportedEvent("\e[200~" & parser.pending)
    parser.pending.setLen(0); parser.pasteMode = false
    return
  parser.timeout(); parser.timeout()
  if parser.pending.len > 0:
    if parser.pending[0] == '\e': parser.emit unsupportedEvent(parser.pending)
    else: parser.emit keyEvent(KeyCode.Character, "�")
    parser.pending.setLen(0)
