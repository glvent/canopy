import std/[unittest, strutils]
import canopy

proc paint(f: var Frame) =
  f.buffer[].setString(f.area.x,f.area.y,"prompt")

suite "split footer":
  test "styled rows, a growing stable prefix and an eight-snapshot frame budget":
    var t = initTerminal(initTestBackend(16,16), splitFooter(4))
    defer: t.restore()
    check t.viewportArea == initRect(0,12,16,4)
    var surface: ScrollbackSurface
    let rows = [initLine(initSpan("one   ", initStyle().withFg(ColorKind.Red))),initLine("two")]
    surface.commit(t,rows,1)
    surface.commit(t,rows,2)
    surface.commit(t,rows,2)
    expect ValueError: surface.commit(t,rows,1)
    for i in 3..9: t.writeToScrollback([$i])
    discard t.draw(paint)
    check t.pendingScrollback == 1
    check t.backend.buffer.rowText(4).strip == "one"
    check t.backend.buffer[2,4].fg == color(ColorKind.Red)
    check t.backend.buffer[3,4].fg == color(ColorKind.Reset)
    check t.backend.buffer.rowText(5).strip == "two"
    check t.backend.buffer.rowText(12).strip == "prompt"
    discard t.draw(paint)
    check t.backend.buffer.rowText(11).strip == "9"
    check t.pendingScrollback == 0

  test "resize and exit clear only the live rows":
    var t = initTerminal(initTestBackend(16,16), splitFooter())
    t.writeToScrollback(["history"])
    discard t.draw(paint)
    t.setFooterHeight(13)
    discard t.draw(paint)
    check t.backend.buffer.rowText(2).strip == "history"
    t.setFooterHeight(3)
    discard t.draw(paint)
    check t.backend.buffer.rowText(3).strip == ""
    t.writeToScrollback(["last"])
    t.restore()
    check t.backend.buffer.rowText(12).strip == "last"
    check t.backend.buffer.rowText(13).strip == ""
    check t.backend.cursor == initPosition(0,13)

  test "main screen scroll region ends before the footer":
    let bytes = new string
    withTerminal(t, initAnsiBackend(bufferSink(bytes),initSize(24,20),alternateScreen = false), splitFooter()):
      t.writeToScrollback(["history"])
      discard t.draw(paint)
    check "\e[1;8r" in bytes[]
    check "\e[?1049h" notin bytes[]

import canopy/runtime/terminal/capture

suite "process capture":
  test "strip escape controls, merge descriptors and flush the final partial row":
    let capture = startCapture(1024)
    defer: capture.close()
    stdout.write("\e[32mgreen\e[0m\n")
    stdout.flushFile()
    stderr.write("\e]52;c;aGVsbG8=\aerr")
    let rows = capture.stopCapture()
    check rows == @["green", "err"]
  test "overflow drops complete lines and reports the count":
    let capture = startCapture(6)
    defer: capture.close()
    stdout.write("123\nabcdef\n12345\n")
    let rows = capture.stopCapture()
    check rows == @["123","[2 lines dropped]"]
