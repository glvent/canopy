## Pills and key hints (Canopy extension).
import std/[options, unittest]

import canopy

proc contents(spans: seq[Span]): seq[string] =
  for span in spans: result.add span.content

suite "pills":
  test "square caps are filled spaces and round caps take the fill as foreground":
    let style = initStyle().withFg(ColorKind.Black).withBg(ColorKind.Blue)
    let square = pill("go", style)
    check square.contents == @[" ", "go", " "]
    check square[0].style == initStyle().withBg(ColorKind.Blue)
    check square[1].style == style
    let round = pill("go", style, RoundCaps)
    check round.contents == @["", "go", ""]
    check round[0].style.fg == some(color(ColorKind.Blue))
    check round[2].style.bg == some(color(ColorKind.Reset))
    check initLine(round).width == initLine(square).width

  test "a pill without a background keeps its width with plain spaces":
    let spans = pill("x", initStyle().bold(), RoundCaps)
    check spans.contents == @[" ", "x", " "] and spans[0].style == initStyle()

  test "caps can be custom glyphs, one end at a time":
    let caps = PillCaps(left: "▐")
    let spans = pill("x", initStyle().withBg(ColorKind.Red), caps)
    check spans.contents == @["▐", "x", " "]
    check caps.leftCap(color(ColorKind.Red)).style.fg == some(color(ColorKind.Red))
    check caps.rightCap(color(ColorKind.Red)).style == initStyle().withBg(ColorKind.Red)

  test "key hints alternate key pills and actions":
    let key = initStyle().withBg(ColorKind.DarkGray)
    let text = initStyle().withFg(ColorKind.Gray)
    let spans = keyHints([("enter", "send"), ("", "idle"), ("q", "")], key, text)
    check spans.contents == @[" ", "enter", " ", " send", "  ", "idle", "  ", " ", "q", " "]
    check spans[3].style == text and spans[4].style == text and spans[1].style == key
    check keyHints([("a", "b")], key, text, separator = " · ").len == 4
    check keyHints(newSeq[KeyHint](), key, text).len == 0
