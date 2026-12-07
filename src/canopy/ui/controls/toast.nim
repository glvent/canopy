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
import std/[monotimes, times]

import ./common
export common

type
  Toast* = object
    text*: string
    until*: MonoTime ## The time the toast expires.
  ToastQueue* = object
    items*: seq[Toast] ## Oldest first.
    limit*: int ## Most toasts kept; pushing past it drops the oldest. Zero or less: no limit.
  ToastView* = object
    theme*: ControlTheme
    maxWidth*: int ## Widest toast in cells, padding included.

func initToastQueue*(limit = 3): ToastQueue =
  ToastQueue(limit: limit)

proc push*(q: var ToastQueue, text: string, now: MonoTime, durationMs = 3000) =
  ## Adds `text`, shown until `durationMs` after `now`, and drops the oldest toasts past `limit`.
  q.items.add Toast(text: text, until: now + initDuration(milliseconds = max(0, durationMs)))
  if q.limit > 0 and q.items.len > q.limit:
    q.items = q.items[q.items.len - q.limit .. ^1]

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

func initToastView*(theme = defaultTheme(), maxWidth = 48): ToastView =
  ToastView(theme: theme, maxWidth: maxWidth)

proc render*(v: ToastView, area: Rect, buf: var Buffer, q: ToastQueue) =
  ## Draws each toast as one padded row in the theme's selection style, stacked up from the
  ## bottom right of `area` with the newest at the bottom. Toasts that do not fit are skipped.
  if area.isEmpty: return
  var y = area.bottom - 1
  for i in countdown(q.items.high, 0):
    if y < area.y: break
    let room = min(area.width, max(1, v.maxWidth))
    let text = " " & clipText(q.items[i].text, max(0, room - 2)) & " "
    let width = min(displayWidth(text), room)
    let x = area.right - width
    buf.writeClipped(x, y, text, width, v.theme.selection)
    dec y
