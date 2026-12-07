## Checkbox and radio group controls (Canopy extension).
##
## Both keep their value in application-owned state, like `ButtonState`. The focused control
## carries the theme marker, so focus is not shown by color alone.
import std/[options, strutils]

import ./common
export common

type
  CheckboxState* = object
    id*: ControlId
    checked*: bool
    enabled*: bool
    keymap*: Keymap ## Override layer searched before the application keymap.
    area*: Rect ## Rendered area, for pointer release checks.
  Checkbox* = object
    label*: string
    theme*: ControlTheme
  RadioGroupState* = object
    id*: ControlId
    selected*: int ## Index of the chosen option.
    enabled*: bool
    keymap*: Keymap
    area*: Rect ## Rendered area.
    optionAreas: seq[Rect]
  RadioGroup* = object
    options*: seq[string]
    direction*: Direction ## `Vertical` puts one option per row; `Horizontal` one row.
    theme*: ControlTheme

func initCheckboxState*(id: ControlId, checked = false, enabled = true): CheckboxState =
  CheckboxState(id: id, checked: checked, enabled: enabled)

func initCheckbox*(label: string, theme = defaultTheme()): Checkbox =
  Checkbox(label: label, theme: theme)

func width*(c: Checkbox): int =
  ## Cells the checkbox needs: the marker, `[x]` and a space, and the label.
  displayWidth(c.theme.marker)+4+displayWidth(c.label)

proc render*(c: Checkbox, area: Rect, buf: var Buffer, state: var CheckboxState,
    focused = false, hovered = false) =
  ## Renders `[x] label` or `[ ] label`, after the theme marker when focused.
  state.area = area
  if area.isEmpty: return
  var style = if not state.enabled: c.theme.disabled
    elif focused: c.theme.highlight else: c.theme.text
  if hovered and state.enabled: style = style.patch(c.theme.hovered)
  let marker = if focused: c.theme.marker else: spaces(displayWidth(c.theme.marker))
  let text = marker & (if state.checked: "[x] " else: "[ ] ") & c.label
  buf.writeClipped(area.x, area.y, clipText(text, area.width), area.width, style)

proc renderControl*(frame: var Frame, fm: var FocusManager, c: Checkbox, area: Rect,
    state: var CheckboxState) =
  fm.register(state.id, area, state.enabled)
  c.render(area, frame.buffer[], state, fm.isFocused(state.id), fm.hovered(state.id))

proc handle*(state: var CheckboxState, route: Route,
    keymap: Keymap = standardKeymap): EventResult =
  ## Space, or a left click released over the checkbox, toggles it and emits
  ## `checkbox.toggle` with the checkbox ID as subject.
  if not route.targets(state.id) or not state.enabled: return
  let event = route.event
  case event.kind
  of EventKind.Key:
    if not event.isPress: return
    if resolve([state.keymap, keymap], [CheckboxContext], event) == some(CheckboxToggle):
      state.checked = not state.checked
      return emitted(CheckboxToggle, $state.id, changed = true)
  of EventKind.Mouse:
    if event.mouse.button == some(MouseButton.Left):
      if event.mouse.kind == MouseEventKind.Up and state.area.contains(event.mousePosition):
        state.checked = not state.checked
        return emitted(CheckboxToggle, $state.id, changed = true)
      if event.mouse.kind == MouseEventKind.Down: return consumed()
  else: discard

# Radio group.

func initRadioGroupState*(id: ControlId, selected = 0, enabled = true): RadioGroupState =
  RadioGroupState(id: id, selected: selected, enabled: enabled)

func initRadioGroup*(options: openArray[string], direction = Direction.Vertical,
    theme = defaultTheme()): RadioGroup =
  RadioGroup(options: @options, direction: direction, theme: theme)

func optionText(g: RadioGroup, i: int, selected: bool): string =
  (if selected: "(•) " else: "( ) ") & g.options[i]

func size*(g: RadioGroup): tuple[width, height: int] =
  ## Cells the group needs in its direction, including the marker.
  let marker = displayWidth(g.theme.marker)
  case g.direction
  of Direction.Vertical:
    for i in 0..g.options.high:
      result.width = max(result.width, marker+displayWidth(g.optionText(i, false)))
    result.height = g.options.len
  of Direction.Horizontal:
    result.width = marker
    for i in 0..g.options.high:
      result.width += displayWidth(g.optionText(i, false))+(if i > 0: 2 else: 0)
    result.height = min(1, g.options.len)

proc render*(g: RadioGroup, area: Rect, buf: var Buffer, state: var RadioGroupState,
    focused = false) =
  ## Renders `(•) chosen` and `( ) other` options. When focused, the chosen option is
  ## highlighted and, vertically, carries the theme marker; horizontally the marker leads the row.
  state.area = area
  state.optionAreas.setLen(0)
  if g.options.len > 0: state.selected = clamp(state.selected, 0, g.options.high)
  let visible = area.intersection(buf.area)
  if visible.isEmpty: return
  let base = if state.enabled: g.theme.text else: g.theme.disabled
  let markerWidth = displayWidth(g.theme.marker)
  var x = area.x
  var y = area.y
  if g.direction == Direction.Horizontal:
    let marker = if focused: g.theme.marker else: spaces(markerWidth)
    x += buf.writeClipped(x, y, marker, area.right-x, base)
  for i in 0..g.options.high:
    let chosen = i == state.selected
    let style = if chosen and focused and state.enabled: base.patch(g.theme.highlight) else: base
    let text = g.optionText(i, chosen)
    case g.direction
    of Direction.Vertical:
      if y >= area.bottom: break
      let marker = if chosen and focused: g.theme.marker else: spaces(markerWidth)
      let used = buf.writeClipped(area.x, y, marker, area.width, base)
      buf.writeClipped(area.x+used, y, clipText(text, area.width-used), area.width-used, style)
      state.optionAreas.add initRect(area.x, y, area.width, 1)
      inc y
    of Direction.Horizontal:
      if i > 0: x += 2
      if x >= area.right: break
      let w = min(displayWidth(text), area.right-x)
      buf.writeClipped(x, y, clipText(text, w), w, style)
      state.optionAreas.add initRect(x, y, w, 1)
      x += w

proc renderControl*(frame: var Frame, fm: var FocusManager, g: RadioGroup, area: Rect,
    state: var RadioGroupState) =
  fm.register(state.id, area, state.enabled)
  g.render(area, frame.buffer[], state, fm.isFocused(state.id))

proc handle*(state: var RadioGroupState, g: RadioGroup, route: Route,
    keymap: Keymap = standardKeymap): EventResult =
  ## Up/Down, Left/Right, Home and End move the choice; a left press on an option chooses it.
  ## A change emits `radio.select` with the group ID as subject.
  if not route.targets(state.id) or not state.enabled or g.options.len == 0: return
  let before = state.selected
  let event = route.event
  case event.kind
  of EventKind.Key:
    if not event.isPress: return
    let action = resolve([state.keymap, keymap], [RadioContext, ListContext], event)
    if action.isNone: return
    let a = action.get
    if a == ListPrevious: state.selected = max(0, state.selected-1)
    elif a == ListNext: state.selected = min(g.options.high, state.selected+1)
    elif a == ListFirst: state.selected = 0
    elif a == ListLast: state.selected = g.options.high
    else: return
  of EventKind.Mouse:
    if event.mouse.kind != MouseEventKind.Down or event.mouse.button != some(MouseButton.Left):
      return
    var hit = -1
    for i, r in state.optionAreas:
      if r.contains(event.mousePosition): hit = i
    if hit < 0: return consumed(false)
    state.selected = hit
  else: return
  if state.selected != before: emitted(RadioSelect, $state.id, changed = true)
  else: consumed(false)
