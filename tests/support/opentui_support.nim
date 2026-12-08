## Renders Canopy input events the way OpenTUI's parser conformance vectors write them, so
## tests/fixtures/opentui/stdin_parser.json can be compared row by row.
import std/[json, options, strutils]

import canopy/runtime/terminal/parser

func unhex*(text: string): string =
  for i in countup(0, text.len-2, 2): result.add char(parseHexInt(text[i..i+1]))

# JSON.stringify's escapes: short forms for \b \t \n \f \r, \u00xx for the other C0 controls.
func quoted(text: string): string =
  result = "\""
  for c in text:
    case c
    of '"': result.add "\\\""
    of '\\': result.add "\\\\"
    of '\b': result.add "\\b"
    of '\t': result.add "\\t"
    of '\n': result.add "\\n"
    of '\f': result.add "\\f"
    of '\r': result.add "\\r"
    elif c < ' ': result.add "\\u00" & toHex(ord(c), 2).toLowerAscii
    else: result.add c
  result.add '"'

# A reply's bytes read as latin1: one code point per byte.
func latin1(raw: string): string =
  for c in raw:
    if ord(c) < 0x80: result.add c
    else: result.add char(0xC0 or ord(c) shr 6); result.add char(0x80 or ord(c) and 0x3F)

func response*(raw: string): string = "response(" & quoted(latin1(raw)) & ")"

func keyName(key: KeyEvent): string =
  case key.code
  of KeyCode.Character:
    # OpenTUI names a typed capital by its lower-case key with Shift; after Alt it keeps the case.
    if key.text == " ": "space"
    elif key.text.len == 1 and key.text[0] in {'A'..'Z'} and KeyModifier.Alt notin key.modifiers: key.text.toLowerAscii
    else: key.text
  of KeyCode.Enter: "return"
  of KeyCode.BackTab: "tab"
  of KeyCode.Function: "f" & $key.functionKey
  else: ($key.code).toLowerAscii

func describe*(event: Event): string =
  ## One OpenTUI event string; empty for events OpenTUI has no form for.
  case event.kind
  of EventKind.Key:
    result = "key(" & quoted(keyName(event.key))
    var mods = event.key.modifiers
    if event.key.code == KeyCode.BackTab: mods.incl KeyModifier.Shift
    if event.key.code == KeyCode.Character and event.key.text.len == 1 and event.key.text[0] in {'A'..'Z'}:
      mods.incl KeyModifier.Shift
    if KeyModifier.Control in mods: result.add " ctrl"
    if KeyModifier.Alt in mods or KeyModifier.Meta in mods: result.add " meta"
    if KeyModifier.Shift in mods: result.add " shift"
    if KeyModifier.Super in mods: result.add " super"
    if KeyModifier.Hyper in mods: result.add " hyper"
    if KeyModifier.CapsLock in mods: result.add " capslock"
    if KeyModifier.NumLock in mods: result.add " numlock"
    if event.key.kind == KeyEventKind.Release: result.add " release"
    if event.key.kind == KeyEventKind.Repeat: result.add " repeat"
    result.add ")"
  of EventKind.Mouse:
    let m = event.mouse
    let kind = case m.kind
      of MouseEventKind.Down: "down"
      of MouseEventKind.Up: "up"
      of MouseEventKind.Drag: "drag"
      of MouseEventKind.Moved: "move"
      else: "scroll"
    let button = case m.kind
      of MouseEventKind.ScrollUp: 0
      of MouseEventKind.ScrollDown: 1
      of MouseEventKind.ScrollLeft: 2
      of MouseEventKind.ScrollRight: 0 # OpenTUI has no wheel-right and reports button 0
      else:
        if m.button.isNone: 0
        else: (case m.button.get
          of MouseButton.Left: 0
          of MouseButton.Middle: 1
          of MouseButton.Right: 2
          of MouseButton.Other: 0)
    result = "mouse(" & kind & " " & $m.column & "," & $m.row & " b" & $button
    if KeyModifier.Shift in m.modifiers: result.add " shift"
    if KeyModifier.Alt in m.modifiers: result.add " meta"
    if KeyModifier.Control in m.modifiers: result.add " ctrl"
    result.add ")"
  of EventKind.Paste: result = "paste(" & quoted(event.text) & ")"
  of EventKind.FocusGained: result = response("\e[I")
  of EventKind.FocusLost: result = response("\e[O")
  of EventKind.Unsupported: result = response(event.raw)
  else: discard

proc collect(parser: var InputParser, into: var seq[string]) =
  for item in parser.takeAll():
    into.add(if item.isReply: response(item.reply) else: describe(item.event))

proc run*(row: JsonNode, bytewise: bool): seq[string] =
  ## Feeds a row's steps, each whole or one byte at a time; a null step and the end of the row
  ## let the escape timeout pass.
  var parser = initInputParser()
  parser.awaitReplies(true)
  let input = row["input"]
  if input["kitty"].getBool: parser.kittyKeyboard = true
  for pending in input["pending"]:
    if pending.getStr == "cpr": parser.expectCursorReport()
    else: parser.expectPixelReport()
  for step in input["steps"]:
    if step.kind == JNull: parser.timeout()
    elif bytewise:
      for c in unhex(step.getStr): parser.feed($c); parser.collect(result)
    else: parser.feed(unhex(step.getStr))
    parser.collect(result)
  parser.timeout()
  parser.collect(result)
