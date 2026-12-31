## Checkbox and RadioGroup: rendering, keys, clicks and disabled state.
import std/[unittest, options, strutils]

import canopy
import canopy/ui/controls/index
import ../support/interaction_support

type App = object
  fm: FocusManager
  box: CheckboxState
  radio: RadioGroupState
  across: RadioGroupState

let group = initRadioGroup(["Rounded", "Square", "Double"])
let row = initRadioGroup(["A", "B"], Direction.Horizontal)

proc draw(term: var Terminal[TestBackend], app: var App): CompletedFrame =
  term.drawInteractive(app.fm, frame):
    frame.renderControl(app.fm, initCheckbox("Reduced motion"), initRect(0, 0, 30, 1), app.box)
    frame.renderControl(app.fm, group, initRect(0, 1, 30, 3), app.radio)
    frame.renderControl(app.fm, row, initRect(0, 4, 30, 1), app.across)

proc dispatch(app: var App, event: Event): EventResult =
  let route = app.fm.route(event)
  result = app.box.handle(route)
  if not result.consumed: result = app.radio.handle(group, route)
  if not result.consumed: result = app.across.handle(row, route)
  if not result.consumed: result = app.fm.handleTraversal(route)

proc initApp(): App =
  App(fm: initFocusManager(), box: initCheckboxState(id("motion")),
    radio: initRadioGroupState(id("border")), across: initRadioGroupState(id("across")))

suite "checkbox":
  test "renders, toggles with space and click, emits checkbox.toggle":
    var term = initTerminal(initTestBackend(30, 5))
    var app = initApp()
    app.fm.focus(id("motion"))
    discard term.draw(app)
    check "[ ] Reduced motion" in term.backend.buffer.rowText(0)
    let r = app.dispatch(ch(" "))
    check r.consumed and r.changed and r.action == some(CheckboxToggle) and r.subject == "motion"
    check app.box.checked
    discard term.draw(app)
    check "[x] Reduced motion" in term.backend.buffer.rowText(0)
    discard app.dispatch(mouse(MouseEventKind.Down, 3, 0))
    let up = app.dispatch(mouse(MouseEventKind.Up, 3, 0))
    check up.action == some(CheckboxToggle) and not app.box.checked

  test "a release outside the checkbox does not toggle; disabled ignores input":
    var term = initTerminal(initTestBackend(30, 5))
    var app = initApp()
    discard term.draw(app)
    discard app.dispatch(mouse(MouseEventKind.Down, 3, 0))
    discard app.dispatch(mouse(MouseEventKind.Up, 3, 3))
    check not app.box.checked
    app.box.enabled = false
    app.fm.focus(id("motion"))
    discard term.draw(app)
    check not app.box.handle(app.fm.route(ch(" "))).consumed
    check not app.box.checked

suite "radio group":
  test "arrows, Home and End move the choice and emit radio.select":
    var term = initTerminal(initTestBackend(30, 5))
    var app = initApp()
    app.fm.focus(id("border"))
    discard term.draw(app)
    check "(•) Rounded" in term.backend.buffer.rowText(1)
    check "( ) Square" in term.backend.buffer.rowText(2)
    let r = app.dispatch(key(KeyCode.Down))
    check r.action == some(RadioSelect) and r.subject == "border" and r.changed
    check app.radio.selected == 1
    discard app.dispatch(key(KeyCode.Right))
    check app.radio.selected == 2
    let still = app.dispatch(key(KeyCode.Down))
    check still.consumed and not still.changed and still.action.isNone
    discard app.dispatch(key(KeyCode.Home))
    check app.radio.selected == 0
    discard app.dispatch(key(KeyCode.End))
    discard term.draw(app)
    check "(•) Double" in term.backend.buffer.rowText(3)

  test "a click chooses an option, vertical and horizontal":
    var term = initTerminal(initTestBackend(30, 5))
    var app = initApp()
    discard term.draw(app)
    discard app.dispatch(mouse(MouseEventKind.Down, 5, 2))
    check app.radio.selected == 1
    check app.fm.focused == some(id("border"))
    discard term.draw(app)
    let line = term.backend.buffer.rowText(4)
    check "(•) A" in line and "( ) B" in line
    let b = line.find("( ) B")
    discard app.dispatch(mouse(MouseEventKind.Down, b, 4))
    check app.across.selected == 1

  test "size covers the marker and every option":
    check group.size == (width: 2+4+7, height: 3)
    check row.size == (width: 2+5+2+5, height: 1)
