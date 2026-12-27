## SplitPane: pane areas, clamping, keys and dragging. ToastQueue: limit, expiry, deadline,
## replacement, layout and rendering.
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

  test "a toast has a kind, and an ID replaces the queued toast with that ID":
    let t0 = getMonoTime()
    var q = initToastQueue()
    q.push("plain", t0)
    check q.items[0].kind == ToastKind.Info and q.items[0].id == ""
    q.push("Model: A", t0, 100, ToastKind.Success, "model")
    q.push("other", t0)
    q.push("Model: B", t0, 500, ToastKind.Error, "model")
    check q.len == 3
    check q.items[0].text == "plain" and q.items[1].text == "other"
    check q.items[2].text == "Model: B" and q.items[2].kind == ToastKind.Error
    check q.items[2].until == t0 + initDuration(milliseconds = 500)
    # Toasts without an ID never replace each other.
    q.push("other", t0)
    check q.len == 3 and q.items[0].text == "other" and q.items[2].text == "other"

  test "dismiss removes one toast and ignores a missing index":
    let t0 = getMonoTime()
    var q = initToastQueue()
    for text in ["one", "two", "three"]: q.push(text, t0)
    q.dismiss(1)
    check q.len == 2 and q.items[0].text == "one" and q.items[1].text == "three"
    q.dismiss(-1)
    q.dismiss(2)
    check q.len == 2

  test "boxed toasts stack down from the top right, newest first":
    let t0 = getMonoTime()
    var q = initToastQueue()
    q.push("Older", t0)
    q.push("Newest one", t0, kind = ToastKind.Success)
    var buf = initBuffer(initRect(0, 0, 30, 8))
    let view = initToastView(anchor = ToastAnchor.TopRight, boxed = true)
    view.render(buf.area, buf, q)
    check buf.rowText(0).endsWith("╭──────────────╮")
    check buf.rowText(1).endsWith("│ ✓ Newest one │")
    check buf.rowText(2).endsWith("╰──────────────╯")
    check buf.rowText(3).endsWith("   ╭───────╮")
    check buf.rowText(4).endsWith("   │ Older │")
    check buf.rowText(5).endsWith("   ╰───────╯")
    check buf.rowText(6).strip.len == 0
    check view.layout(buf.area, q) == @[ToastBox(index: 1, area: initRect(14, 0, 16, 3)),
      ToastBox(index: 0, area: initRect(21, 3, 9, 3))]

  test "layout gives exactly the cells render changes, at every corner":
    let t0 = getMonoTime()
    var q = initToastQueue()
    q.push("Short", t0)
    q.push("A longer message that wraps", t0, kind = ToastKind.Error)
    let area = initRect(3, 2, 24, 9)
    for boxed in [false, true]:
      for anchor in ToastAnchor:
        var buf = initBuffer(initRect(0, 0, 30, 13))
        for p in buf.area.positions: buf[p].setSymbol("#")
        let view = initToastView(maxWidth = 18, anchor = anchor, boxed = boxed, maxLines = 2)
        view.render(area, buf, q)
        let boxes = view.layout(area, q)
        check boxes.len == 2 and boxes[0].index == 1
        for p in buf.area.positions:
          var covered = false
          for box in boxes: covered = covered or box.area.contains(p.x, p.y)
          check (buf[p].symbol != "#") == covered
        # The newest toast touches the corner, and the older one the toast.
        let (newest, older) = (boxes[0].area, boxes[1].area)
        if anchor in {ToastAnchor.TopLeft, ToastAnchor.BottomLeft}:
          check newest.x == area.x and older.x == area.x
        else: check newest.right == area.right and older.right == area.right
        if anchor in {ToastAnchor.TopLeft, ToastAnchor.TopRight}:
          check newest.y == area.y and older.y == newest.bottom
        else: check newest.bottom == area.bottom and older.bottom == newest.y

  test "boxed text wraps to maxLines and ends in an ellipsis when cut":
    let t0 = getMonoTime()
    let area = initRect(0, 0, 40, 8)
    proc drawn(text: string, maxWidth, maxLines: int): Buffer =
      var q = initToastQueue()
      q.push(text, t0)
      result = initBuffer(area)
      initToastView(maxWidth = maxWidth, anchor = ToastAnchor.TopLeft, boxed = true,
        maxLines = maxLines).render(area, result, q)
    var buf = drawn("one two three four", 13, 2)
    check buf.rowText(1).startsWith("│ one two │")
    check buf.rowText(2).startsWith("│ three…  │")
    check buf.rowText(3).startsWith("╰")
    check buf.rowText(4).strip.len == 0
    buf = drawn("one two three", 13, 2)
    check buf.rowText(1).startsWith("│ one two │") and buf.rowText(2).startsWith("│ three   │")
    buf = drawn("abcdefghijklmnop", 12, 1)
    check buf.rowText(1).startsWith("│ abcdefg… │")
    # Each line of the text starts a row, and lines past the limit count as cut.
    buf = drawn("first\nsecond", 20, 1)
    check buf.rowText(1).startsWith("│ first… │")
    buf = drawn("", 20, 1)
    check buf.rowText(1).startsWith("│  │")
    # A view never exceeds the area, whatever its width.
    var q = initToastQueue()
    q.push("x".repeat(100), t0)
    let wide = initToastView(maxWidth = 500, boxed = true)
    check wide.layout(area, q)[0].area == initRect(0, 5, 40, 3)

  test "toasts that do not fit are skipped and stay queued":
    let t0 = getMonoTime()
    var q = initToastQueue()
    for text in ["one", "two", "three"]: q.push(text, t0)
    let view = initToastView(anchor = ToastAnchor.TopRight, boxed = true)
    check view.layout(initRect(0, 0, 30, 2), q).len == 0
    check view.layout(initRect(0, 0, 7, 9), q).len == 0
    check view.layout(initRect(0, 0, 8, 9), q).len == 3
    check view.layout(Rect(), q).len == 0
    let boxes = view.layout(initRect(0, 0, 30, 7), q)
    check boxes.len == 2 and boxes[0].index == 2 and boxes[1].index == 1
    # A tall toast that does not fit hides the older ones, even one that would.
    q = initToastQueue()
    q.push("old", t0)
    q.push("two\nlines", t0)
    q.push("new", t0)
    let tall = initToastView(anchor = ToastAnchor.TopRight, boxed = true, maxLines = 2)
    check tall.layout(initRect(0, 0, 30, 6), q).len == 1
    check q.len == 3

  test "each kind has its mark and style, and withStyle replaces them":
    let t0 = getMonoTime()
    var q = initToastQueue()
    for kind in ToastKind: q.push($kind, t0, kind = kind)
    let theme = defaultTheme()
    var view = initToastView(theme, anchor = ToastAnchor.TopLeft, boxed = true)
    var buf = initBuffer(initRect(0, 0, 20, 9))
    view.render(buf.area, buf, q)
    check buf.rowText(1).startsWith("│ ✗ Error │")
    check buf.rowText(4).startsWith("│ ✓ Success │")
    check buf.rowText(7).startsWith("│ Info │")
    check buf[0, 0].fg == theme.error.fg.get and buf[2, 1].fg == theme.error.fg.get
    check buf[0, 3].fg == theme.border.fg.get
    view = view.withStyle(ToastKind.Info, ToastStyle(mark: "i",
      border: initStyle().withFg(ColorKind.Blue), markStyle: initStyle().withFg(ColorKind.Green),
      text: initStyle().withFg(ColorKind.Yellow)))
    buf = initBuffer(buf.area)
    view.render(buf.area, buf, q)
    check buf.rowText(7).startsWith("│ i Info │")
    check buf[0, 6].fg == style.color(ColorKind.Blue)
    check buf[2, 7].fg == style.color(ColorKind.Green)
    check buf[4, 7].fg == style.color(ColorKind.Yellow)
    # Unboxed toasts show the mark in the selection style.
    buf = initBuffer(buf.area)
    initToastView().render(buf.area, buf, q)
    check buf.rowText(8).endsWith(" ✗ Error ")
    check Modifier.Reversed in buf[19, 8].style.addModifiers

  test "a wide grapheme across a toast's edge does not take its border":
    let t0 = getMonoTime()
    var q = initToastQueue()
    q.push("Saved", t0)
    var buf = initBuffer(initRect(0, 0, 12, 3))
    for y in 0..2: buf.writeClipped(0, y, "漢字漢字漢字", 12)
    initToastView(anchor = ToastAnchor.TopRight, boxed = true).render(buf.area, buf, q)
    check buf[2, 1].symbol == " " and buf[3, 1].symbol == "│"
    check buf[0, 1].symbol == "漢"
