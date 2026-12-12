## Cell-based flex layout. Nodes are appended in parent-before-child order.
## Rectangles are indexed by the handles returned by add. A measured leaf uses
## Canopy's measure(widget,width) contract.
import std/[hashes, math]
import ./geometry
export geometry

type
  FlexDirection* {.pure.} = enum Column, Row, ColumnReverse, RowReverse
  FlexAlign* {.pure.} = enum Auto, Start, Center, End, Stretch, Between, Around, Evenly
  FlexDisplay* {.pure.} = enum Flex, None, Contents, List
  FlexOverflow* {.pure.} = enum Visible, Hidden, Scroll
  BoxSizing* {.pure.} = enum BorderBox, ContentBox
  FlexUnit* {.pure.} = enum Auto, Cells, Percent
  Length* = object
    unit*: FlexUnit
    value*: float
  Insets* = object
    left*, top*, right*, bottom*: int
  FlexStyle* = object
    direction*: FlexDirection
    display*: FlexDisplay
    overflow*: FlexOverflow
    boxSizing*: BoxSizing
    wrap*, absolute*: bool
    grow*, shrink*, aspectRatio*: float
    gap*: int
    padding*, margin*: Insets
    width*, height*, basis*, minWidth*, maxWidth*, minHeight*, maxHeight*: Length
    left*, top*, right*, bottom*: Length
    justify*, alignItems*, alignSelf*, alignContent*: FlexAlign
  HeightMeasure* = proc(width: int): int {.closure.}
  FlexNode = object
    style: FlexStyle
    measure: HeightMeasure
    children: seq[int]
    revision: int
  FlexTree* = object
    nodes: seq[FlexNode]
  FlexCache* = object
    key: Hash
    rects: seq[Rect]
    hits*: int

func cells*(n: SomeNumber): Length = Length(unit: FlexUnit.Cells,value: n.float)
func percent*(n: SomeNumber): Length = Length(unit: FlexUnit.Percent,value: n.float)
func inset*(n: int): Insets = Insets(left: n,top: n,right: n,bottom: n)
func initFlexTree*(root = FlexStyle()): FlexTree = FlexTree(nodes: @[FlexNode(style: root)])

proc add*(tree: var FlexTree, parent: int, style: FlexStyle, measure: HeightMeasure = nil,
          revision = -1): int {.discardable.} =
  ## Measured nodes bypass the cache unless their owner supplies a content revision.
  if parent notin 0..<tree.nodes.len: raise newException(ValueError,"invalid flex parent")
  result = tree.nodes.len
  tree.nodes[parent].children.add result
  tree.nodes.add FlexNode(style: style,measure: measure,revision: revision)

proc measured*[T](widget: T): HeightMeasure =
  mixin measure
  result = proc(width: int): int = widget.measure(width)

func size(n: Length, available: int, fallback = 0.0): float =
  case n.unit
  of FlexUnit.Auto: fallback
  of FlexUnit.Cells: n.value
  of FlexUnit.Percent: available.float*n.value/100.0

func spacing(a: FlexAlign, free: float, count: int): tuple[start,gap: float] =
  if count <= 0: return
  case a
  of FlexAlign.End: result.start = free
  of FlexAlign.Center: result.start = free/2
  of FlexAlign.Between: result.gap = max(0.0,free)/max(1,count-1).float
  of FlexAlign.Around:
    result.gap = max(0.0,free)/count.float
    result.start = result.gap/2
  of FlexAlign.Evenly:
    result.gap = max(0.0,free)/(count+1).float
    result.start = result.gap
  else: discard

type
  Item = object
    id, before, after, above, below: int
    main, cross, low, high, minCross, maxCross, grow, shrink: float
    autoCross, frozen: bool
    align: FlexAlign
  Run = object
    items: seq[Item]
    used, cross: float

proc distribute(run: var Run, room: float) =
  # Freeze constrained children and redistribute their unused shares.
  for step in 0..run.items.len:
    let delta = room-run.used
    if abs(delta) < 1e-8: break
    var weight = 0.0
    for it in run.items:
      if not it.frozen: weight += (if delta > 0: it.grow else: it.shrink)
    if weight <= 0: break
    for it in run.items.mitems:
      if it.frozen: continue
      let share = (if delta > 0: it.grow else: it.shrink)*delta/weight
      let adjusted = clamp(it.main+share,it.low,it.high)
      run.used += adjusted-it.main
      it.frozen = adjusted != it.main+share
      it.main = adjusted

proc flatten(tree: FlexTree, id: int, children: var seq[int]) =
  for child in tree.nodes[id].children:
    case tree.nodes[child].style.display
    of FlexDisplay.None: discard
    of FlexDisplay.Contents: tree.flatten(child,children)
    else: children.add child

proc place(tree: FlexTree, id: int, area, clip: Rect, outRects: var seq[Rect]) =
  let s = tree.nodes[id].style
  if s.display == FlexDisplay.None: return
  outRects[id] = area.intersection(clip)
  if tree.nodes[id].children.len == 0: return
  let p = s.padding
  let inner = initRect(area.x+p.left,area.y+p.top,area.width-p.left-p.right,area.height-p.top-p.bottom)
  let bounds = if s.overflow == FlexOverflow.Hidden: inner.intersection(clip) else: clip
  let list = s.display == FlexDisplay.List
  let row = not list and s.direction in {FlexDirection.Row,FlexDirection.RowReverse}
  let reverse = not list and s.direction in {FlexDirection.RowReverse,FlexDirection.ColumnReverse}
  let main = if row: inner.width else: inner.height
  let cross = if row: inner.height else: inner.width
  var children: seq[int]
  tree.flatten(id,children)
  var runs = @[Run()]
  let gap = max(0,s.gap)
  var listY = inner.y
  for child in children:
    let n = tree.nodes[child]
    let c = n.style
    let m = c.margin
    let px = if c.boxSizing == BoxSizing.ContentBox: c.padding.left+c.padding.right else: 0
    let py = if c.boxSizing == BoxSizing.ContentBox: c.padding.top+c.padding.bottom else: 0
    let minW = max(0.0,c.minWidth.size(inner.width)+px.float)
    let maxW = max(minW,c.maxWidth.size(inner.width,MaxCoordinate.float)+px.float)
    let minH = max(0.0,c.minHeight.size(inner.height)+py.float)
    let maxH = max(minH,c.maxHeight.size(inner.height,MaxCoordinate.float)+py.float)
    var w = c.width.size(inner.width)+px.float
    var h = c.height.size(inner.height)+py.float
    var autoW = c.width.unit == FlexUnit.Auto
    var autoH = c.height.unit == FlexUnit.Auto
    if c.aspectRatio > 0:
      if autoH and not autoW:
        h = w/c.aspectRatio
        autoH = false
      elif autoW and not autoH:
        w = h*c.aspectRatio
        autoW = false
    if autoH and n.measure != nil:
      let available = if autoW: inner.width-m.left-m.right else: round(w).int
      h = (n.measure(max(0,available-c.padding.left-c.padding.right))+c.padding.top+c.padding.bottom).float
      autoH = false
    w = clamp(w,minW,maxW)
    h = clamp(h,minH,maxH)
    if c.absolute:
      let x = c.left.size(inner.width)
      let y = c.top.size(inner.height)
      let r = c.right.size(inner.width)
      let b = c.bottom.size(inner.height)
      if autoW and c.left.unit != FlexUnit.Auto and c.right.unit != FlexUnit.Auto:
        w = clamp(inner.width.float-x-r,minW,maxW)
      if autoH and c.top.unit != FlexUnit.Auto and c.bottom.unit != FlexUnit.Auto:
        h = clamp(inner.height.float-y-b,minH,maxH)
      let dx = if c.left.unit == FlexUnit.Auto and c.right.unit != FlexUnit.Auto: inner.width.float-r-w else: x
      let dy = if c.top.unit == FlexUnit.Auto and c.bottom.unit != FlexUnit.Auto: inner.height.float-b-h else: y
      tree.place(child,initRect(inner.x+round(dx).int+m.left,inner.y+round(dy).int+m.top,
        round(w).int,round(h).int),bounds,outRects)
      continue
    if list:
      listY += m.top
      tree.place(child,initRect(inner.x+m.left,listY,
        if autoW: inner.width-m.left-m.right else: round(w).int,round(h).int),bounds,outRects)
      listY += round(h).int+m.bottom+gap
      continue
    var it = if row: Item(id: child,main: w,cross: h,low: minW,high: maxW,minCross: minH,
      maxCross: maxH,before: m.left,after: m.right,above: m.top,below: m.bottom,autoCross: autoH)
      else: Item(id: child,main: h,cross: w,low: minH,high: maxH,minCross: minW,
        maxCross: maxW,before: m.top,after: m.bottom,above: m.left,below: m.right,autoCross: autoW)
    it.align = if c.alignSelf == FlexAlign.Auto: s.alignItems else: c.alignSelf
    it.main = clamp(c.basis.size(main,it.main),it.low,it.high)
    it.grow = max(0.0,c.grow)
    it.shrink = max(0.0,c.shrink)*it.main
    let need = it.main+(it.before+it.after).float
    if s.wrap and runs[^1].items.len > 0 and runs[^1].used+gap.float+need > main.float:
      runs.add Run()
    if runs[^1].items.len > 0: runs[^1].used += gap.float
    runs[^1].items.add it
    runs[^1].used += need
    runs[^1].cross = max(runs[^1].cross,it.cross+(it.above+it.below).float)
  if list: return
  var occupied = (gap*runs.high).float
  for run in runs.mitems:
    run.distribute(main.float)
    if not s.wrap: run.cross = cross.float
    for it in run.items.mitems:
      let n = tree.nodes[it.id]
      if row and n.measure != nil and n.style.height.unit == FlexUnit.Auto:
        let pad = n.style.padding
        it.cross = clamp((n.measure(max(0,round(it.main).int-pad.left-pad.right))+pad.top+pad.bottom).float,
          it.minCross,it.maxCross)
        if s.wrap: run.cross = max(run.cross,it.cross+(it.above+it.below).float)
    occupied += run.cross
  let free = cross.float-occupied
  let packed = spacing(s.alignContent,free,runs.len)
  var v = packed.start
  for run in runs:
    let extent = run.cross+(if s.alignContent == FlexAlign.Stretch: max(0.0,free)/runs.len.float else: 0.0)
    let spread = spacing(s.justify,main.float-run.used,run.items.len)
    var u = spread.start
    for it in run.items:
      u += (if reverse: it.after else: it.before).float
      let room = extent-(it.above+it.below).float
      let size = if it.autoCross and it.align in {FlexAlign.Auto,FlexAlign.Stretch}:
          clamp(room,it.minCross,it.maxCross) else: it.cross
      let top = v+it.above.float+spacing(it.align,room-size,1).start
      let a = round(u).int
      let b = round(u+it.main).int
      let x = if reverse: main-b else: a
      let y = round(top).int
      let h = round(top+size).int-y
      let rect = if row: initRect(inner.x+x,inner.y+y,b-a,h)
        else: initRect(inner.x+y,inner.y+x,h,b-a)
      tree.place(it.id,rect,bounds,outRects)
      u += it.main+(if reverse: it.before else: it.after).float+gap.float+spread.gap
    v += extent+gap.float+packed.gap

proc layout*(tree: FlexTree, area: Rect): seq[Rect] =
  result.setLen(tree.nodes.len)
  if result.len > 0: tree.place(0,area,initRect(0,0,MaxCoordinate,MaxCoordinate),result)

proc layout*(tree: FlexTree, area: Rect, cache: var FlexCache): seq[Rect] =
  var key = hash(area)
  for n in tree.nodes:
    if n.measure != nil and n.revision < 0: return tree.layout(area)
    key = key !& hash((n.style,n.children,n.revision,n.measure != nil))
  if cache.rects.len == tree.nodes.len and cache.key == key:
    inc cache.hits
    return cache.rects
  result = tree.layout(area)
  cache.rects = result
  cache.key = key
