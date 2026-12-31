## Menu and Select: placement, keys, pointer activation, dismissal and focus return.
import std/[unittest, options, strutils]

import canopy
import canopy/ui/controls/index
import ../support/interaction_support

let items = @[command("open", "Open", actionId("file.open"), shortcut = "Ctrl+O"),
  command("gone", "Delete", actionId("file.delete"), enabled = false),
  command("save", "Save", actionId("file.save"))]

type App = object
  fm: FocusManager
  ok: ButtonState
  menu: MenuState
  choice: SelectState

let select = initSelect(["Rounded", "Square", "Double"])

proc draw(term: var Terminal[TestBackend], app: var App): CompletedFrame =
  term.drawInteractive(app.fm, frame):
    frame.renderControl(app.fm, initButton("OK"), initRect(0, 0, 8, 1), app.ok)
    frame.renderControl(app.fm, select, initRect(10, 0, 12, 1), app.choice)
    frame.renderControl(app.fm, initMenu(), frame.area, app.menu)
    frame.renderDropdown(app.fm, select, frame.area, app.choice)

proc dispatch(app: var App, event: Event): EventResult =
  let route = app.fm.route(event)
  result = app.menu.handle(app.fm, route)
  if not result.consumed: result = app.choice.handle(select, app.fm, route)
  if not result.consumed and route.allowsApplication: result = app.ok.handle(route)
  if not result.consumed: result = app.fm.handleTraversal(route)

proc initApp(): App =
  App(fm: initFocusManager(), ok: initButtonState(id("ok")),
    menu: initMenuState(id("menu"), items), choice: initSelectState(id("border")))

proc screen(term: Terminal[TestBackend]): string = term.backend.buffer.rows.join("\n")

suite "menu":
  test "opens below the anchor, skips disabled items and activates with Enter":
    var term = initTerminal(initTestBackend(30, 10))
    var app = initApp()
    discard term.draw(app)
    app.fm.focus(id("ok"))
    app.menu.open(app.fm, initRect(0, 0, 8, 1))
    discard term.draw(app)
    check app.menu.isOpen
    check app.fm.focused == some(app.menu.listId)
    let p = term.backend.buffer.findText("Open")
    check p == some(initPosition(3, 2))
    check "Ctrl+O" in term.backend.buffer.rowText(2)
    discard app.dispatch(key(KeyCode.Down))
    check app.menu.selected == 2
    discard app.dispatch(key(KeyCode.Up))
    check app.menu.selected == 0
    discard app.dispatch(key(KeyCode.End))
    let r = app.dispatch(key(KeyCode.Enter))
    check r.action == some(actionId("file.save")) and r.subject == "save"
    check not app.menu.isOpen
    check app.fm.focused == some(id("ok"))

  test "Escape and a press outside dismiss; Tab stays inside":
    var term = initTerminal(initTestBackend(30, 10))
    var app = initApp()
    discard term.draw(app)
    app.menu.openAt(app.fm, initPosition(5, 5))
    discard term.draw(app)
    check app.dispatch(key(KeyCode.Tab)).consumed
    check app.menu.isOpen
    let esc = app.dispatch(key(KeyCode.Escape))
    check esc.action == some(MenuDismiss) and not app.menu.isOpen
    app.menu.openAt(app.fm, initPosition(5, 5))
    discard term.draw(app)
    let outside = app.dispatch(mouse(MouseEventKind.Down, 0, 9))
    check outside.action == some(MenuDismiss) and not app.menu.isOpen

  test "a context menu's own release does not activate; press then release does":
    var term = initTerminal(initTestBackend(30, 10))
    var app = initApp()
    discard term.draw(app)
    discard app.dispatch(mouse(MouseEventKind.Down, 2, 3, some(MouseButton.Right)))
    app.menu.openAt(app.fm, initPosition(2, 3))
    discard term.draw(app)
    let rows = initMenu().popupArea(app.menu, term.backend.buffer.area)
    check rows.y == 3 and rows.x == 2
    let r = app.dispatch(mouse(MouseEventKind.Up, 4, 4, some(MouseButton.Right)))
    check r.action.isNone and app.menu.isOpen
    discard app.dispatch(mouse(MouseEventKind.Moved, 4, 6, none(MouseButton)))
    check app.menu.selected == 2
    discard app.dispatch(mouse(MouseEventKind.Down, 4, 5))
    check app.menu.selected == 2 # disabled item is not selectable
    discard app.dispatch(mouse(MouseEventKind.Down, 4, 6, some(MouseButton.Right)))
    let right = app.dispatch(mouse(MouseEventKind.Up, 4, 6, some(MouseButton.Right)))
    check right.action.isNone and app.menu.isOpen
    discard app.dispatch(mouse(MouseEventKind.Down, 4, 6))
    let up = app.dispatch(mouse(MouseEventKind.Up, 4, 6))
    check up.action == some(actionId("file.save"))

  test "opens above the anchor near the bottom and shifts left at the right edge":
    var term = initTerminal(initTestBackend(30, 10))
    var app = initApp()
    discard term.draw(app)
    app.menu.open(app.fm, initRect(25, 8, 5, 1))
    let popup = initMenu().popupArea(app.menu, term.backend.buffer.area)
    check popup.bottom == 8
    check popup.right <= 30 and popup.height == 5

suite "select":
  test "keys change the value while closed; Enter opens and chooses":
    var term = initTerminal(initTestBackend(30, 10))
    var app = initApp()
    app.fm.focus(id("border"))
    discard term.draw(app)
    check "Rounded" in term.backend.buffer.rowText(0) and "▾" in term.backend.buffer.rowText(0)
    let r = app.dispatch(key(KeyCode.Down))
    check r.action == some(SelectChoose) and r.subject == "border" and r.changed
    check app.choice.selected == 1
    discard app.dispatch(key(KeyCode.Enter))
    check app.choice.isOpen
    discard term.draw(app)
    check term.backend.buffer.findText("Double").isSome
    discard app.dispatch(key(KeyCode.Down))
    let chosen = app.dispatch(key(KeyCode.Enter))
    check chosen.action == some(SelectChoose) and chosen.changed
    check app.choice.selected == 2 and not app.choice.isOpen
    check app.fm.focused == some(id("border"))

  test "a click opens; a click on an option chooses it; choosing the same is unchanged":
    var term = initTerminal(initTestBackend(30, 10))
    var app = initApp()
    discard term.draw(app)
    discard app.dispatch(mouse(MouseEventKind.Down, 12, 0))
    check app.choice.isOpen
    discard app.dispatch(mouse(MouseEventKind.Up, 12, 0))
    check app.choice.isOpen
    discard term.draw(app)
    let square = term.backend.buffer.findText("Square").get
    discard app.dispatch(mouse(MouseEventKind.Down, square.x, square.y))
    let r = app.dispatch(mouse(MouseEventKind.Up, square.x, square.y))
    check r.action == some(SelectChoose) and r.changed and app.choice.selected == 1
    discard term.draw(app)
    discard app.dispatch(key(KeyCode.Enter))
    let same = app.dispatch(key(KeyCode.Enter))
    check same.action == some(SelectChoose) and not same.changed
