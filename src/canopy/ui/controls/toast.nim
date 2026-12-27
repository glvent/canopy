## Toast notifications (Canopy extension).
##
## `ToastQueue` holds short messages that expire on their own. The application pushes a message
## with the current time, prunes the queue each frame and includes `msLeft` in its poll timeout,
## so the screen redraws when the next toast expires:
##
## ```nim
## toasts.push("Saved", app.now)
## ...
## discard toasts.prune(app.now)
## app.draw(proc(frame: var Frame) = initToastView().render(frame.area, frame.buffer[], toasts))
## let event = app.next(earliest(timeout, toasts.msLeft(app.now)))
## ```
##
## A toast has a `ToastKind`, and an ID when a later message should replace it. A view with
## `boxed` draws each toast in a rounded box at any corner; `layout` gives the rectangles it
## draws, so the application can dismiss a toast that was clicked.
import std/[monotimes, times]

import "../widgets/block"
import ../../core/text/wrap
import ./common
export common

type
  ToastKind* {.pure.} = enum Info, Success, Error
  ToastAnchor* {.pure.} = enum
    ## The corner the newest toast sits in; older ones stack away from it.
    BottomRight, TopRight, BottomLeft, TopLeft
  Toast* = object
    text*: string
    until*: MonoTime ## The time the toast expires.
    kind*: ToastKind
    id*: string ## Pushing the same nonempty ID replaces this toast.
  ToastQueue* = object
    items*: seq[Toast] ## Oldest first.
    limit*: int ## Most toasts kept; pushing past it drops the oldest. Zero or less: no limit.
  ToastStyle* = object
    ## How one kind of toast looks. An unboxed toast uses only `mark`.
    text*, border*, markStyle*: Style
    mark*: string ## Drawn before the text; empty for none.
  ToastView* = object
    theme*: ControlTheme
    maxWidth*: int ## Widest toast in cells, border and padding included.
    anchor*: ToastAnchor
    boxed*: bool ## Draws a rounded border around each toast and wraps its text.
    maxLines*: int ## Most text rows in a box; a longer text ends in `…`.
    styles*: array[ToastKind, ToastStyle]
  ToastBox* = object
    index*: int ## Position in `ToastQueue.items`.
    area*: Rect ## The cells the toast covers, border included.

const MinBoxWidth = 8 ## A narrower area shows no boxed toasts.

func initToastQueue*(limit = 3): ToastQueue =
  ToastQueue(limit: limit)

proc push*(q: var ToastQueue, text: string, now: MonoTime, durationMs = 3000,
    kind = ToastKind.Info, id = "") =
  ## Adds `text`, shown until `durationMs` after `now`, and drops the oldest toasts past `limit`.
  ## A nonempty `id` first removes the queued toast with that ID, so the new one is the newest.
  if id.len > 0:
    for i in countdown(q.items.high, 0):
      if q.items[i].id == id: q.items.delete(i)
  q.items.add Toast(text: text, until: now + initDuration(milliseconds = max(0, durationMs)),
    kind: kind, id: id)
  if q.limit > 0 and q.items.len > q.limit:
    q.items = q.items[q.items.len - q.limit .. ^1]

proc dismiss*(q: var ToastQueue, index: int) =
  ## Removes the toast at `index` of `items`; does nothing when there is none.
  if index in 0..q.items.high: q.items.delete(index)

proc prune*(q: var ToastQueue, now: MonoTime): bool {.discardable.} =
  ## Removes expired toasts; true when any was removed, so the screen needs a redraw.
  let before = q.items.len
  var kept: seq[Toast]
  for t in q.items:
    if now < t.until: kept.add t
  q.items = kept
  q.items.len != before

func msLeft*(q: ToastQueue, now: MonoTime): int =
  ## Milliseconds until the earliest toast expires, rounded up so a poll with this timeout wakes
  ## after it; -1 (no deadline) when the queue is empty.
  if q.items.len == 0: return -1
  var first = q.items[0].until
  for t in q.items: first = min(first, t.until)
  if first <= now: return 0
  int((first - now).inMilliseconds) + 1

func len*(q: ToastQueue): int = q.items.len

func initToastView*(theme = defaultTheme(), maxWidth = 48,
    anchor = ToastAnchor.BottomRight, boxed = false, maxLines = 1): ToastView =
  result = ToastView(theme: theme, maxWidth: maxWidth, anchor: anchor, boxed: boxed,
    maxLines: maxLines)
  result.styles[ToastKind.Info] = ToastStyle(text: theme.text, border: theme.border,
    markStyle: theme.text)
  result.styles[ToastKind.Success] = ToastStyle(text: theme.text, border: theme.border,
    markStyle: theme.text, mark: "✓")
  result.styles[ToastKind.Error] = ToastStyle(text: theme.text, border: theme.error,
    markStyle: theme.error, mark: "✗")

func withStyle*(v: ToastView, kind: ToastKind, style: ToastStyle): ToastView =
  result = v
  result.styles[kind] = style

func boxRows(text: string, width, maxLines: int): seq[string] =
  ## `text` wrapped to `width` cells and at most `maxLines` rows, the last ending in `…` when cut.
  let limit = max(1, maxLines)
  for line in initText(text).lines:
    # One row past the limit is enough to know that the text was cut.
    for row in wrapLine(line, initStyle(), Alignment.Left, width, trim = true,
        maxRows = limit+1-result.len):
      var content = ""
      for g in row.graphemes: content.add g.symbol
      result.add content
    if result.len > limit: break
  if result.len == 0: result.add ""
  if result.len > limit:
    result.setLen(limit)
    result[^1] = clipText(result[^1] & "…", width)

type PlacedToast = object
  box: ToastBox
  rows: seq[string]
  mark: string ## With the space after it; empty when there is none or no room for it.

func place(v: ToastView, area: Rect, q: ToastQueue): seq[PlacedToast] =
  ## The toasts that fit in `area`, newest first. One that does not fit hides the older ones too.
  let room = min(area.width, max(1, v.maxWidth))
  if area.isEmpty or (v.boxed and room < MinBoxWidth): return
  let atTop = v.anchor in {ToastAnchor.TopRight, ToastAnchor.TopLeft}
  let atRight = v.anchor in {ToastAnchor.BottomRight, ToastAnchor.TopRight}
  let frame = if v.boxed: 4 else: 2 ## Padding on both sides, and the borders of a box.
  var left = area.height
  for i in countdown(q.items.high, 0):
    let toast = q.items[i]
    var mark = v.styles[toast.kind].mark
    if mark.len > 0: mark.add " "
    if cellWidth(mark) >= room-frame: mark = ""
    let textRoom = max(0, room-frame-cellWidth(mark))
    let rows = if v.boxed: boxRows(toast.text, textRoom, v.maxLines)
               else: @[clipText(toast.text, textRoom)]
    var width = 0
    for row in rows: width = max(width, cellWidth(row))
    width = min(room, width+cellWidth(mark)+frame)
    let height = if v.boxed: rows.len+2 else: 1
    if height > left: break
    let x = if atRight: area.right-width else: area.x
    let y = if atTop: area.bottom-left else: area.y+left-height
    result.add PlacedToast(box: ToastBox(index: i, area: initRect(x, y, width, height)),
      rows: rows, mark: mark)
    left -= height

func layout*(v: ToastView, area: Rect, q: ToastQueue): seq[ToastBox] =
  ## Where `render` draws each toast in `area`, newest first; toasts that do not fit are left out.
  for toast in v.place(area, q): result.add toast.box

proc render*(v: ToastView, area: Rect, buf: var Buffer, q: ToastQueue) =
  ## Draws the toasts stacked away from the view's corner of `area`, the newest in the corner.
  ## Unboxed, each is one padded row in the theme's selection style; boxed, a rounded border
  ## around its wrapped text. A toast that does not fit and all older ones are skipped, but
  ## stay queued.
  for toast in v.place(area, q):
    let box = toast.box.area
    # A wide grapheme that starts left of the toast would take the toast's first cell.
    for y in box.y..<box.bottom:
      if buf.area.contains(box.x-1, y) and buf[box.x-1, y].cellWidth > 1:
        buf[box.x-1, y].setSymbol(" ")
    if not v.boxed:
      buf.writeClipped(box.x, box.y, " " & toast.mark & toast.rows[0] & " ", box.width,
        v.theme.selection)
      continue
    let look = v.styles[q.items[toast.box.index].kind]
    buf.clearArea(box, look.text)
    let outline = borderedBlock().withBorderType(BorderType.Rounded)
      .withBorderStyle(look.border).withPadding(horizontalPadding(1))
    outline.render(box, buf)
    let inner = outline.inner(box)
    let textX = inner.x+buf.writeClipped(inner.x, inner.y, toast.mark, inner.width,
      look.markStyle)
    for i, row in toast.rows:
      buf.writeClipped(textX, inner.y+i, row, inner.right-textX, look.text)
