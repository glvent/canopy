## A small React-style layer over Canopy. Components are procedures that return an element
## tree, containers size to their content, and click handlers are routed by screen area.
##
## The tree is rebuilt every frame and painted into the normal `Buffer`, so Canopy's cell diff
## still decides what reaches the terminal. Nothing here is retained between frames except the
## clickable areas of the last frame and the focused key.
import std/strutils

import canopy
import canopy/runtime/terminal/input

type
  Handler* = proc() {.closure.}
  ElementKind {.pure.} = enum Text, Stack, Box, Spacer
  Element* = ref object
    style: Style
    grow: int ## 0 sizes to content; n > 0 takes n shares of the leftover space.
    key: string
    handler: Handler
    case kind: ElementKind
    of ElementKind.Text: lines: seq[Line]
    of ElementKind.Stack:
      direction: Direction
      gap: int
      children: seq[Element]
    of ElementKind.Box:
      title: string
      child: Element
    of ElementKind.Spacer: discard
  Target = object
    area: Rect
    key: string
    handler: Handler
  Ui* = object
    targets: seq[Target] ## Clickable areas from the last render, outermost first.
    focused: string ## Key of the focused target; empty for none.

proc text*(content: string, style = initStyle()): Element =
  result = Element(kind: ElementKind.Text, style: style)
  for line in content.split('\n'): result.lines.add(initLine(line))

proc text*(line: Line): Element = Element(kind: ElementKind.Text, lines: @[line])

proc row*(children: varargs[Element]): Element =
  Element(kind: ElementKind.Stack, direction: Direction.Horizontal, children: @children)

proc column*(children: varargs[Element]): Element =
  Element(kind: ElementKind.Stack, direction: Direction.Vertical, children: @children)

proc withGap*(e: Element, cells: int): Element =
  ## Space between the children of a row or column.
  if e.kind == ElementKind.Stack: e.gap = cells
  e

proc box*(child: Element, title = ""): Element =
  Element(kind: ElementKind.Box, title: title, child: child)

proc spacer*(): Element = Element(kind: ElementKind.Spacer, grow: 1)

proc grow*(e: Element, weight = 1): Element =
  e.grow = weight
  e

proc styled*(e: Element, style: Style): Element =
  e.style = style
  e

proc keyed*(e: Element, key: string): Element =
  ## Keeps keyboard focus on this element when elements before it appear or disappear.
  e.key = key
  e

proc onClick*(e: Element, handler: Handler): Element =
  e.handler = handler
  e

proc button*(label: string, handler: Handler): Element =
  text(" " & label & " ", initStyle().onDarkGray()).onClick(handler).keyed(label)

proc measure(e: Element): Size =
  ## Natural size of the content, before any growing.
  case e.kind
  of ElementKind.Text:
    var width = 0
    for line in e.lines: width = max(width, line.width)
    initSize(width, e.lines.len)
  of ElementKind.Stack:
    var main, cross = 0
    for child in e.children:
      let size = child.measure
      if e.direction == Direction.Horizontal:
        main += size.width
        cross = max(cross, size.height)
      else:
        main += size.height
        cross = max(cross, size.width)
    main += e.gap * max(0, e.children.len - 1)
    if e.direction == Direction.Horizontal: initSize(main, cross) else: initSize(cross, main)
  of ElementKind.Box:
    let inner = e.child.measure
    initSize(max(inner.width, initLine(e.title).width) + 2, inner.height + 2)
  of ElementKind.Spacer: initSize(0, 0)

proc paint(ui: var Ui, e: Element, area: Rect, buf: var Buffer) =
  let area = area.intersection(buf.area)
  if area.isEmpty: return
  buf.setStyle(area, e.style)
  var focused = false
  if e.handler != nil:
    # Registered before the children, so the innermost target is found last.
    let key = if e.key.len > 0: e.key else: "#" & $ui.targets.len
    ui.targets.add(Target(area: area, key: key, handler: e.handler))
    focused = key == ui.focused
  case e.kind
  of ElementKind.Text:
    for i, line in e.lines:
      if i >= area.height: break
      buf.setLine(area.x, area.y + i, line, area.width)
  of ElementKind.Stack:
    # Content sizes become Canopy layout constraints; growing children share what is left.
    var constraints: seq[Constraint]
    for child in e.children:
      let size = child.measure
      constraints.add(if child.grow > 0: fill(child.grow)
        elif e.direction == Direction.Horizontal: length(size.width)
        else: length(size.height))
    let areas = initLayout(e.direction, constraints).withSpacing(e.gap)
      .withFlex(Flex.Start).split(area)
    for i, child in e.children: ui.paint(child, areas[i], buf)
  of ElementKind.Box:
    let border = borderedBlock().withBorderType(BorderType.Rounded).withTitle(e.title)
      .withBorderStyle(if focused: initStyle().cyan() else: initStyle().darkGray())
    border.render(area, buf)
    ui.paint(e.child, border.inner(area), buf)
  of ElementKind.Spacer: discard
  if focused and e.kind != ElementKind.Box: buf.setStyle(area, initStyle().reversed())

proc render*(ui: var Ui, root: Element, area: Rect, buf: var Buffer) =
  ui.targets.setLen(0)
  ui.paint(root, area, buf)

proc focusIndex(ui: Ui): int =
  result = -1
  for i, target in ui.targets:
    if target.key == ui.focused: return i

proc handle*(ui: var Ui, event: Event): bool =
  ## Routes clicks to the innermost target under the pointer, and Tab, Shift+Tab, Enter and
  ## Space to the focused target. Returns true when the event was used.
  case event.kind
  of EventKind.Mouse:
    if event.mouse.kind != MouseEventKind.Down or event.mouse.button != some(MouseButton.Left):
      return false
    for i in countdown(ui.targets.high, 0):
      if ui.targets[i].area.contains(event.mouse.column, event.mouse.row):
        ui.focused = ui.targets[i].key
        ui.targets[i].handler()
        return true
  of EventKind.Key:
    if event.key.kind == KeyEventKind.Release or ui.targets.len == 0: return false
    let current = ui.focusIndex
    case event.key.code
    of KeyCode.Tab, KeyCode.BackTab:
      let back = event.key.code == KeyCode.BackTab or KeyModifier.Shift in event.key.modifiers
      let next = if current < 0: (if back: ui.targets.high else: 0)
        elif back: (current + ui.targets.len - 1) mod ui.targets.len
        else: (current + 1) mod ui.targets.len
      ui.focused = ui.targets[next].key
      return true
    of KeyCode.Enter:
      if current >= 0:
        ui.targets[current].handler()
        return true
    of KeyCode.Character:
      if event.key.text == " " and current >= 0:
        ui.targets[current].handler()
        return true
    else: discard
  else: discard