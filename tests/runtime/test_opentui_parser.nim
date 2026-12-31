## The input parser against OpenTUI's stdin parser conformance vectors (tools/opentui/README.md).
##
## Every row runs twice: with each step fed whole, and with each step fed one byte at a time.
import std/[json, os, sets, unittest]

import ../support/[opentui_support, paths]

type Difference {.pure.} = enum
  Linefeed ## Canopy reads ^J as Enter; OpenTUI names it linefeed.
  AltCapital ## ESC then a capital is Alt+Shift+letter. OpenTUI reads ESC F and ESC B as word motion, and a paused ESC O as a cut-off SS3.
  NoKeyCode ## KeyCode has no lock, media, modifier or Clear key, so these are Unsupported events.
  Keypad ## A Kitty keypad key decodes as the key it stands for; KeyCode has no keypad variants.
  Menu ## CSI 29 ~ is F16, its VT220 meaning.
  Button ## MouseButton has no numbered extra buttons; they are MouseButton.Other.

# Rows where Canopy decodes differently on purpose. A row that starts passing must leave this
# list, so the test fails for a listed row that matches the oracle.
const known = [
  ("presses: ^J | pause", Difference.Linefeed),
  ("text, controls, Alt: ^J", Difference.Linefeed),
  ("text, controls, Alt: ESC ^J", Difference.Linefeed),
  ("text, controls, Alt: ESC F", Difference.AltCapital),
  ("text, controls, Alt: ESC B", Difference.AltCapital),
  ("replies and partial units: ESC O | pause | a", Difference.AltCapital),
  ("Kitty keys: ESC [57358u", Difference.NoKeyCode),
  ("Kitty keys: ESC [57359u", Difference.NoKeyCode),
  ("Kitty keys: ESC [57360u", Difference.NoKeyCode),
  ("Kitty keys: ESC [57428u", Difference.NoKeyCode),
  ("Kitty keys: ESC [57439u", Difference.NoKeyCode),
  ("Kitty keys: ESC [57441u", Difference.NoKeyCode),
  ("Kitty keys: ESC [57448u", Difference.NoKeyCode),
  ("Kitty aliases: ESC [E", Difference.NoKeyCode),
  ("Kitty aliases: ESC [57427~", Difference.NoKeyCode),
  ("Kitty aliases: ESC [1;1:1E", Difference.NoKeyCode),
  ("Kitty aliases: ESC [57427;1:1~", Difference.NoKeyCode),
  ("legacy keys: ESC OE", Difference.NoKeyCode),
  ("Kitty keys: ESC [57399u", Difference.Keypad),
  ("Kitty keys: ESC [57400u", Difference.Keypad),
  ("Kitty keys: ESC [57401u", Difference.Keypad),
  ("Kitty keys: ESC [57402u", Difference.Keypad),
  ("Kitty keys: ESC [57403u", Difference.Keypad),
  ("Kitty keys: ESC [57404u", Difference.Keypad),
  ("Kitty keys: ESC [57405u", Difference.Keypad),
  ("Kitty keys: ESC [57406u", Difference.Keypad),
  ("Kitty keys: ESC [57407u", Difference.Keypad),
  ("Kitty keys: ESC [57408u", Difference.Keypad),
  ("Kitty keys: ESC [57409u", Difference.Keypad),
  ("Kitty keys: ESC [57410u", Difference.Keypad),
  ("Kitty keys: ESC [57411u", Difference.Keypad),
  ("Kitty keys: ESC [57412u", Difference.Keypad),
  ("Kitty keys: ESC [57413u", Difference.Keypad),
  ("Kitty keys: ESC [57415u", Difference.Keypad),
  ("Kitty keys: ESC [57416u", Difference.Keypad),
  ("Kitty keys: ESC [57414u", Difference.Keypad),
  ("Kitty keys: ESC [57400;5u", Difference.Keypad),
  ("Kitty keys: ESC [57417u", Difference.Keypad),
  ("Kitty keys: ESC [57419;5u", Difference.Keypad),
  ("Kitty aliases: ESC [29~", Difference.Menu),
  ("Kitty aliases: ESC [29;1:1~", Difference.Menu),
  ("mouse: ESC [<129;1;1M", Difference.Button),
]

suite "OpenTUI stdin parser conformance":
  let fixture = parseFile(FixturesDir / "opentui" / "stdin_parser.json")

  test "the fixture is the pinned schema":
    check fixture["schemaVersion"].getInt == 1
    check fixture["cases"].len == 663

  test "every row decodes as OpenTUI does, apart from the known differences":
    var listed: HashSet[string]
    for (name, _) in known: listed.incl name
    var failures, stale: seq[string]
    for row in fixture["cases"]:
      var expected: seq[string]
      for event in row["expected"]["events"]: expected.add event.getStr
      let name = row["name"].getStr
      let whole = run(row, false); let bytewise = run(row, true)
      let matches = whole == expected and bytewise == expected
      if name in listed:
        if matches: stale.add name
      elif not matches:
        failures.add name & "\n  want " & $expected & "\n  got  " & $whole & "\n  byte " & $bytewise
    for failure in failures: checkpoint failure
    check failures.len == 0
    check stale.len == 0
    check listed.len == known.len
