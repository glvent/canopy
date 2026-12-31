## Horizontal and vertical sliders with half-cell thumbs and pointer grab offsets.
import ./scrollbox
export scrollbox

type Slider* = object
  minimum*, maximum*, value*, viewport*, step*: int
  vertical*: bool
  area*: Rect
  track*, thumb*: Style
  dragging: bool
  grab: int

func initSlider*(maximum: int, value = 0, viewport = 1, vertical = false, minimum = 0): Slider =
  if maximum < minimum: raise newException(ValueError,"invalid slider range")
  Slider(minimum: minimum,maximum: maximum,value: clamp(value,minimum,maximum),
    viewport: max(1,viewport),vertical: vertical,step: 1,track: initStyle().dim,thumb: initStyle().bold)

func length(s: Slider): int = (if s.vertical: s.area.height else: s.area.width)

func geometry*(s: Slider): tuple[start,size: int] =
  thumbGeometry(2*s.length,max(1,s.viewport),s.maximum-s.minimum,s.value-s.minimum)

proc render*(s: var Slider,area: Rect,buf: var Buffer) =
  s.area = area
  if area.isEmpty: return
  let (start,size) = s.geometry
  for i in 0..<s.length:
    let p = 2*i
    let glyph = if p+1 < start or p >= start+size: (if s.vertical: "│" else: "─")
      elif p < start: (if s.vertical: "▄" else: "▐")
      elif p+1 >= start+size: (if s.vertical: "▀" else: "▌")
      else: "█"
    buf.setString(area.x+(if s.vertical: 0 else: i),area.y+(if s.vertical: i else: 0),
      glyph,if p+1 < start or p >= start+size: s.track else: s.thumb)

proc handle*(s: var Slider,event: Event): bool =
  ## Return whether the control consumed the event.
  var next = s.value
  if event.isPress:
    case event.key.code
    of KeyCode.Left,KeyCode.Up: next -= s.step
    of KeyCode.Right,KeyCode.Down: next += s.step
    of KeyCode.PageUp: next -= s.viewport
    of KeyCode.PageDown: next += s.viewport
    of KeyCode.Home: next = s.minimum
    of KeyCode.End: next = s.maximum
    else: return
  elif event.kind == EventKind.Mouse:
    let pos = event.mousePosition
    let p = 2*(if s.vertical: pos.y-s.area.y else: pos.x-s.area.x)
    let (start,size) = s.geometry
    if event.mouse.kind == MouseEventKind.Up:
      result = s.dragging
      s.dragging = false
      return
    if event.clickPosition.isSome and s.area.contains(pos):
      s.dragging = true
      if p+1 >= start and p < start+size:
        s.grab = p-start
        return true
      s.grab = size div 2
    elif event.mouse.kind != MouseEventKind.Drag or not s.dragging: return
    let travel = max(1,2*s.length-size)
    next = s.minimum+((p-s.grab)*(s.maximum-s.minimum)+travel div 2) div travel
  else: return
  s.value = clamp(next,s.minimum,s.maximum)
  true
