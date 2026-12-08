## Scroll state for views that draw their own rows (Canopy extension). It is state plus pure
## helpers, not a widget: callers keep rendering, and use `visibleSlices` and `itemAt` to map
## between items of varying height and viewport rows.
import std/options

import ./scrollbar

type
  ScrollState* = object
    ## `offset` is the first visible row. `follow` keeps the view at the end while content grows;
    ## the scrolling procs set it to whether the view ends at the last row, so scrolling back to
    ## the end resumes following.
    ##
    ## The `x` fields are the same three numbers for the horizontal axis, in columns. They stay 0
    ## for a view that only scrolls vertically, and `follow` never moves them.
    offset*, contentLength*, viewportLength*: int
    follow*: bool
    xOffset*, contentWidth*, viewportWidth*: int
  VisibleSlice* = tuple[item, skip, rows, y: int]
    ## Rows `skip ..< skip+rows` of `item` are drawn at viewport row `y`.

func initScrollState*(follow = false): ScrollState = ScrollState(follow: follow)

func maxOffset*(s: ScrollState): int =
  ## The largest offset that keeps the viewport filled: content minus viewport, at least 0.
  max(0, s.contentLength - s.viewportLength)

func atEnd*(s: ScrollState): bool = s.offset >= s.maxOffset

proc settle(s: var ScrollState) =
  s.offset = clamp(s.offset, 0, s.maxOffset)
  s.follow = s.atEnd

proc setExtent*(s: var ScrollState, contentLength, viewportLength: int) =
  ## Records the current sizes, usually once per frame before drawing. Clamps the offset, and
  ## moves to the end when following.
  s.contentLength = max(0, contentLength)
  s.viewportLength = max(0, viewportLength)
  s.offset = if s.follow: s.maxOffset else: clamp(s.offset, 0, s.maxOffset)

proc scrollBy*(s: var ScrollState, delta: int) =
  s.offset = s.offset + delta
  s.settle()

proc scrollTo*(s: var ScrollState, offset: int) =
  s.offset = offset
  s.settle()

proc scrollToEnd*(s: var ScrollState) =
  s.offset = s.maxOffset
  s.follow = true

proc reveal*(s: var ScrollState, first, length: int) =
  ## Scrolls the least distance that shows rows `first ..< first+length`. When they do not fit,
  ## their first row wins.
  let last = first + max(1, length)
  if last > s.offset + s.viewportLength: s.offset = last - s.viewportLength
  if first < s.offset: s.offset = first
  s.settle()

func maxOffsetX*(s: ScrollState): int =
  ## The largest horizontal offset that keeps the viewport filled, at least 0.
  max(0, s.contentWidth - s.viewportWidth)

proc setExtentX*(s: var ScrollState, contentWidth, viewportWidth: int) =
  ## Records the current widths, usually once per frame before drawing, and clamps `xOffset`.
  s.contentWidth = max(0, contentWidth)
  s.viewportWidth = max(0, viewportWidth)
  s.xOffset = clamp(s.xOffset, 0, s.maxOffsetX)

proc scrollByX*(s: var ScrollState, delta: int) =
  s.xOffset = clamp(s.xOffset + delta, 0, s.maxOffsetX)

proc scrollToX*(s: var ScrollState, offset: int) =
  s.xOffset = clamp(offset, 0, s.maxOffsetX)

proc revealX*(s: var ScrollState, first, length: int) =
  ## Scrolls the least distance that shows columns `first ..< first+length`. When they do not
  ## fit, their first column wins.
  let last = first + max(1, length)
  if last > s.xOffset + s.viewportWidth: s.xOffset = last - s.viewportWidth
  if first < s.xOffset: s.xOffset = first
  s.xOffset = clamp(s.xOffset, 0, s.maxOffsetX)

func toScrollbarStateX*(s: ScrollState): ScrollbarState =
  ## `toScrollbarState` for the horizontal axis.
  if s.contentWidth == 0: return initScrollbarState(0)
  initScrollbarState(s.maxOffsetX + 1).withPosition(clamp(s.xOffset, 0, s.maxOffsetX))
    .withViewportContentLength(s.viewportWidth)

func toScrollbarState*(s: ScrollState): ScrollbarState =
  ## A scrollbar whose thumb spans the visible share and reaches the end of the track at
  ## `maxOffset`. A scrollbar's position runs to `contentLength-1`, so the scrollbar's content
  ## length is the number of offsets, `maxOffset+1`, not the row count.
  if s.contentLength == 0: return initScrollbarState(0)
  initScrollbarState(s.maxOffset + 1).withPosition(clamp(s.offset, 0, s.maxOffset))
    .withViewportContentLength(s.viewportLength)

iterator visibleSlices*(heights: openArray[int], offset, viewportLength: int): VisibleSlice =
  ## The items visible when content made of items with these row `heights` is scrolled to
  ## `offset`, in order. Items of zero height are skipped; negative heights count as zero.
  var top = 0
  var y = 0
  for item, h in heights:
    if y >= viewportLength: break
    let height = max(0, h)
    if height > 0 and top + height > offset:
      let skip = max(0, offset - top)
      let rows = min(height - skip, viewportLength - y)
      yield (item: item, skip: skip, rows: rows, y: y)
      y += rows
    top += height

func itemAt*(heights: openArray[int], offset, y: int): Option[tuple[item, row: int]] =
  ## The item and its row under viewport row `y` when scrolled to `offset`, or none past the end.
  if y < 0: return
  let target = offset + y
  if target < 0: return
  var top = 0
  for item, h in heights:
    let height = max(0, h)
    if target < top + height: return some((item: item, row: target - top))
    top += height
