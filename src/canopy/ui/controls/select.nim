## Dropdown select (Canopy extension).
##
## A one-line control showing the chosen option, `label ▾`, that opens a `Menu` of the options.
## Render the dropdown with `renderDropdown` after everything it may cover.
import std/[options, strutils]

import ./[common, menu]
export common, menu

type
  SelectState* = object
    id*: ControlId
    selected*: int ## Index of the chosen option.
    enabled*: bool
    keymap*: Keymap
    area*: Rect ## Rendered area; the dropdown opens below it.
    menu*: MenuState ## ID `<select>/menu`.
  Select* = object
    options*: seq[string]
    theme*: ControlTheme

func initSelectState*(id: ControlId, selected = 0, enabled = true): SelectState =
  SelectState(id: id, selected: selected, enabled: enabled,
    menu: initMenuState(id.child("menu")))

func initSelect*(options: openArray[string], theme = defaultTheme()): Select =
  Select(options: @options, theme: theme)

func width*(w: Select): int =
  ## Cells the closed select needs for its longest option: the marker, the label, a space and `▾`.
  for o in w.options: result = max(result, displayWidth(o))
  result += displayWidth(w.theme.marker)+2

func isOpen*(s: SelectState): bool = s.menu.isOpen

proc open*(s: var SelectState, w: Select, fm: var FocusManager) =
  ## Opens the dropdown below the select with the chosen option highlighted.
  s.menu.items.setLen(0)
  for i, o in w.options: s.menu.items.add command($i, o, SelectChoose)
  s.menu.open(fm, s.area)
  if w.options.len > 0: s.menu.selected = clamp(s.selected, 0, w.options.high)

proc close*(s: var SelectState, fm: var FocusManager) =
  if s.menu.isOpen: s.menu.close(fm)

proc render*(w: Select, area: Rect, buf: var Buffer, state: var SelectState,
    focused = false, hovered = false) =
  ## Renders the chosen option and `▾`, after the theme marker when focused.
  state.area = area
  if area.isEmpty: return
  if w.options.len > 0: state.selected = clamp(state.selected, 0, w.options.high)
  var style = if not state.enabled: w.theme.disabled
    elif focused or state.menu.isOpen: w.theme.highlight else: w.theme.text
  if hovered and state.enabled: style = style.patch(w.theme.hovered)
  buf.setStyle(area.intersection(initRect(area.x, area.y, area.width, 1)), style)
  let marker = if focused: w.theme.marker else: spaces(displayWidth(w.theme.marker))
  let used = buf.writeClipped(area.x, area.y, marker, area.width, style)
  let label = if w.options.len > 0: w.options[state.selected] else: ""
  let room = max(0, area.width-used-2)
  buf.writeClipped(area.x+used, area.y, clipText(label, room), room, style)
  if area.width-used >= 2: buf.writeClipped(area.right-1, area.y, "▾", 1, style)

proc renderControl*(frame: var Frame, fm: var FocusManager, w: Select, area: Rect,
    state: var SelectState) =
  fm.register(state.id, area, state.enabled)
  w.render(area, frame.buffer[], state, fm.isFocused(state.id), fm.hovered(state.id))

proc renderDropdown*(frame: var Frame, fm: var FocusManager, w: Select, bounds: Rect,
    state: var SelectState) =
  ## Renders the open dropdown within `bounds`; does nothing when closed.
  frame.renderControl(fm, initMenu(w.theme), bounds, state.menu)

proc handle*(state: var SelectState, w: Select, fm: var FocusManager, route: Route,
    keymap: Keymap = standardKeymap): EventResult =
  ## Closed: Enter, Space, Alt+Down or a left press opens the dropdown, and Up/Down/Home/End
  ## change the value directly. Open: the dropdown handles events, and choosing an option
  ## closes it. A choice returns `select.choose` with the select ID as subject, `changed`
  ## when the value differs.
  if state.menu.isOpen:
    result = state.menu.handle(fm, route, keymap)
    if result.action == some(SelectChoose):
      let i = parseInt(result.subject)
      let changed = i != state.selected
      state.selected = i
      return emitted(SelectChoose, $state.id, changed)
    if result.action == some(MenuDismiss): return consumed()
    return
  if not route.targets(state.id) or not state.enabled or w.options.len == 0: return
  let event = route.event
  let before = state.selected
  case event.kind
  of EventKind.Key:
    if not event.isPress: return
    let action = resolve([state.keymap, keymap], [SelectContext, ListContext], event)
    if action.isNone: return
    let a = action.get
    if a == SelectOpen:
      state.open(w, fm)
      return consumed()
    elif a == ListPrevious: state.selected = max(0, state.selected-1)
    elif a == ListNext: state.selected = min(w.options.high, state.selected+1)
    elif a == ListFirst: state.selected = 0
    elif a == ListLast: state.selected = w.options.high
    else: return
  of EventKind.Mouse:
    if event.mouse.kind == MouseEventKind.Down and event.mouse.button == some(MouseButton.Left):
      state.open(w, fm)
      return consumed()
    return
  else: return
  if state.selected != before: emitted(SelectChoose, $state.id, changed = true)
  else: consumed(false)
