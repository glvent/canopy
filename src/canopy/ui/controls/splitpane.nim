## Resizable split pane (Canopy extension).
##
## `SplitPaneState` keeps the size of the first pane in cells. `renderControl` draws a divider
## between the two panes, registers it as a focusable control and returns the two pane areas;
## the application renders into them. The arrow keys move the focused divider by `step`, and
## dragging it with the left button moves it with the pointer.
import std/options

import ./common
export common

type
  SplitPaneState* = object
    id*: ControlId
    direction*: Direction
      ## `Horizontal` puts the panes side by side with a vertical divider; `Vertical` stacks them.
    position*: int ## Cells of the first pane; clamped to the minimums when rendered.
    minFirst*, minSecond*: int ## Smallest size of each pane in cells.
    step*: int ## Cells one key press moves the divider.
    enabled*: bool
    keymap*: Keymap ## Override layer searched before the application keymap.
    dragging*: bool ## The left button pressed the divider and has not been released.
    area*: Rect ## The whole split area last rendered.
  SplitPane* = object
    theme*: ControlTheme

func initSplitPaneState*(id: ControlId, direction = Direction.Horizontal, position = 20,
    minFirst = 1, minSecond = 1, step = 2, enabled = true): SplitPaneState =
  SplitPaneState(id: id, direction: direction, position: position, minFirst: max(0, minFirst),
    minSecond: max(0, minSecond), step: max(1, step), enabled: enabled)

func initSplitPane*(theme = defaultTheme()): SplitPane =
  SplitPane(theme: theme)

func span(s: SplitPaneState, area: Rect): int =
  if s.direction == Direction.Horizontal: area.width else: area.height

func clamped(s: SplitPaneState, area: Rect, position: int): int =
  ## `position` kept between the minimums; when both do not fit, the first pane wins.
  let total = s.span(area) - 1
  if total <= 0: return 0
  min(max(position, min(s.minFirst, total)), max(min(s.minFirst, total), total - s.minSecond))

func panes*(s: SplitPaneState, area: Rect): array[2, Rect] =
  ## The first and second pane areas, with the position clamped to the minimums.
  let p = s.clamped(area, s.position)
  if s.span(area) <= 0: return [area, initRect(area.x, area.y, 0, 0)]
  if s.direction == Direction.Horizontal:
    [initRect(area.x, area.y, p, area.height),
      initRect(area.x+p+1, area.y, max(0, area.width-p-1), area.height)]
  else:
    [initRect(area.x, area.y, area.width, p),
      initRect(area.x, area.y+p+1, area.width, max(0, area.height-p-1))]

func divider*(s: SplitPaneState, area: Rect): Rect =
  ## The divider's cells.
  let p = s.clamped(area, s.position)
  if s.span(area) <= 0: return initRect(area.x, area.y, 0, 0)
  if s.direction == Direction.Horizontal: initRect(area.x+p, area.y, 1, area.height)
  else: initRect(area.x, area.y+p, area.width, 1)

proc renderControl*(frame: var Frame, fm: var FocusManager, w: SplitPane, area: Rect,
    state: var SplitPaneState): array[2, Rect] {.discardable.} =
  ## Clamps `position`, draws and registers the divider and returns the two pane areas. The
  ## divider is heavy (`┃` or `━`) in the focused border style while focused or dragged.
  state.area = area
  state.position = state.clamped(area, state.position)
  let d = state.divider(area)
  fm.register(state.id, d, state.enabled)
  let active = state.enabled and (state.dragging or fm.isFocused(state.id))
  let style = if not state.enabled: w.theme.disabled
    elif active: w.theme.focusedBorder else: w.theme.border
  let glyph = if state.direction == Direction.Horizontal: (if active: "┃" else: "│")
    else: (if active: "━" else: "─")
  let visible = d.intersection(frame.buffer[].area)
  for y in visible.y..<visible.bottom:
    for x in visible.x..<visible.right:
      frame.buffer[][x, y].setSymbol(glyph)
      frame.buffer[][x, y].setStyle(style)
  state.panes(area)

proc moveTo(state: var SplitPaneState, position: int): EventResult =
  let next = state.clamped(state.area, position)
  if next == state.position: return consumed(false)
  state.position = next
  EventResult(consumed: true, redraw: true, changed: true)

proc handle*(state: var SplitPaneState, route: Route,
    keymap: Keymap = standardKeymap): EventResult =
  ## Left or Up shrinks the first pane by `step` and Right or Down grows it; a left press on the
  ## divider starts a drag that follows the pointer until release. A move returns `changed`
  ## with no action.
  if not route.targets(state.id) or not state.enabled:
    if route.event.kind == EventKind.Mouse and route.event.mouse.kind == MouseEventKind.Up:
      state.dragging = false
    return
  let event = route.event
  case event.kind
  of EventKind.Key:
    if not event.isPress: return
    let action = resolve([state.keymap, keymap], [SplitContext], event)
    if action == some(SplitShrink): return state.moveTo(state.position - state.step)
    if action == some(SplitGrow): return state.moveTo(state.position + state.step)
  of EventKind.Mouse:
    # Legacy X10 mouse reports carry no button on release, so any release ends a drag.
    if event.mouse.kind == MouseEventKind.Up and state.dragging:
      state.dragging = false
      return consumed()
    if event.mouse.button != some(MouseButton.Left): return
    let at = event.mousePosition
    case event.mouse.kind
    of MouseEventKind.Down:
      state.dragging = true
      return consumed()
    of MouseEventKind.Drag:
      if not state.dragging: return
      let offset = if state.direction == Direction.Horizontal: at.x - state.area.x
        else: at.y - state.area.y
      result = state.moveTo(offset)
      result.consumed = true
    else: discard
  else: discard
