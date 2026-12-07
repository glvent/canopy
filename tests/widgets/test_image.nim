## Image widget: half-block sampling and transparency, Kitty placeholder cells, uploads and
## re-placement, sending and releasing, and constructor checks.
import std/[strutils, unittest]

import canopy
import canopy/core/styling/colordepth
import canopy/runtime/terminal/capabilities
import canopy/runtime/terminal/graphics
import canopy/ui/widgets/image

proc solid(id, width, height: int, pixels: openArray[(int, int, int, int)]): RgbaImage =
  var data = ""
  for (r, g, b, a) in pixels: data.add chr(r) & chr(g) & chr(b) & chr(a)
  newRgbaImage(id, width, height, data)

suite "Image":
  test "the constructor checks id, size and data length":
    expect ValueError: discard newRgbaImage(0, 1, 1, "\0\0\0\0")
    expect ValueError: discard newRgbaImage(MaxImageId + 1, 1, 1, "\0\0\0\0")
    expect ValueError: discard newRgbaImage(1, 0, 1, "")
    expect ValueError: discard newRgbaImage(1, 1, 1, "\0\0\0")

  test "the protocol needs Kitty graphics and true color":
    var caps: TerminalCapabilities
    check imageProtocol(caps, ColorDepth.TrueColor) == ImageProtocol.HalfBlock
    caps.kittyGraphics = true
    check imageProtocol(caps, ColorDepth.TrueColor) == ImageProtocol.Kitty
    check imageProtocol(caps, ColorDepth.Ansi256) == ImageProtocol.HalfBlock

  test "half blocks put the top pixel in the foreground and the bottom in the background":
    # 2×2 pixels: red, green over blue, transparent.
    let img = solid(1, 2, 2, [(255, 0, 0, 255), (0, 255, 0, 255), (0, 0, 255, 255), (9, 9, 9, 0)])
    var buf = initBuffer(initRect(0, 0, 4, 2))
    buf[1, 0].setBg(rgbColor(1, 1, 1))
    var store = initImageStore(ImageProtocol.HalfBlock)
    initImage(img).render(initRect(0, 0, 2, 1), buf, store)
    check buf[0, 0].symbol == "▀"
    check buf[0, 0].fg == rgbColor(255, 0, 0) and buf[0, 0].bg == rgbColor(0, 0, 255)
    # A transparent bottom keeps the cell's background.
    check buf[1, 0].symbol == "▀"
    check buf[1, 0].fg == rgbColor(0, 255, 0) and buf[1, 0].bg == rgbColor(1, 1, 1)
    # The image fills its 2×1 area; the rest is untouched.
    check buf[2, 0].symbol == " " and buf[0, 1].symbol == " "

  test "a transparent top shows the bottom pixel as a lower half block":
    let img = solid(1, 1, 2, [(0, 0, 0, 0), (7, 8, 9, 255)])
    var buf = initBuffer(initRect(0, 0, 1, 1))
    var store = initImageStore(ImageProtocol.HalfBlock)
    initImage(img).render(buf.area, buf, store)
    check buf[0, 0].symbol == "▄" and buf[0, 0].fg == rgbColor(7, 8, 9)

  test "half blocks scale to fit with the aspect ratio kept":
    var pixels: seq[(int, int, int, int)]
    for i in 0..<16: pixels.add (i * 10, 0, 0, 255)
    let img = solid(1, 4, 4, pixels)
    var buf = initBuffer(initRect(0, 0, 10, 1))
    var store = initImageStore(ImageProtocol.HalfBlock)
    initImage(img).render(buf.area, buf, store)
    # One row holds two pixel rows, so a square image is 2 columns wide.
    check buf[0, 0].symbol == "▀" and buf[1, 0].symbol == "▀" and buf[2, 0].symbol == " "
    check buf[0, 0].fg == rgbColor(0, 0, 0) and buf[1, 0].fg == rgbColor(20, 0, 0)
    check buf[0, 0].bg == rgbColor(80, 0, 0)

  test "half blocks stay inside the pixels for every image and area size":
    # Rounding the fitted width and height separately once sampled past the last pixel row.
    for width in 1..12:
      for height in 1..30:
        let img = solid(1, width, height, newSeq[(int, int, int, int)](width * height))
        for columns in 1..8:
          for rows in 1..8:
            var buf = initBuffer(initRect(0, 0, columns, rows))
            var store = initImageStore(ImageProtocol.HalfBlock)
            initImage(img).render(buf.area, buf, store)
    # A 2×27 image in 10×10 cells is one column of 20 pixel rows: every row is filled.
    var opaque: seq[(int, int, int, int)]
    for _ in 0..<54: opaque.add (200, 100, 0, 255)
    var buf = initBuffer(initRect(0, 0, 10, 10))
    var store = initImageStore(ImageProtocol.HalfBlock)
    initImage(solid(1, 2, 27, opaque)).render(buf.area, buf, store)
    check buf[0, 0].symbol == "▀" and buf[0, 9].symbol == "▀" and buf[1, 0].symbol == " "

  test "Kitty cells hold placeholders, uploads once and re-places on resize":
    let img = solid(0x1234, 20, 40, newSeq[(int, int, int, int)](800))
    var store = initImageStore(ImageProtocol.Kitty)
    var terminal = initTerminal(initTestBackend(10, 5))
    discard terminal.draw(proc(frame: var Frame) =
      initImage(img).render(initRect(1, 1, 8, 4), frame.buffer[], store))
    let buf = terminal.backend.buffer
    # 20×40 pixels at 10×20 per cell are 2×2 cells, scaled up to fill the 4 rows: 4×4 cells.
    check buf[1, 1].symbol == placeholderCell(0, 0)
    check buf[4, 4].symbol == placeholderCell(3, 3)
    check buf[5, 1].symbol == " "
    check buf[1, 1].fg == rgbColor(0, 0x12, 0x34)
    store.send(terminal)
    check terminal.backend.written.startsWith("\e_Ga=T,U=1,q=2,f=32,s=20,v=40,c=4,r=4,i=4660,")
    terminal.backend.written = ""
    discard terminal.draw(proc(frame: var Frame) =
      initImage(img).render(initRect(1, 1, 8, 4), frame.buffer[], store))
    store.send(terminal)
    check terminal.backend.written == ""
    discard terminal.draw(proc(frame: var Frame) =
      initImage(img).render(initRect(0, 0, 8, 2), frame.buffer[], store))
    store.send(terminal)
    check terminal.backend.written == placeImage(0x1234, 2, 2)
    terminal.backend.written = ""
    store.release(terminal, img)
    check terminal.backend.written == deleteImage(0x1234)
    terminal.backend.written = ""
    store.release(terminal, img)
    check terminal.backend.written == ""

  test "the cell size comes from the window's pixel size":
    var store = initImageStore(ImageProtocol.Kitty)
    store.updateSize(WindowSize(columnsRows: initSize(100, 30), pixels: initSize(800, 480)))
    check store.cellWidth == 8 and store.cellHeight == 16
    store.updateSize(WindowSize(columnsRows: initSize(100, 30), pixels: initSize(0, 0)))
    check store.cellWidth == 8 and store.cellHeight == 16

  test "a nil image or an empty area draws nothing":
    var buf = initBuffer(initRect(0, 0, 2, 2))
    var store = initImageStore(ImageProtocol.Kitty)
    initImage(nil).render(buf.area, buf, store)
    initImage(solid(1, 1, 1, [(1, 2, 3, 255)])).render(initRect(0, 0, 0, 2), buf, store)
    check buf[0, 0].symbol == " "
