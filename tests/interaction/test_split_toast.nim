## SplitPane: pane areas, clamping, keys and dragging. ToastQueue: limit, expiry, deadline and
## rendering.
import std/[unittest, options, strutils, monotimes, times]

import canopy
import canopy/ui/controls/index
import ../support/interaction_support

type App = object
  fm: FocusManager
  split: SplitPaneState
  panes: array[2, Rect]

proc draw(term: var Terminal[TestBackend], app: var App): CompletedFrame =
  term.drawInteractive(app.fm, frame):
    app.panes = frame.renderControl(app.fm, initSplitPane(), frame.area, app.split)

proc dispatch(app: var App, event: Event): EventResult =
  let route = app.fm.route(event)
  result = app.split.handle(route)
  if not result.consumed: result = app.fm.handleTraversal(route)

suite "split pane":
  test "panes sit either side of the divider and positions are clamped":
    var s = initSplitPaneState(id("split"), position = 4, minFirst = 3, minSecond = 5)
    let area = initRect(0, 0, 20, 4)
    check s.panes(area) == [initRect(0, 0, 4, 4), initRect(5, 0, 15, 4)]
    check s.divider(area) == initRect(4, 0, 1, 4)
    s.position = 0
    check s.panes(area)[0].width == 3
    s.position = 99
    check s.panes(area)[1].width == 5
    var v = initSplitPaneState(id("v"), Direction.Vertical, position = 2)
    check v.panes(initRect(0, 0, 10, 6)) == [initRect(0, 0, 10, 2), initRect(0, 3, 10, 3)]
    check v.panes(initRect(0, 0, 10, 0))[1].height == 0

  test "renders the divider and moves it with arrow keys":
    var term = initTerminal(initTestBackend(20, 3))
    var app = App(fm: initFocusManager(), split: initSplitPaneState(id("split"), position = 8))
    discard term.draw(app)
    check term.backend.buffer[8, 0].symbol == "│"
    check app.panes[1] == initRect(9, 0, 11, 3)
    app.fm.focus(id("split"))
    discard term.draw(app)
    check term.backend.buffer[8, 1].symbol == "┃"
    let r = app.dispatch(key(KeyCode.Left))
    check r.consumed and r.changed and r.action.isNone
    check app.split.position == 6
    check app.dispatch(key(KeyCode.Right)).changed and app.split.position == 8
    app.split.position = 18
    discard term.draw(app)
    check app.split.position == 18
    let atEnd = app.dispatch(key(KeyCode.Right))
    check not atEnd.changed and app.split.position == 18

  test "dragging the divider follows the pointer until release":
    var term = initTerminal(initTestBackend(20, 3))
    var app = App(fm: initFocusManager(), split: initSplitPaneState(id("split"), position = 8))
    discard term.draw(app)
    check app.dispatch(mouse(MouseEventKind.Down, 8, 1)).consumed
    check app.split.dragging
    discard term.draw(app)
    check term.backend.buffer[8, 1].symbol == "┃"
    let moved = app.dispatch(mouse(MouseEventKind.Drag, 12, 1))
    check moved.changed and app.split.position == 12
    discard term.draw(app)
    discard app.dispatch(mouse(MouseEventKind.Up, 12, 1))
    check not app.split.dragging
    check app.split.position == 12
    # A legacy release with no button still ends the drag.
    discard app.dispatch(mouse(MouseEventKind.Down, 12, 1))
    check app.dispatch(mouse(MouseEventKind.Up, 12, 1, none(MouseButton))).consumed
    check not app.split.dragging

  test "a disabled split ignores input":
    var term = initTerminal(initTestBackend(20, 3))
    var app = App(fm: initFocusManager(),
      split: initSplitPaneState(id("split"), position = 8, enabled = false))
    discard term.draw(app)
    check not app.dispatch(mouse(MouseEventKind.Down, 8, 1)).consumed
    check not app.split.dragging

suite "toast":
  test "push keeps the newest past the limit and prune drops expired toasts":
    let t0 = getMonoTime()
    var q = initToastQueue(limit = 2)
    q.push("one", t0, 100)
    q.push("two", t0, 300)
    q.push("three", t0, 200)
    check q.len == 2 and q.items[0].text == "two"
    check q.msLeft(t0) == 201
    check not q.prune(t0 + initDuration(milliseconds = 199))
    check q.prune(t0 + initDuration(milliseconds = 200))
    check q.len == 1 and q.items[0].text == "two"
    check q.msLeft(t0 + initDuration(milliseconds = 300)) == 0
    q.prune(t0 + initDuration(milliseconds = 300))
    check q.msLeft(t0) == -1

  test "render stacks toasts at the bottom right, newest last":
    let t0 = getMonoTime()
    var q = initToastQueue()
    q.push("Saved", t0)
    q.push("Copied to clipboard", t0)
    var buf = initBuffer(initRect(0, 0, 30, 4))
    initToastView(maxWidth = 12).render(buf.area, buf, q)
    check buf.rowText(3).endsWith(" Copied to… ")
    check buf.rowText(2).endsWith(" Saved ")
    check buf.rowText(1).strip.len == 0
    check Modifier.Reversed in buf[29, 2].style.addModifiers
