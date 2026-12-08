## ScriptedInput: virtual clock, scheduling, helpers, end of script and stall detection; the
## buffer text helpers and the mouse and paste event constructors.
import std/[unittest, options, times, monotimes]

import canopy
import canopy/runtime/terminal/events
import canopy/runtime/terminal/scripted

proc ms(s: ScriptedInput, start: MonoTime): int64 = (s.inputClock - start).inMilliseconds

suite "ScriptedInput":
  test "a due event returns at once and moves the clock to its time":
    let start = getMonoTime()
    var s = initScriptedInput(start)
    s.press(KeyCode.Enter, afterMs = 30)
    check s.pending == 1
    let event = s.poll(-1)
    check event.isSome and event.get.key.code == KeyCode.Enter
    check s.ms(start) == 30
    check s.pending == 0

  test "a timeout before the next event moves the clock by the timeout":
    let start = getMonoTime()
    var s = initScriptedInput(start)
    s.press(KeyCode.Tab, afterMs = 100)
    check s.poll(40).isNone
    check s.ms(start) == 40
    check s.poll(40).isNone
    check s.ms(start) == 80
    check s.poll(40).get.key.code == KeyCode.Tab
    check s.ms(start) == 100
    check s.timeouts == @[40, 40, 40]

  test "each delay counts from the event pushed before it":
    let start = getMonoTime()
    var s = initScriptedInput(start)
    s.press(KeyCode.Up, afterMs = 10)
    s.press(KeyCode.Down, afterMs = 10)
    discard s.poll(-1)
    discard s.poll(-1)
    check s.ms(start) == 20

  test "typeText presses one key per grapheme":
    var s = initScriptedInput()
    s.typeText("a👩‍🔬b")
    var texts: seq[string]
    while s.pending > 0: texts.add s.poll(0).get.key.text
    check texts == @["a", "👩‍🔬", "b"]

  test "click presses and releases the button at a cell":
    var s = initScriptedInput()
    s.click(3, 4, MouseButton.Right)
    let down = s.poll(0).get
    let up = s.poll(0).get
    check down.mouse.kind == MouseEventKind.Down and up.mouse.kind == MouseEventKind.Up
    check down.clickPosition(MouseButton.Right) == some(initPosition(3, 4))
    check up.mouse.button == some(MouseButton.Right)

  test "wait schedules a Wake":
    let start = getMonoTime()
    var s = initScriptedInput(start)
    s.wait(500)
    check s.poll(-1).get.kind == EventKind.Wake
    check s.ms(start) == 500

  test "the poll after the last event sets eof":
    var s = initScriptedInput()
    s.press(KeyCode.Enter)
    discard s.poll(0)
    check not s.eof
    check s.poll(0).isNone
    check s.eof

  test "zero-timeout polls that never progress raise":
    var s = initScriptedInput()
    s.press(KeyCode.Enter, afterMs = 10)
    for _ in 1..999: check s.poll(0).isNone
    expect ValueError: discard s.poll(0)

  test "an empty script with no time limit sets eof at once":
    var s = initScriptedInput()
    check s.poll(-1).isNone
    check s.eof

  test "an event due exactly at the timeout is returned":
    let start = getMonoTime()
    var s = initScriptedInput(start)
    s.press(KeyCode.Enter, afterMs = 50)
    check s.poll(50).isSome
    check s.ms(start) == 50

  test "a poll that moves the clock resets the stall count":
    var s = initScriptedInput()
    s.press(KeyCode.Enter, afterMs = 1_000_000)
    for _ in 1..3:
      for _ in 1..999: check s.poll(0).isNone
      check s.poll(1).isNone

  test "pushing after the end clears eof":
    var s = initScriptedInput()
    check s.poll(0).isNone and s.eof
    s.press(KeyCode.Enter)
    check not s.eof
    check s.poll(0).isSome

  test "huge timeouts and delays saturate instead of overflowing":
    var s = initScriptedInput()
    s.press(KeyCode.Enter, afterMs = high(int))
    check s.poll(high(int)).isSome
    check s.inputClock == MonoTime.high
    var t = initScriptedInput()
    t.press(KeyCode.Enter, afterMs = 10)
    check t.poll(high(int)).isSome

  test "typeText presses Enter for line breaks and Tab for tabs":
    var s = initScriptedInput()
    s.typeText("a\r\nb\nc\td")
    var codes: seq[KeyCode]
    while s.pending > 0: codes.add s.poll(0).get.key.code
    check codes == @[KeyCode.Character, KeyCode.Enter, KeyCode.Character, KeyCode.Enter,
      KeyCode.Character, KeyCode.Tab, KeyCode.Character]

  test "negative delays are rejected":
    var s = initScriptedInput()
    expect ValueError: s.press(KeyCode.Enter, afterMs = -1)

suite "event constructors":
  test "mouseEvent keeps the button only for presses, releases and drags":
    check mouseEvent(MouseEventKind.Down, 1, 2).mouse.button == some(MouseButton.Left)
    check mouseEvent(MouseEventKind.Drag, 1, 2, MouseButton.Middle).mouse.button ==
      some(MouseButton.Middle)
    check mouseEvent(MouseEventKind.Moved, 1, 2).mouse.button.isNone
    check mouseEvent(MouseEventKind.ScrollDown, 1, 2).wheel(initRect(0, 0, 5, 5)) == 1
    let shifted = mouseEvent(MouseEventKind.Up, 1, 2, modifiers = {KeyModifier.Shift})
    check shifted.mouse.modifiers == {KeyModifier.Shift}

  test "pasteEvent carries the text":
    let event = pasteEvent("a\nb")
    check event.kind == EventKind.Paste and event.text == "a\nb"

  test "drag presses, moves through every cell on the line and releases":
    let start = getMonoTime()
    var s = initScriptedInput(start)
    s.drag(1, 1, 5, 3, afterMs = 10, stepMs = 5)
    var path: seq[(MouseEventKind, int, int)]
    while s.pending > 0:
      let event = s.poll(-1).get
      check event.mouse.button == some(MouseButton.Left)
      path.add (event.mouse.kind, event.mouse.column, event.mouse.row)
    check path == @[(MouseEventKind.Down, 1, 1), (MouseEventKind.Drag, 2, 2),
      (MouseEventKind.Drag, 3, 2), (MouseEventKind.Drag, 4, 3), (MouseEventKind.Drag, 5, 3),
      (MouseEventKind.Up, 5, 3)]
    check s.ms(start) == 10 + 5*5

  test "a drag back visits the same cells, and a drag in place is a click":
    var s = initScriptedInput()
    s.drag(5, 3, 1, 1, MouseButton.Right)
    var cells: seq[(int, int)]
    while s.pending > 0:
      let event = s.poll(-1).get
      check event.mouse.button == some(MouseButton.Right)
      if event.mouse.kind == MouseEventKind.Drag: cells.add (event.mouse.column, event.mouse.row)
    check cells == @[(4, 2), (3, 2), (2, 1), (1, 1)]
    s.drag(2, 2, 2, 2)
    check s.pending == 2
    check s.poll(-1).get.mouse.kind == MouseEventKind.Down
    check s.poll(-1).get.mouse.kind == MouseEventKind.Up

  test "scroll pushes one wheel notch per line in the direction of the sign":
    let start = getMonoTime()
    var s = initScriptedInput(start)
    s.scroll(3, 4, 2, afterMs = 20, stepMs = 8)
    s.scroll(3, 4, -1)
    s.scroll(3, 4, 1, horizontal = true)
    s.scroll(3, 4, -1, horizontal = true)
    s.scroll(3, 4, 0)
    var kinds: seq[MouseEventKind]
    while s.pending > 0:
      let event = s.poll(-1).get
      check event.mouse.column == 3 and event.mouse.row == 4
      kinds.add event.mouse.kind
    check kinds == @[MouseEventKind.ScrollDown, MouseEventKind.ScrollDown, MouseEventKind.ScrollUp,
      MouseEventKind.ScrollRight, MouseEventKind.ScrollLeft]
    check s.ms(start) == 28

  test "report wakes the poll when the reply is due and hands the bytes over":
    let start = getMonoTime()
    var s = initScriptedInput(start)
    s.report("\e[?997;2n", afterMs = 50)
    s.report("\e]11;#000000\a", afterMs = 50)
    check s.poll(20).isNone
    check s.takeReplies().len == 0
    check s.poll(-1).get.kind == EventKind.Wake
    check s.ms(start) == 50
    check s.takeReplies() == @["\e[?997;2n"]
    check s.takeReplies().len == 0
    check s.poll(-1).get.kind == EventKind.Wake
    check s.takeReplies() == @["\e]11;#000000\a"]
    expect ValueError: s.report("")

suite "buffer text":
  test "rowText, rows and findText read wide clusters once":
    var buf = initBuffer(initRect(0, 0, 8, 2))
    buf.setString(0, 0, "界ab", initStyle())
    buf.setString(2, 1, "hi", initStyle())
    check buf.rowText(0) == "界ab    "
    check buf.rows == @["界ab    ", "  hi    "]
    check buf.findText("ab") == some(initPosition(2, 0))
    check buf.findText("hi") == some(initPosition(2, 1))
    check buf.findText("zz").isNone
    check buf.findText("").isNone

  test "findText matches whole cells only":
    var buf = initBuffer(initRect(0, 0, 6, 1))
    buf.setString(0, 0, "xe\u0301e", initStyle())
    check buf.findText("e") == some(initPosition(2, 0))
    check buf.findText("e\u0301") == some(initPosition(1, 0))
