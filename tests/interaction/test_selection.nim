import std/[json, monotimes, os, times, unittest]
import canopy
import canopy/ui/interaction/[selection, clipboard, ids]
import canopy/runtime/terminal/events
import ../support/paths

suite "logical selections":
  test "OpenTUI text corpus cell ranges, with Canopy grapheme widths":
    let corpus = parseFile(FixturesDir/"opentui"/"select.json")["cases"]
    check corpus.len == 10
    for row in corpus:
      let input = row["input"]
      let got = selectCells(input["text"].getStr,input["first"].getInt,input["last"].getInt)
      case row["name"].getStr
      of "self-check/wrong-values": check got == "a" and got != row["expected"].getStr
      of "draw-text/wcwidth-clusters-wrap":
        # OpenTUI's wcwidth mode counts the family as six cells. Canopy counts two.
        if input["first"].getInt == 2: check got == "👨‍👩‍👧b"
        else: check got == "c👋🏻"
      else: check got == row["expected"].getStr

  test "frame hooks exclude chrome and preserve hard breaks across a scroll":
    let s = newSelection()
    let now = getMonoTime()
    var scroll = 0
    withTerminal(t, initTestBackend(8,3)):
      let hook = s.attach(t)
      proc paint(f: var Frame) =
        s.registerText(controlId("body"), "abcd界xy\nlast", initRect(1,1,4,1), scroll)
      discard t.draw(paint)
      check not s.handle(mouseEvent(MouseEventKind.Down,0,1), now)
      check s.handle(mouseEvent(MouseEventKind.Down,2,1), now)
      scroll = 1
      discard t.draw(paint)
      check s.handle(mouseEvent(MouseEventKind.Drag,2,1), now)
      check s.selectedText == "bcd界"
      scroll = 2
      discard t.draw(paint)
      check s.handle(mouseEvent(MouseEventKind.Drag,2,1), now)
      check s.selectedText == "bcd界xy\nla"
      discard t.draw(paint)
      check Modifier.Reversed in t.backend.buffer[1,1].modifiers
      check Modifier.Reversed notin t.backend.buffer[0,1].modifiers
      check t.removeFrameHook(hook)
      let copied = t.copyText(s.selectedText, ClipboardDestination.TerminalOnly)
      check copied.terminal and not copied.host and t.backend.clipboard == s.selectedText

  test "double click keeps a path, triple click trims line and Ctrl extends":
    let s = newSelection()
    let now = getMonoTime()
    s.registerText(controlId("body"),"  a/b, ok  ",initRect(0,0,16,1))
    for i in 1..3:
      check s.handle(mouseEvent(MouseEventKind.Down,2,0),now)
      check s.handle(mouseEvent(MouseEventKind.Up,2,0),now)
      check s.selectedText == ["a","a/b","a/b, ok"][i-1]
    check s.handle(mouseEvent(MouseEventKind.Down,4,0,modifiers = {KeyModifier.Control}),now)
    check s.selectedText == "a/b"
    check s.handle(mouseEvent(MouseEventKind.Down,4,0),now+initDuration(milliseconds = 501))
    check s.handle(mouseEvent(MouseEventKind.Up,4,0),now+initDuration(milliseconds = 502))
    check s.selectedText == "b"

proc verifyGesture(states: JsonNode, path: seq[string], state: string, depth: int) =
  let s = newSelection()
  var now = getMonoTime()
  var source = "abc"
  var enabled = true
  template registerLine() =
    s.beginFrame()
    s.registerText(controlId("line"),source,initRect(0,0,8,1),enabled = enabled)
  template mouse(kind: MouseEventKind, x: int) =
    discard s.handle(mouseEvent(kind,x,0),now)
  registerLine()
  for op in path:
    now = now + initDuration(milliseconds = 600)
    case op
    of "press": mouse(MouseEventKind.Down,0)
    of "extend": mouse(MouseEventKind.Drag,1)
    of "release": mouse(MouseEventKind.Up,1)
    of "drag":
      mouse(MouseEventKind.Down,0)
      mouse(MouseEventKind.Drag,1)
      mouse(MouseEventKind.Up,1)
    of "line":
      for i in 0..2:
        mouse(MouseEventKind.Down,0)
        mouse(MouseEventKind.Up,0)
    of "clear": s.clear()
    of "replace": source = "abcd"
    of "disable", "enable": enabled = op == "enable"
    else: doAssert false
    registerLine()
  let expected = states[state][0].getStr
  doAssert s.selectedText & "/" & s.selectedText == expected, $path
  if depth > 0:
    for op, target in states[state][1]:
      verifyGesture(states,path & op,target.getStr,depth-1)

test "OpenTUI selection machine, every depth-four path":
  let machine = parseFile(FixturesDir/"opentui"/"interaction_machines.json")["cases"][2]
  verifyGesture(machine["expected"], @[], "idle", 4)
