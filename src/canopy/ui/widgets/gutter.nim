## Line numbers for wrapped source, diffs and editors. Logical lines are one-based.
import std/[strutils, tables]
import ../../core/rendering/buffer
import ../../core/text/unicode

type LineNumbers* = object
  enabled*: bool
  first*: int
  style*: Style
  signs*: Table[int, Span]
  styles*: Table[int, Style]

func initLineNumbers*(first = 1): LineNumbers =
  LineNumbers(enabled: true, first: first, style: initStyle().dim)

proc width*(gutter: LineNumbers, count: int): int =
  if not gutter.enabled: return
  result = max(($gutter.first).len, ($(gutter.first + max(0,count-1))).len) + 1
  for sign in gutter.signs.values:
    result = max(result, displayWidth(sign.content)+1)

proc label*(gutter: LineNumbers, number, width: int, continued = false): Span =
  ## A continuation reserves the same width without repeating the number.
  if width < 1: return
  let sign = if continued: initSpan("") else: gutter.signs.getOrDefault(number, initSpan($number))
  let text = truncateWidth(sign.content,width-1)
  initSpan(spaces(max(0,width-1-displayWidth(text))) & text & " ",
    gutter.style.patch(gutter.styles.getOrDefault(number)).patch(sign.style))
