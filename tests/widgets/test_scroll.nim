## ScrollState and the item/row helpers (Canopy extension).
import std/[options, random, unittest]

import canopy

proc thumbRows(s: ScrollState, height: int): seq[int] =
  ## Rows of a `height`-row scrollbar that show the thumb.
  var buf = initBuffer(initRect(0, 0, 1, height))
  var state = s.toScrollbarState
  initScrollbar(ScrollbarOrientation.VerticalRight).withBeginSymbol(none(string))
    .withEndSymbol(none(string)).withThumbSymbol("#").withTrackSymbol(".")
    .render(buf.area, buf, state)
  for y in 0..<height:
    if buf[0, y].symbol == "#": result.add y

suite "ScrollState":
  test "extent clamps the offset and follow pins it to the end":
    var s = initScrollState()
    s.setExtent(100, 20)
    check s.maxOffset == 80 and s.offset == 0
    s.scrollTo(500)
    check s.offset == 80 and s.follow
    s.setExtent(50, 20)
    check s.offset == 30
    s.setExtent(120, 20)
    check s.offset == 100
    s.scrollBy(-5)
    check s.offset == 95 and not s.follow
    s.setExtent(200, 20)
    check s.offset == 95
    s.scrollBy(-1000)
    check s.offset == 0
    s.scrollToEnd()
    check s.offset == 180 and s.follow
    s.setExtent(10, 20)
    check s.offset == 0 and s.maxOffset == 0
    s.setExtent(-3, -1)
    check s.contentLength == 0 and s.viewportLength == 0

  test "reveal scrolls the least distance":
    var s = initScrollState()
    s.setExtent(100, 10)
    s.reveal(15, 1)
    check s.offset == 6
    s.reveal(12, 3)
    check s.offset == 6
    s.reveal(2, 1)
    check s.offset == 2
    s.reveal(40, 30)
    check s.offset == 40
    s.reveal(99, 5)
    check s.offset == 90 and s.follow

  test "toScrollbarState puts the thumb at the end of the track at maxOffset":
    var s = initScrollState()
    s.setExtent(100, 20)
    check s.thumbRows(20) == @[0, 1, 2, 3]
    s.scrollToEnd()
    check s.thumbRows(20) == @[16, 17, 18, 19]
    s.scrollTo(40)
    check s.thumbRows(20) == @[8, 9, 10, 11]
    s.setExtent(10, 20)
    check s.thumbRows(20).len == 20
    check initScrollState().toScrollbarState.contentLength == 0

  test "the horizontal axis clamps, reveals and feeds a scrollbar on its own":
    var s = initScrollState()
    s.setExtent(100, 20)
    s.scrollToEnd()
    s.setExtentX(50, 10)
    check s.maxOffsetX == 40 and s.xOffset == 0
    s.scrollByX(15)
    check s.xOffset == 15
    s.scrollByX(1000)
    check s.xOffset == 40
    s.scrollToX(-3)
    check s.xOffset == 0
    s.revealX(12, 3)
    check s.xOffset == 5
    s.revealX(8, 1)
    check s.xOffset == 5
    s.revealX(2, 1)
    check s.xOffset == 2
    s.revealX(20, 30)
    check s.xOffset == 20
    s.scrollToX(40)
    s.setExtentX(30, 10)
    check s.xOffset == 20
    s.setExtentX(5, 10)
    check s.xOffset == 0 and s.maxOffsetX == 0
    s.setExtentX(-1, -1)
    check s.contentWidth == 0 and s.viewportWidth == 0
    # The vertical axis and follow are untouched.
    check s.offset == 80 and s.follow
    s.setExtentX(50, 10)
    s.scrollToX(40)
    var bar = s.toScrollbarStateX
    var buf = initBuffer(initRect(0, 0, 10, 1))
    initScrollbar(ScrollbarOrientation.HorizontalBottom).withBeginSymbol(none(string))
      .withEndSymbol(none(string)).withThumbSymbol("#").withTrackSymbol(".")
      .render(buf.area, buf, bar)
    check buf.rowText(0) == "........##"
    check initScrollState().toScrollbarStateX == initScrollbarState(0)

  test "visibleSlices covers the viewport once, in order":
    var r = initRand(11)
    for _ in 0..<300:
      var heights: seq[int]
      for _ in 0..r.rand(12): heights.add r.rand(-1..5)
      var total = 0
      for h in heights: total += max(0, h)
      let viewport = r.rand(0..15)
      let offset = r.rand(0..max(0, total))
      var y = 0
      for slice in visibleSlices(heights, offset, viewport):
        check slice.y == y and slice.rows > 0
        check slice.skip + slice.rows <= heights[slice.item]
        for row in 0..<slice.rows:
          check itemAt(heights, offset, y + row) == some((item: slice.item, row: slice.skip + row))
        y += slice.rows
      check y == min(viewport, max(0, total - offset))
      check itemAt(heights, offset, max(0, total - offset)).isNone
      check itemAt(heights, offset, -1).isNone

  test "visibleSlices clips the first and last item":
    var got: seq[VisibleSlice]
    for slice in visibleSlices([3, 0, 4, 2], 2, 4): got.add slice
    check got == @[(item: 0, skip: 2, rows: 1, y: 0), (item: 2, skip: 0, rows: 3, y: 1)]
