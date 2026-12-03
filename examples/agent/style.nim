## Color tokens and small drawing helpers shared by the agent harness modules.
##
## Colors are truecolor values; the ANSI backend downsamples them on 256- and 16-color
## terminals, so one palette serves every terminal.
import std/[os, strutils, monotimes, times]

import canopy
import canopy/runtime/terminal/input
import canopy/ui/animation/index as animation

const accentNames* = ["Slate", "Sage", "Sand", "Clay"]

var
  accentIndex* = 0
  animator* = initAnimator()
    ## One animator for the whole app, so reduced motion applies everywhere at once.
  clock* = getMonoTime()
    ## The time of the frame being drawn; spinners and shimmer read it.
  roundCaps* = getEnv("TERM_PROGRAM").toLowerAscii in ["ghostty", "wezterm", "rex"] or
    getEnv("TERM").toLowerAscii.contains("kitty")
    ## Rounded pill ends use Powerline glyphs, which these terminals draw without a Nerd Font.
    ## `--round` and `--square` override the guess.
  hoverPoint*: Option[Position]

func hex(value: int): Color = rgbColor((value shr 16) and 255, (value shr 8) and 255, value and 255)

let
  base* = hex(0x161616)      ## App background behind everything.
  surface* = hex(0x1F1F1F)   ## Raised backgrounds: user messages, pills.
  surfaceHigh* = hex(0x2B2B2B) ## Hovered rows, keycaps, code.
  line* = hex(0x3A3A3A)      ## Panel borders.
  textColor* = hex(0xE4E4E4)
  subtle* = hex(0x9E9E9E)    ## Secondary text.
  faint* = hex(0x666666)     ## Tertiary text, gutters, hints.
  success* = hex(0x9CC9A4)
  failure* = hex(0xD98E8E)
  warning* = hex(0xD4B67A)
  info* = hex(0x9DB8CC)
  addBg* = hex(0x1E2A21)
  addFg* = hex(0xB5D6BB)
  delBg* = hex(0x2E1F1F)
  delFg* = hex(0xE0AAAA)
  accentColors = [hex(0x9AA5B1), hex(0x9DB4A0), hex(0xC8B48A), hex(0xC4968A)]
  glowColors = [hex(0xE2E6EA), hex(0xE3ECE4), hex(0xF1EAD9), hex(0xF1E1DC)]

proc accentColor*(): Color = accentColors[accentIndex]
proc glowColor*(): Color = glowColors[accentIndex]
proc fg*(c: Color): Style = initStyle().withFg(c)
proc accent*(): Style = fg(accentColor())
proc muted*(): Style = fg(subtle)
proc faintStyle*(): Style = fg(faint)
proc motion*(): bool = not animator.reducedMotion

proc leftCap*(fill: Color): Span =
  ## Rounds the left end of a run filled with `fill`, or pads it with a filled space.
  if roundCaps: initSpan("", initStyle().withFg(fill).withBg(ColorKind.Reset))
  else: initSpan(" ", initStyle().withBg(fill))

proc rightCap*(fill: Color): Span =
  if roundCaps: initSpan("", initStyle().withFg(fill).withBg(ColorKind.Reset))
  else: initSpan(" ", initStyle().withBg(fill))

proc pill*(text: string, foreground, fill: Color, bold = true): seq[Span] =
  ## Text on a filled run with a cap at each end.
  var style = initStyle().withFg(foreground).withBg(fill)
  if bold: style = style.bold()
  @[leftCap(fill), initSpan(text, style), rightCap(fill)]

proc keyHints*(text: string): seq[Span] =
  ## Styles "key: action · key: action" help text with keys as keycap pills.
  for i, hint in pairs(text.split(" · ")):
    if i > 0: result.add(initSpan("  "))
    let colon = hint.find(": ")
    if colon < 0: result.add(initSpan(hint, faintStyle()))
    else:
      result.add(pill(hint[0..<colon], subtle, surfaceHigh, bold = false))
      result.add(initSpan(" " & hint[colon + 2..^1], faintStyle()))

func spansWidth*(spans: openArray[Span]): int =
  for span in spans: result += span.width

const
  spinnerFrames = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]
  orbitFrames = ["◐", "◓", "◑", "◒"]
  spinnerMs* = 80
    ## Redraw interval while anything animates.

proc ticks(intervalMs: int): int = int(clock.ticks div 1_000_000 div intervalMs)

proc spinner*(): string =
  if motion(): spinnerFrames[ticks(spinnerMs) mod spinnerFrames.len] else: "●"

proc orbit*(): string =
  if motion(): orbitFrames[ticks(160) mod orbitFrames.len] else: "◐"

proc shimmer*(text: string, base: Color, bold = false): seq[Span] =
  ## A highlight that sweeps across `text` from left to right. Static under reduced motion.
  let clusters = graphemes(text)
  var style = initStyle()
  if bold: style = style.bold()
  if not motion():
    return @[initSpan(text, style.withFg(base))]
  let period = clusters.len + 10
  let center = float(ticks(60) mod period) - 4
  for i, cluster in clusters:
    let distance = abs(float(i) - center)
    let t = max(0.0, 1 - distance / 4)
    result.add(initSpan(cluster, style.withFg(interpolate(base, glowColor(), t))))

proc formatDuration*(d: Duration): string =
  ## 0.8s, 12s, 3m 05s.
  let ms = d.inMilliseconds
  if ms < 10_000: formatFloat(float(ms) / 1000, ffDecimal, 1) & "s"
  elif ms < 60_000: $(ms div 1000) & "s"
  else: $(ms div 60_000) & "m " & align($((ms div 1000) mod 60), 2, '0') & "s"

proc formatCount*(n: int): string =
  ## 950, 12.4k, 1.2M.
  if n < 1000: $n
  elif n < 1_000_000: formatFloat(float(n) / 1000, ffDecimal, 1).replace(".0", "") & "k"
  else: formatFloat(float(n) / 1_000_000, ffDecimal, 1).replace(".0", "") & "M"

proc hovered*(area: Rect): bool = hoverPoint.isSome and area.contains(hoverPoint.get)

proc tint*(frame: var Frame, area: Rect, color: Color) =
  ## Paints the background of every cell in `area` that has none yet.
  let bounds = area.intersection(frame.area)
  for y in bounds.y..<bounds.bottom:
    for x in bounds.x..<bounds.right:
      let cell = addr frame.buffer[][x, y]
      if cell.bg.kind == ColorKind.Reset: cell.bg = color

func leftClick*(event: input.Event): Option[Position] =
  if event.kind == input.EventKind.Mouse and event.mouse.kind == MouseEventKind.Down and
      event.mouse.button == some(MouseButton.Left):
    result = some(initPosition(event.mouse.column, event.mouse.row))

proc wakeWithin*(timeout: var int, milliseconds: int) =
  ## Shortens the event-poll timeout; a negative value means "no deadline".
  if milliseconds >= 0:
    timeout = if timeout < 0: milliseconds else: min(timeout, milliseconds)

proc panel*(title: string, focused = false): Block =
  ## Rounded frame with quiet borders and a title that lights up with focus.
  let border = if focused: accent() else: fg(line)
  let titleStyle = if focused: accent().bold() else: muted().bold()
  result = borderedBlock().withBorderType(BorderType.Rounded).withBorderStyle(border)
    .withPadding(horizontalPadding(1))
  if title.len > 0:
    result = result.withTitle(initLine(initSpan(" " & title & " ", titleStyle)))
