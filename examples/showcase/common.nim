## State and helpers shared by every showcase page.
import std/[os, strutils]
import button_corners

import canopy
import canopy/ui/animation/index as animation
import canopy/ui/interaction/index as interaction

const themeNames* = ["Blue", "Magenta", "Green", "Red"]

var
  themeIndex* = 0
  animator* = initAnimator()
    ## One animator drives every page, so reduced motion applies everywhere at once.
  pillCaps* =
    if getEnv("TERM_PROGRAM").toLowerAscii in ["ghostty", "wezterm"] or
        getEnv("TERM").toLowerAscii.contains("kitty"): RoundCaps
    else: SquareCaps
    ## Rounded pill ends use Powerline glyphs. These terminals draw them without a Nerd
    ## Font; `--round` and `--square` override the guess.

proc accentColor*(): Color =
  ## Bright named colors follow the terminal's palette and keep black pill text readable.
  color([ColorKind.LightBlue, ColorKind.LightMagenta, ColorKind.LightGreen,
    ColorKind.LightRed][themeIndex])

proc accent*(): Style = initStyle().withFg(accentColor())
proc muted*(): Style = initStyle().withFg(ColorKind.DarkGray)
proc highlight*(): Style = initStyle().withFg(ColorKind.Black).withBg(accentColor()).bold()

proc panel*(title: string): Block =
  ## Quiet rounded frame: gray lines, an accent title and one column of side padding.
  result = borderedBlock().withBorderType(BorderType.Rounded).withBorderStyle(muted())
    .withPadding(horizontalPadding(1))
  if title.len > 0:
    result = result.withTitle(initLine([initSpan("─", muted()),
      initSpan(" " & title & " ", accent().bold())]))

proc meter*(): Style =
  ## Gauge colors: accent fill on a black track, so the label inverts cleanly over both.
  initStyle().withFg(accentColor()).withBg(ColorKind.Black)

proc pillTitles(names: openArray[string], selected: int, numbered: bool): seq[Line] =
  # Every pill keeps one cell on each side, filled by a cap when selected and by a plain
  # space otherwise, so widths never change with the selection.
  for i, name in names:
    let number = if numbered: $(i + 1) & " " else: ""
    if i == selected: result.add(initLine(pill(number & name, highlight(), pillCaps)))
    else: result.add(initLine([initSpan(" " & number, muted()), initSpan(name & " ")]))

proc pillsWidth*(names: openArray[string], numbered = false): int =
  for title in pillTitles(names, -1, numbered): result += title.width
  result += max(0, names.len - 1)

proc renderMeter*(frame: var Frame, area: Rect, ratio: float64, label: string) =
  ## A gauge in the meter colors. On a single row with round caps, its ends are rounded too:
  ## each cap takes the color of the bar part it closes.
  let ratio = clamp(ratio, 0.0, 1.0)
  var bar = area
  if pillCaps != SquareCaps and area.height == 1 and area.width > 2:
    let track = color(ColorKind.Black)
    frame.renderWidget(initLine([pillCaps.leftCap(if ratio > 0: accentColor() else: track)]),
      initRect(area.x, area.y, 1, 1))
    frame.renderWidget(initLine([pillCaps.rightCap(if ratio >= 1: accentColor() else: track)]),
      initRect(area.x + area.width - 1, area.y, 1, 1))
    bar = initRect(area.x + 1, area.y, area.width - 2, 1)
  frame.renderWidget(initGauge().withRatio(ratio).withUseUnicode().withLabel(label)
    .withGaugeStyle(meter()), bar)

var fm* = initFocusManager()
  ## Focus for the controls page and the pointer for hover feedback on every page.

proc hovered*(area: Rect): bool = fm.hovered(area)

proc hoverPanel*(frame: var Frame, area: Rect) =
  if not area.hovered: return
  let bounds = area.intersection(frame.area)
  for y in bounds.y..<bounds.bottom:
    for x in bounds.x..<bounds.right:
      if x == area.x or x == area.right - 1 or y == area.y or y == area.bottom - 1:
        frame.buffer[][x, y].setStyle(accent().bold())

proc hoverItem*(frame: var Frame, area: Rect) =
  if not area.hovered: return
  let bounds = area.intersection(frame.area)
  for y in bounds.y..<bounds.bottom:
    for x in bounds.x..<bounds.right:
      let cell = addr frame.buffer[][x, y]
      if cell.bg.kind == ColorKind.Reset:
        cell.bg = color(ColorKind.DarkGray)
        if cell.fg == cell.bg: cell.fg = color(ColorKind.White)
      if cell[].symbol != " ":
        cell[].setStyle(initStyle().underlined())

proc hoverRow*(frame: var Frame, area: Rect, height = 1) =
  if area.hovered:
    let y = area.y + ((fm.pointer.get.y - area.y) div height) * height
    frame.hoverItem(initRect(area.x, y, area.width, height).intersection(area))

proc renderPills*(frame: var Frame, area: Rect, names: openArray[string], selected: int,
    hits: var openArray[Rect], numbered = false) =
  ## Tabs drawn as pills: the selected one filled with the accent, one space between them.
  ## The titles carry their own colors, because a highlight would also paint the caps' background.
  let titles = pillTitles(names, selected, numbered)
  frame.renderWidget(initTabs(titles).withSelected(selected).withPadding("", "").withDivider(" ")
    .withHighlightStyle(initStyle()), area)
  var x = area.x
  for i, title in titles:
    hits[i] = initRect(x, area.y, title.width, 1).intersection(area)
    frame.hoverItem(hits[i])
    x += title.width + 1

let roundButtons = "--square" notin commandLineParams()

let imageButtons = roundButtons and button_corners.supported and detectColorDepth() == ColorDepth.TrueColor

proc renderButton*(frame: var Frame, area: Rect, label: string, primary: bool) =
  if area.width == 0 or area.height == 0: return
  var fill = if primary: accentColor() else: color(ColorKind.DarkGray)
  var middle = initRect(area.x, area.y + area.height div 2, area.width, 1)
  if roundButtons and area.width >= 4 and area.height >= 3:
    if imageButtons and button_corners.available():
      fill = button_corners.paint(frame, area, if primary: themeIndex else: themeNames.len)
    else:
      let outline = borderedBlock().withBorderType(BorderType.Rounded).withFill(fill)
      frame.renderWidget(outline, area)
      middle = outline.inner(area)
  else:
    frame.buffer[].setStyle(area, initStyle().withBg(fill))
  var labelStyle = initStyle().withBg(fill)
    .withFg(if primary: ColorKind.Black else: ColorKind.White).bold()
  if area.hovered: labelStyle = labelStyle.underlined()
  frame.renderWidget(initLine(initSpan(label, labelStyle)).centered(), middle)

proc keyHints*(text: string): seq[Span] =
  ## Styles "key: action · key: action" help text with keys as gray keycap pills.
  var hints: seq[KeyHint]
  for hint in text.split(" · "):
    let colon = hint.find(": ")
    hints.add(if colon < 0: ("", hint) else: (hint[0..<colon], hint[colon + 2..^1]))
  keyHints(hints, accent().withBg(ColorKind.DarkGray).bold(), muted(), pillCaps)

proc wakeWithin*(timeout: var int, milliseconds: int) =
  ## Shortens the event-poll timeout; a negative value means "no deadline".
  if milliseconds >= 0:
    timeout = if timeout < 0: milliseconds else: min(timeout, milliseconds)

func centeredRect*(area: Rect, width, height: int): Rect =
  let w = min(width, area.width)
  let h = min(height, area.height)
  initRect(area.x + (area.width - w) div 2, area.y + (area.height - h) div 2, w, h)

var lastFrame*: Buffer
  ## The previously drawn screen; buffer transitions animate from it.
