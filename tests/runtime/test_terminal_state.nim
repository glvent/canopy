## TerminalState: what each terminal reply records, the change flags, and the query bytes. The
## theme rule runs against OpenTUI's theme-mode vectors (tools/opentui/README.md).
import std/[json, options, os, strutils, unittest]

import canopy/core/styling/colors
import canopy/runtime/terminal/state
import ../support/[opentui_support, paths]

suite "TerminalState":
  test "the background reply decides the theme as OpenTUI does":
    let oracle = parseFile(FixturesDir/"opentui"/"theme_mode.json")
    check oracle["schemaVersion"].getInt == 1
    check oracle["cases"].len == 11
    for row in oracle["cases"]:
      var state = initTerminalState()
      discard state.apply(unhex(row["input"]["reply"].getStr))
      let expected = if row["expected"]["mode"].getStr == "light": ThemeMode.Light else: ThemeMode.Dark
      checkpoint row["name"].getStr
      check state.themeMode == some(expected)
      check TerminalChange.Theme in state.changed

  test "the theme threshold is OpenTUI's weighted sum":
    check themeModeOf([128'u8, 128, 128]) == ThemeMode.Dark
    check themeModeOf([129'u8, 129, 129]) == ThemeMode.Light
    check themeModeOf([0'u8, 255, 0]) == ThemeMode.Light
    check themeModeOf([255'u8, 0, 255]) == ThemeMode.Dark

  test "reply colors parse in the three forms terminals send":
    check parseReplyColor("rgb:ffff/8080/0000") == some([255'u8, 128, 0])
    check parseReplyColor("rgb:f/8/0") == some([255'u8, 136, 0])
    check parseReplyColor("rgba:1e1e/1e1e/1e1e/ffff") == some([30'u8, 30, 30])
    check parseReplyColor("#1e1e1e") == some([30'u8, 30, 30])
    check parseReplyColor("rgb:ffff/8080").isNone
    check parseReplyColor("rgb:xx/00/00").isNone
    check parseReplyColor("").isNone

  test "foreground, background and palette replies fill the palette":
    var state = initTerminalState()
    check not state.apply("\e]10;rgb:c0c0/c0c0/c0c0\a")
    check state.foregroundKnown and not state.backgroundKnown
    check state.palette.fg == [192'u8, 192, 192]
    check state.changed == {TerminalChange.Palette}
    check state.themeMode.isNone
    state.changed = {}
    discard state.apply("\e]4;1;rgb:ff/00/00;12;#0000ff\e\\")
    check state.ansiKnown == {range[0..15](1), 12}
    check state.palette.ansi[1] == [255'u8, 0, 0]
    check state.palette.ansi[12] == [0'u8, 0, 255]
    check state.changed == {TerminalChange.Palette}
    # An index past the named colors and a color that does not parse change nothing.
    state.changed = {}
    discard state.apply("\e]4;200;rgb:ff/00/00\a")
    discard state.apply("\e]4;2;?\a")
    check state.changed == {}
    check state.ansiKnown == {range[0..15](1), 12}

  test "an unchanged background sets no theme flag":
    var state = initTerminalState()
    discard state.apply("\e]11;#000000\a")
    state.changed = {}
    discard state.apply("\e]11;#101010\a")
    check state.changed == {TerminalChange.Palette, TerminalChange.Capabilities}
    check state.capabilities.background == some(rgbColor([16'u8, 16, 16]))

  test "a theme report wins over the background color from then on":
    var state = initTerminalState()
    discard state.apply("\e]11;#000000\a")
    state.changed = {}
    check not state.apply("\e[?997;2n")
    check state.themeMode == some(ThemeMode.Light)
    check state.changed == {TerminalChange.Theme}
    state.changed = {}
    discard state.apply("\e]11;#000000\a")
    check state.themeMode == some(ThemeMode.Light)
    check TerminalChange.Theme notin state.changed
    discard state.apply("\e[?997;1n")
    check state.themeMode == some(ThemeMode.Dark)

  test "a clipboard reply is decoded, and a broken one is ignored":
    var state = initTerminalState()
    discard state.apply("\e]52;c;aGVsbG8gd29ybGQ=\a")
    check state.clipboard == some("hello world")
    check state.changed == {TerminalChange.Clipboard}
    state.changed = {}
    discard state.apply("\e]52;c;!!!\a")
    check state.clipboard == some("hello world")
    check state.changed == {}

  test "capability replies go to the capabilities, and DA1 ends the query":
    var state = initTerminalState()
    check not state.apply("\e[?2026;2$y")
    check state.changed == {TerminalChange.Capabilities}
    state.changed = {}
    check state.apply("\e[?62;4c")
    check not state.apply("\e]999;what\a")
    check not state.apply("\e[?1$y")

  test "the query bytes ask for what was named and end with DA1":
    check stateQuerySequence({}) == ""
    check stateQuerySequence({TerminalQuery.Background}) == "\e]11;?\e\\\e[c"
    check stateQuerySequence({TerminalQuery.Foreground, TerminalQuery.Theme}) ==
      "\e]10;?\e\\\e[?996n\e[c"
    let all = stateQuerySequence(AllTerminalQueries)
    check all.endsWith("\e[c")
    check all.count("\e[c") == 1
    check all.count("\e]11;?") == 1
    for i in 0..15: check all.contains("\e]4;" & $i & ";?\e\\")
    check clipboardSequence("hi") == "\e]52;c;aGk=\e\\"
