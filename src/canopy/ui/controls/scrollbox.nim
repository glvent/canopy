## Two-axis scrolling with child culling. Acceleration follows OpenTUI c958ac5
## packages/core/src/lib/scroll-acceleration.ts (MIT).
import std/[math, monotimes, times]
import ./common
import ../widgets/scroll
export common, scroll

type
  StickyEdge* {.pure.} = enum None, Start, End
  RevealAlign* {.pure.} = enum Nearest, Start, End
  ScrollAcceleration* {.pure.} = enum Linear, MacOS
  ScrollBox* = object
    area*: Rect
    scroll*: ScrollState
    heights*: seq[int]
    vertical*, horizontal*: StickyEdge
    acceleration*: ScrollAcceleration
    followingX, followingTop: bool
    anchorIndex, anchorY: int
    anchored: bool
    last: Option[MonoTime]
    intervals: seq[float]
    dragging, dragX: bool
    grab, direction: int
    nextStep: MonoTime
  ScrollChild* = proc(frame: var Frame, index: int, area: Rect) {.closure.}

func initScrollBox*(vertical = StickyEdge.None, horizontal = StickyEdge.None,
    acceleration = ScrollAcceleration.Linear): ScrollBox =
  ScrollBox(vertical: vertical, horizontal: horizontal, acceleration: acceleration,
    scroll: initScrollState(vertical == StickyEdge.End), followingX: horizontal != StickyEdge.None,
    followingTop: vertical == StickyEdge.Start)

func topOf(box: ScrollBox, index: int): int =
  for i in 0..<min(index, box.heights.len): result += max(0, box.heights[i])

proc anchor*(box: var ScrollBox, child: int) =
  ## Keep the same child at its screen row on the next layout.
  if child notin 0..<box.heights.len: raise newException(IndexDefect, "invalid child")
  box.anchored = true
  box.anchorIndex = child
  box.anchorY = box.topOf(child) - box.scroll.offset

proc layout*(box: var ScrollBox, area: Rect, heights: openArray[int], width = 0) =
  ## Width defaults to the viewport. Negative heights are treated as zero.
  box.area = area
  box.heights = @heights
  let total = box.topOf(heights.len)
  if box.vertical != StickyEdge.End: box.scroll.follow = false
  box.scroll.setExtent(total, area.height)
  box.scroll.setExtentX(max(area.width, width), area.width)
  if box.followingTop: box.scroll.offset = 0
  if box.followingX: box.scroll.scrollToX(if box.horizontal == StickyEdge.End: box.scroll.maxOffsetX else: 0)
  if box.anchored and box.anchorIndex < heights.len:
    box.scroll.scrollTo(box.topOf(box.anchorIndex)-box.anchorY)
  box.anchored = false

proc scrollTo*(box: var ScrollBox, offset: int, horizontal = false): bool {.discardable.} =
  ## Return whether this box moved, so a parent can handle an unused wheel step.
  if horizontal:
    let old = box.scroll.xOffset
    box.scroll.scrollToX(offset)
    let edge = if box.horizontal == StickyEdge.End: box.scroll.maxOffsetX else: 0
    box.followingX = box.horizontal != StickyEdge.None and (box.scroll.maxOffsetX <= 1 or box.scroll.xOffset == edge)
    result = old != box.scroll.xOffset
  else:
    let old = box.scroll.offset
    box.scroll.scrollTo(offset)
    # One cell of overflow is layout noise. Keep following on the next layout.
    box.scroll.follow = box.vertical == StickyEdge.End and (box.scroll.maxOffset <= 1 or box.scroll.atEnd)
    box.followingTop = box.vertical == StickyEdge.Start and (box.scroll.maxOffset <= 1 or box.scroll.offset == 0)
    result = old != box.scroll.offset

proc scrollBy*(box: var ScrollBox, delta: int, horizontal = false): bool {.discardable.} =
  box.scrollTo((if horizontal: box.scroll.xOffset else: box.scroll.offset) + delta, horizontal)

proc scrollChildIntoView*(box: var ScrollBox, index: int, align = RevealAlign.Nearest,
    inset = 0) =
  if index notin 0..<box.heights.len: return
  let pad = clamp(inset, 0, max(0, (box.area.height-1) div 2))
  let first = box.topOf(index) - pad
  let last = first + box.heights[index] + 2*pad - box.area.height
  case align
  of RevealAlign.Start: box.scrollTo(first)
  of RevealAlign.End: box.scrollTo(last)
  of RevealAlign.Nearest: box.scrollTo(clamp(box.scroll.offset, min(first, last), first))

func childAt*(box: ScrollBox, pos: Position): Option[tuple[item, row: int]] =
  if box.area.contains(pos): result = itemAt(box.heights, box.scroll.offset, pos.y-box.area.y)

iterator visible*(box: ScrollBox): VisibleSlice =
  for slice in visibleSlices(box.heights, box.scroll.offset, box.area.height): yield slice

proc render*(box: ScrollBox, frame: var Frame, draw: ScrollChild) =
  ## The child receives its full logical bounds. Only the intersecting cells are allocated.
  if box.area.isEmpty: return
  for slice in box.visible:
    let bounds = initRect(0, 0, box.scroll.contentWidth, box.heights[slice.item])
    let clip = initRect(box.scroll.xOffset, slice.skip, box.area.width, slice.rows)
    var surface = initOffscreen(clip)
    var childFrame = surface.frame()
    draw(childFrame, slice.item, bounds)
    frame.blit(surface, initPosition(box.area.x, box.area.y + slice.y))

proc tick*(box: var ScrollBox, now: MonoTime): float =
  if box.acceleration == ScrollAcceleration.Linear: return 1
  if box.last.isSome:
    let dt = float((now - box.last.get).inMicroseconds)/1000
    if dt >= 0 and dt < 6: return 1
    if dt >= 6 and dt <= 150:
      box.intervals.add dt
      if box.intervals.len > 3: box.intervals.delete(0)
    else: box.intervals.setLen(0)
  box.last = some(now)
  if box.intervals.len == 0: return 1
  var total = 0.0
  for dt in box.intervals: total += dt
  min(6.0, 1 + 0.8*(exp(100*float(box.intervals.len)/total/3)-1))

proc handleScroll*(box: var ScrollBox, event: Event, now: MonoTime, step = 1): bool =
  ## Pass the event to nested boxes from innermost to outermost until one returns true.
  if event.kind == EventKind.Mouse:
    if not box.area.contains(event.mousePosition): return
    let k = event.mouse.kind
    if k notin {MouseEventKind.ScrollUp..MouseEventKind.ScrollRight}: return
    let horizontal = k in {MouseEventKind.ScrollLeft, MouseEventKind.ScrollRight} or
      KeyModifier.Shift in event.mouse.modifiers
    let sign = if k in {MouseEventKind.ScrollUp, MouseEventKind.ScrollLeft}: -1 else: 1
    return box.scrollBy(sign * int(round(box.tick(now)*float(step))), horizontal)
  if not event.isPress: return
  let dx = max(1, box.area.width div 5)
  let dy = max(1, box.area.height div 5)
  let page = max(1, box.area.height div 2)
  case event.key.code
  of KeyCode.Left: box.scrollBy(-dx, true)
  of KeyCode.Right: box.scrollBy(dx, true)
  of KeyCode.Up: box.scrollBy(-dy)
  of KeyCode.Down: box.scrollBy(dy)
  of KeyCode.PageUp: box.scrollBy(-page)
  of KeyCode.PageDown: box.scrollBy(page)
  of KeyCode.Home: box.scrollTo(0)
  of KeyCode.End: box.scrollTo(box.scroll.maxOffset)
  else: false

func thumbGeometry*(track, viewport, maximum, position: int): tuple[start, size: int] =
  ## Track length, start and size are measured in half cells.
  if track <= 0: return
  result.size = if maximum <= 0: track else: clamp(track*viewport div (maximum+viewport), 1, track)
  if maximum > 0: result.start = ((track-result.size)*clamp(position,0,maximum)+maximum div 2) div maximum

func metrics(box: ScrollBox, bar: Rect, horizontal: bool): tuple[length, viewport, maximum, offset: int] =
  if horizontal: (bar.width, box.area.width, box.scroll.maxOffsetX, box.scroll.xOffset)
  else: (bar.height, box.area.height, box.scroll.maxOffset, box.scroll.offset)

proc renderBar*(box: ScrollBox, frame: var Frame, bar: Rect, horizontal = false,
    style = initStyle()) =
  ## A one-cell-wide track with arrow buttons and a half-cell thumb.
  let (length, vp, maximum, offset) = box.metrics(bar, horizontal)
  if bar.isEmpty or length < 3: return
  let (start, size) = thumbGeometry(2*(length-2), vp, maximum, offset)
  for i in 0..<length:
    let p = 2*(i-1)
    let glyph = if i == 0: (if horizontal: "◄" else: "▲")
      elif i == length-1: (if horizontal: "►" else: "▼")
      elif p+1 < start or p >= start+size: " "
      elif p < start: (if horizontal: "▐" else: "▄")
      elif p+1 >= start+size: (if horizontal: "▌" else: "▀")
      else: "█"
    frame.buffer[].setString(bar.x + (if horizontal: i else: 0),
      bar.y + (if horizontal: 0 else: i), glyph, style)

proc handleBar*(box: var ScrollBox, event: Event, bar: Rect, now: MonoTime, horizontal = false): bool =
  if event.kind != EventKind.Mouse: return
  let (length, vp, maximum, offset) = box.metrics(bar, horizontal)
  let pos = event.mousePosition
  let i = if horizontal: pos.x - bar.x else: pos.y - bar.y
  let track = 2*(length-2)
  let (start, size) = thumbGeometry(track, vp, maximum, offset)
  let p = 2*(i-1)
  if event.mouse.kind == MouseEventKind.Up:
    result = box.dragging or box.direction != 0
    box.dragging = false
    box.direction = 0
  elif event.mouse.kind == MouseEventKind.Drag and box.dragging and box.dragX == horizontal:
    box.scrollTo((p-box.grab)*maximum div max(1,track-size), horizontal)
    return true
  elif event.clickPosition.isSome and bar.contains(pos) and length >= 3:
    box.dragX = horizontal
    box.direction = 0
    if i == 0 or i == length-1:
      box.direction = if i == 0: -1 else: 1
      box.scrollBy(box.direction*max(1,vp div 2), horizontal)
      box.nextStep = now + initDuration(milliseconds = 500)
    elif p+1 >= start and p < start+size:
      box.dragging = true
      box.grab = p-start
    else: box.scrollTo((p-size div 2)*maximum div max(1,track-size), horizontal)
    return true

proc repeatBar*(box: var ScrollBox, now: MonoTime): bool =
  ## Call on timer wakes until mouse release.
  if box.direction == 0 or now < box.nextStep: return
  let vp = if box.dragX: box.area.width else: box.area.height
  box.nextStep = now + initDuration(milliseconds = 200)
  box.scrollBy(box.direction*max(1,vp div 5), box.dragX)
