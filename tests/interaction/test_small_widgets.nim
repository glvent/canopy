import std/[unittest,strutils]
import canopy/ui/controls/[slider,tabselect]
import canopy/ui/widgets/bigtext

suite "Small widgets":
  test "grab near trailing edge retains offset, keys and vertical":
    var s = initSlider(80,40,20)
    var b = initBuffer(initRect(0,0,20,20))
    s.render(initRect(0,0,20,1),b)
    check s.geometry == (16,8)
    check s.handle(mouseEvent(MouseEventKind.Down,11,0))
    check s.handle(mouseEvent(MouseEventKind.Drag,12,0))
    check s.value == 45
    check s.handle(mouseEvent(MouseEventKind.Up,12,0))
    check s.handle(keyEvent(KeyCode.End))
    check s.value == 80
    s.vertical = true
    s.render(initRect(0,0,1,20),b)
    check b[0,19].symbol == "█"
  test "tab selection wraps and scrolls":
    var t = initTabSelect(["One","Two","Three"])
    var b = initBuffer(initRect(0,0,10,1))
    t.render(b.area,b)
    check t.handle(mouseEvent(MouseEventKind.Down,6,0))
    check t.selected == 1
    check t.handle(keyEvent(KeyCode.Right))
    t.render(b.area,b)
    check b[1,0].symbol == "T"
    check t.handle(keyEvent(KeyCode.Right))
    check t.selected == 0
  test "pixel, tagged JSON and user FIGlet fonts":
    let logo = initBigText("Canopy")
    check logo.lines.len == 5
    check logo.lines[0].width == 23
    let font = jsonFont("""{"lines":1,"letterspace":["."],"chars":{"A":["<c2>a</c2>"]}}""")
    let row = initBigText("AA",font,@[initStyle(),initStyle().bold]).lines[0]
    check $row == "a.a"
    check row.spans[0].style == initStyle().bold
    let flf = figletFont("flf2a$ 1 1 4 0 0\n" & repeat("X@@\n",95))
    check $initBigText("ab",flf).lines[0] == "XX"
