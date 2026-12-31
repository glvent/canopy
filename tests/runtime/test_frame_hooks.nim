## Off-screen surfaces and the terminal's frame hooks.
import std/[options, unittest]

import canopy
import canopy/ui/controls/index

suite "off-screen surfaces":
  test "a surface draws at its own coordinates and blits into a frame":
    var surface = initOffscreen(20, 4, initPosition(0, 100))
    check surface.area == initRect(0, 100, 20, 4)
    var inner = surface.frame
    check inner.area == surface.area
    inner.renderWidget(initParagraph("first\nsecond\nthird\nfourth"), surface.area)
    check surface.buffer.rows == @["first               ", "second              ",
      "third               ", "fourth              "]
    var terminal = initTerminal(initTestBackend(10, 3))
    discard terminal.draw(proc(frame: var Frame) =
      frame.blit(surface, initRect(0, 101, 6, 2), initPosition(2, 1)))
    check terminal.backend.buffer.rows == @["          ", "  second  ", "  third   "]
    discard terminal.draw(proc(frame: var Frame) = frame.blit(surface, initPosition(0, 0)))
    check terminal.backend.buffer.rows == @["first     ", "second    ", "third     "]

  test "clear blanks and resize moves":
    var surface = initOffscreen(initRect(0, 0, 3, 1))
    surface.buffer.setString(0, 0, "abc", initStyle())
    surface.clear()
    check surface.buffer.rows == @["   "]
    surface.buffer.setString(0, 0, "abc", initStyle())
    surface.resize(initRect(0, 0, 3, 1))
    check surface.buffer.rows == @["abc"]
    surface.resize(initRect(5, 5, 2, 2))
    check surface.area == initRect(5, 5, 2, 2)
    check surface.buffer.rows == @["  ", "  "]
    check initOffscreen(-3, -1).area.isEmpty

suite "frame hooks":
  test "begin hooks run in order, end hooks in reverse, around the callback":
    var terminal = initTerminal(initTestBackend(8, 1))
    var log: seq[string]
    proc hook(terminal: var Terminal[TestBackend], name: string): FrameHookId =
      terminal.addFrameHook(
        (proc(frame: var Frame) = log.add(name & " begin")),
        (proc(frame: var Frame): bool = log.add(name & " end")))
    let outer = terminal.hook("outer")
    let inner = terminal.hook("inner")
    check outer != inner and terminal.frameHookCount == 2
    discard terminal.draw(proc(frame: var Frame) = log.add "draw")
    check log == @["outer begin", "inner begin", "draw", "inner end", "outer end"]
    check terminal.removeFrameHook(outer)
    check not terminal.removeFrameHook(outer)
    log.setLen 0
    discard terminal.draw(proc(frame: var Frame) = log.add "draw")
    check log == @["inner begin", "draw", "inner end"]
    check terminal.frameHookCount == 1

  test "hooks draw under and over the application":
    var terminal = initTerminal(initTestBackend(8, 1))
    terminal.addFrameHook(
      (proc(frame: var Frame) = frame.buffer[].setString(0, 0, "under---", initStyle())),
      (proc(frame: var Frame): bool =
        frame.buffer[].setString(6, 0, "OV", initStyle())
        false))
    discard terminal.draw(proc(frame: var Frame) = frame.buffer[].setString(0, 0, "app",
        initStyle()))
    check terminal.backend.buffer.rows == @["apper-OV"]

  test "an end hook can ask for one more pass, and only one":
    var terminal = initTerminal(initTestBackend(8, 1))
    var passes = 0
    var ends = 0
    terminal.addFrameHook(onEnd = proc(frame: var Frame): bool =
      inc ends
      true)
    discard terminal.draw(proc(frame: var Frame) =
      inc passes
      frame.buffer[].setString(0, 0, $passes, initStyle()))
    check passes == 2 and ends == 2
    check terminal.backend.buffer.rows == @["2       "]

  test "a begin-only or end-only hook is enough, and a hook can remove itself":
    var terminal = initTerminal(initTestBackend(4, 1))
    var id: FrameHookId
    var runs = 0
    id = terminal.addFrameHook(onBegin = proc(frame: var Frame) =
      inc runs
      discard terminal.removeFrameHook(id))
    terminal.addFrameHook(onEnd = proc(frame: var Frame): bool = false)
    discard terminal.draw(proc(frame: var Frame) = discard)
    discard terminal.draw(proc(frame: var Frame) = discard)
    check runs == 1 and terminal.frameHookCount == 1

  test "drawInteractive runs hooks on every pass and honors their request":
    var terminal = initTerminal(initTestBackend(8, 1))
    var fm = initFocusManager()
    var begins = 0
    var ends = 0
    var passes = 0
    terminal.addFrameHook(
      (proc(frame: var Frame) = inc begins),
      (proc(frame: var Frame): bool =
        inc ends
        ends == 1))
    discard terminal.drawInteractive(fm, frame):
      inc passes
      frame.buffer[].setString(0, 0, $passes, initStyle())
    check passes == 2 and begins == 2 and ends == 2
    check terminal.backend.buffer.rows == @["2       "]
    discard terminal.drawInteractive(fm, frame):
      inc passes
    check passes == 3 and begins == 3
