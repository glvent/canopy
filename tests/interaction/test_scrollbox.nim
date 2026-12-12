import std/[json, os, monotimes, times, unittest]
import canopy/ui/controls/scrollbox
import ../support/paths

proc trace(box: ScrollBox, states: JsonNode, state: string, depth: int, horizontal: bool) =
  let node = states[state]
  let pos = if horizontal: box.scroll.xOffset else: box.scroll.offset
  doAssert $pos == node[0].getStr, state & " at " & $pos
  if depth <= 0: return
  for operation, target in node[1]:
    var next = box
    case operation
    of "grow", "shrink", "growAgain":
      let n = if operation == "grow": 6 elif operation == "shrink": 3 else: 7
      next.layout(box.area, [n], n)
    of "top": next.scrollTo(0, horizontal)
    of "middle": next.scrollTo(2, horizontal)
    of "end": next.scrollTo(999, horizontal)
    else: fail()
    trace(next, states, target.getStr, depth-1, horizontal)

suite "scroll box":
  test "OpenTUI scroll-top and scroll-bottom, all depth-four paths on both axes":
    let cases = parseFile(FixturesDir/"opentui"/"interaction_machines.json")["cases"]
    for i in 0..1:
      let machine = cases[i]
      let edge = if i == 0: StickyEdge.Start else: StickyEdge.End
      for horizontal in [false,true]:
        var box = initScrollBox(edge,edge)
        box.layout(initRect(0,0,2,2), [3], 3)
        trace(box, machine["expected"], machine["input"]["initial"].getStr, 4, horizontal)

  test "visible children only, anchored updates, hit testing and inset":
    var box = initScrollBox()
    box.layout(initRect(1,1,4,3), [2,0,3,2], 8)
    box.scrollChildIntoView(2)
    check box.scroll.offset == 2
    check box.childAt(initPosition(1,2)).get == (2,1)
    var called: seq[int]
    var surface = initOffscreen(6,5)
    var frame = surface.frame()
    box.render(frame, proc(f: var Frame, i: int, bounds: Rect) =
      called.add i
      f.buffer[].setString(0,0,"abcd"))
    check called == @[2]
    check surface.buffer.rowText(1) == " abcd "
    box.anchor(2)
    box.layout(box.area, [4,0,3,2])
    check box.scroll.offset == 4
    box.scrollChildIntoView(0, RevealAlign.Start, 1)
    check box.scroll.offset == 0

  test "wheel chaining, shift, acceleration and arrow repeat":
    var box = initScrollBox(acceleration = ScrollAcceleration.MacOS)
    let start = getMonoTime()
    box.layout(initRect(0,0,10,10), [30], 20)
    check not box.handleScroll(mouseEvent(MouseEventKind.ScrollUp,1,1), start)
    check box.handleScroll(mouseEvent(MouseEventKind.ScrollDown,1,1,
      modifiers = {KeyModifier.Shift}), start)
    check box.scroll.xOffset == 1 and box.scroll.offset == 0
    check box.tick(start + initDuration(milliseconds = 4)) == 1
    check box.tick(start + initDuration(milliseconds = 7)) == 6
    check box.tick(start + initDuration(milliseconds = 200)) == 1
    let bar = initRect(10,0,1,10)
    check box.handleBar(mouseEvent(MouseEventKind.Down,10,9),bar,start)
    check box.scroll.offset == 5
    check not box.repeatBar(start + initDuration(milliseconds = 499))
    check box.repeatBar(start + initDuration(milliseconds = 500))
    check box.scroll.offset == 7
    check box.handleBar(mouseEvent(MouseEventKind.Up,20,10),bar,start)
    check not box.repeatBar(start + initDuration(milliseconds = 700))
