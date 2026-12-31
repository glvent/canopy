## Popup and context menu (Canopy extension).
##
## A menu is a modal list of `Command` values from `palette`. `open` places it below an anchor
## rectangle, such as a button, and above it when there is no room below; `openAt` places it at
## a point, for context menus. Enter, Space or a click on an enabled item closes the menu and
## returns the item's action with its ID as subject; Escape or a press outside returns
## `menu.dismiss`. Focus returns to the control focused before opening.
import std/[options, strutils]

import "../widgets/block"
import ../widgets/scroll
import ./[common, palette]
export common, palette

type
  MenuState* = object
    id*: ControlId
    items*: seq[Command]
    selected*: int ## Index into `items` of the highlighted item.
    offset*: int ## First visible item when the menu scrolls.
    keymap*: Keymap
    isOpen: bool
    anchor: Rect
    area: Rect ## Item rows of the last render.
    pressSeen: bool ## A press landed inside since opening, so a release may activate.
  Menu* = object
    theme*: ControlTheme
    maxRows*: int ## Item rows shown at most. Default 12.

func initMenuState*(id: ControlId, items: openArray[Command] = []): MenuState =
  MenuState(id: id, items: @items)

func initMenu*(theme = defaultTheme()): Menu = Menu(theme: theme, maxRows: 12)

func isOpen*(s: MenuState): bool = s.isOpen
func listId*(s: MenuState): ControlId = s.id.child("list")

func enabledFrom(s: MenuState, start, step: int): int =
  ## The first enabled item from `start` in direction `step`, or -1.
  var i = start
  while i in 0..s.items.high:
    if s.items[i].enabled: return i
    i += step
  -1

proc open*(s: var MenuState, fm: var FocusManager, anchor: Rect) =
  ## Opens the menu as the top modal, below `anchor` or above it when there is no room below,
  ## with the first enabled item highlighted.
  s.isOpen = true
  s.anchor = anchor
  s.offset = 0
  s.pressSeen = false
  s.selected = max(0, s.enabledFrom(0, 1))
  fm.openModal(s.id, some(s.listId))

proc openAt*(s: var MenuState, fm: var FocusManager, position: Position) =
  ## Opens the menu with its top-left corner at `position`, for context menus.
  s.open(fm, initRect(position.x, position.y-1, 0, 1))

proc close*(s: var MenuState, fm: var FocusManager) =
  s.isOpen = false
  fm.closeModal(s.id)

func contentWidth(m: Menu, s: MenuState): int =
  for c in s.items:
    var w = displayWidth(m.theme.marker)+displayWidth(c.label)
    if c.shortcut.len > 0: w += 2+displayWidth(c.shortcut)
    result = max(result, w)

func popupArea*(m: Menu, s: MenuState, bounds: Rect): Rect =
  ## The bordered popup within `bounds`: below the anchor when it fits, otherwise above it
  ## when there is more room there, shifted left to stay inside `bounds`.
  let rows = max(1, min(s.items.len, m.maxRows))
  let width = min(bounds.width, m.contentWidth(s)+3)
  let below = bounds.bottom-s.anchor.bottom
  let above = s.anchor.y-bounds.y
  var height = rows+2
  var y = s.anchor.bottom
  if height > below and above > below:
    height = min(height, above)
    y = s.anchor.y-height
  else:
    height = min(height, below)
  let x = clamp(s.anchor.x, bounds.x, max(bounds.x, bounds.right-width))
  initRect(x, y, width, max(0, height))

proc renderControl*(frame: var Frame, fm: var FocusManager, m: Menu, bounds: Rect,
    state: var MenuState) =
  ## Renders the open menu within `bounds` inside its modal scope; does nothing when closed.
  ## Render it after everything it covers.
  if not state.isOpen: return
  var buf = addr frame.buffer[]
  let popup = m.popupArea(state, bounds)
  buf[].clearArea(popup)
  let outline = borderedBlock().withBorderType(BorderType.Rounded)
    .withBorderStyle(m.theme.focusedBorder)
  outline.render(popup, buf[])
  let rows = outline.inner(popup)
  state.area = rows
  fm.withScope(state.id, popup, true):
    fm.register(state.listId, rows, tabStop = false)
    if state.items.len > 0: state.selected = clamp(state.selected, 0, state.items.high)
    var scroll = ScrollState(offset: state.offset, contentLength: state.items.len,
      viewportLength: rows.height)
    scroll.reveal(state.selected, 1)
    state.offset = scroll.offset
    for row in 0..<rows.height:
      let i = state.offset+row
      if i >= state.items.len: break
      let c = state.items[i]
      let y = rows.y+row
      let selected = i == state.selected
      var base = if c.enabled: m.theme.text else: m.theme.disabled
      if selected and c.enabled: base = base.patch(m.theme.highlight)
      buf[].setStyle(initRect(rows.x, y, rows.width, 1), base)
      let marker = if selected: m.theme.marker else: spaces(displayWidth(m.theme.marker))
      let used = buf[].writeClipped(rows.x, y, marker, rows.width, base)
      let hintWidth = if c.shortcut.len > 0: displayWidth(c.shortcut)+2 else: 0
      let labelWidth = max(0, rows.width-used-hintWidth)
      buf[].writeClipped(rows.x+used, y, clipText(c.label, labelWidth), labelWidth, base)
      if hintWidth > 0 and used+hintWidth <= rows.width:
        buf[].writeClipped(rows.right-hintWidth+2, y, c.shortcut, hintWidth-2,
          base.patch(m.theme.shortcut))

proc activate(s: var MenuState, fm: var FocusManager): EventResult =
  if s.selected notin 0..s.items.high or not s.items[s.selected].enabled: return consumed(false)
  let c = s.items[s.selected]
  s.close(fm)
  emitted(c.action, $c.id)

func itemAt(s: MenuState, p: Position): int =
  if not s.area.contains(p): return -1
  let i = s.offset+p.y-s.area.y
  if i in 0..s.items.high: i else: -1

proc handle*(state: var MenuState, fm: var FocusManager, route: Route,
    keymap: Keymap = standardKeymap): EventResult =
  ## While open, the menu owns every event. Up/Down/Home/End move over enabled items;
  ## Enter, Space or a release over an enabled item after a press inside activates it; Escape
  ## or a press outside dismisses.
  if not state.isOpen or route.modal != some(state.id): return
  let event = route.event
  case event.kind
  of EventKind.Mouse:
    let m = event.mouse
    let p = event.mousePosition
    if not route.insideModal:
      if m.kind == MouseEventKind.Down:
        state.close(fm)
        return emitted(MenuDismiss, $state.id)
      return consumed(false)
    let i = state.itemAt(p)
    case m.kind
    of MouseEventKind.ScrollUp:
      let prev = state.enabledFrom(state.selected-1, -1)
      if prev >= 0: state.selected = prev
      return consumed()
    of MouseEventKind.ScrollDown:
      let next = state.enabledFrom(state.selected+1, 1)
      if next >= 0: state.selected = next
      return consumed()
    of MouseEventKind.Moved, MouseEventKind.Drag:
      if i >= 0 and state.items[i].enabled and i != state.selected:
        state.selected = i
        return consumed()
      return consumed(false)
    of MouseEventKind.Down:
      # Only a left click picks an item; other buttons still count as a press inside the menu.
      state.pressSeen = event.mouse.button == some(MouseButton.Left)
      if i >= 0 and state.items[i].enabled: state.selected = i
      return consumed()
    of MouseEventKind.Up:
      if state.pressSeen and event.mouse.button == some(MouseButton.Left) and i >= 0 and
          state.items[i].enabled:
        state.selected = i
        return state.activate(fm)
      return consumed(false)
    of MouseEventKind.ScrollLeft, MouseEventKind.ScrollRight: return consumed(false)
  of EventKind.Key:
    if not event.isPress: return consumed(false)
    let action = resolve([state.keymap, keymap], [MenuContext, ListContext], event)
    if action.isNone: return consumed(false)
    let a = action.get
    if a == MenuDismiss:
      state.close(fm)
      return emitted(MenuDismiss, $state.id)
    if a == ListActivate: return state.activate(fm)
    let before = state.selected
    var next = -1
    if a == ListPrevious: next = state.enabledFrom(state.selected-1, -1)
    elif a == ListNext: next = state.enabledFrom(state.selected+1, 1)
    elif a == ListFirst: next = state.enabledFrom(0, 1)
    elif a == ListLast: next = state.enabledFrom(state.items.high, -1)
    elif a == ListPageUp: next = state.enabledFrom(max(0, state.selected-state.area.height), 1)
    elif a == ListPageDown:
      next = state.enabledFrom(min(state.items.high, state.selected+state.area.height), -1)
    if next >= 0: state.selected = next
    return consumed(before != state.selected)
  of EventKind.Paste: return consumed(false)
  else: discard
