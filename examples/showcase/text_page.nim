## Styled text and color: modifiers, alignment, named/indexed/RGB colors, HSL and HSLuv
## conversions, alpha blending and contrast, Unicode display widths, the detected color depth, and
## word-wrapped notes in a scroll view.
import std/[monotimes, options, strutils]

import canopy
import canopy/runtime/terminal/input
import canopy/ui/interaction/[selection, ids]
import canopy/ui/controls/scrollbox
import common

let noteSelection* = newSelection()

const help* = "←/→: hues · ↑/↓: notes · drag: select · y: copy"

const notes = [
  "Paragraph, Dialog and TextArea share one word wrapper, so a measured height matches what renders.",
  "wrap returns the rows as styled lines; wrappedHeight only counts them.",
  "ScrollState holds the offset, the content and viewport lengths, and follow for logs.",
  "visibleSlices yields the visible part of each note; itemAt maps a click back to its note.",
  "reveal scrolls the least distance that shows the selected note.",
  "Resize the terminal: the notes rewrap and the scrollbar follows.",
]

var
  hueOffset = 0
  colorHit: Rect
  notesHit: Rect
  notesBox = initScrollBox()
  selectedNote = 0
  noteHeights: seq[int]

proc modifierText(): Text =
  var lines: seq[Line]
  for (name, style) in [("Bold", initStyle().bold()), ("Dim", initStyle().dim()),
      ("Italic", initStyle().italic()), ("Underlined", initStyle().underlined()),
      ("Underline color", initStyle().underlined().withUnderlineColor(color(ColorKind.Red))),
      ("Reversed", initStyle().reversed()), ("Crossed out", initStyle().crossedOut()),
      ("Slow blink", initStyle().slowBlink()),
      ("Bold + italic + accent", accent().bold().italic())]:
    lines.add(initLine([initSpan("Canopy", style), initSpan("  " & name, initStyle().dim())]))
  lines.add(initLine(""))
  lines.add(initLine("Left-aligned line").leftAligned())
  lines.add(initLine("Centered line").centered())
  lines.add(initLine("Right-aligned line").rightAligned())
  lines.add(initLine(""))
  lines.add(initLine([initSpan("Spans "), initSpan("mix ", accent()),
    initSpan("styles ", initStyle().withFg(ColorKind.Yellow).bold()),
    initSpan("in one line", initStyle().withFg(ColorKind.Black).withBg(ColorKind.White))]))
  initText(lines)

proc swatch(c: Color, width = 2): Span = initSpan(repeat(' ', width), initStyle().withBg(c))

proc colorText(width: int): Text =
  var lines: seq[Line]
  lines.add(initLine(initSpan("16 named colors", accent().bold())))
  for row in 0..1:
    var spans: seq[Span]
    for i in 0..7: spans.add(swatch(color(ColorKind(ord(ColorKind.Black) + row * 8 + i)), 4))
    lines.add(initLine(spans))
  lines.add(initLine(""))
  lines.add(initLine(initSpan("256 indexed colors", accent().bold())))
  for row in 0..7:
    var spans: seq[Span]
    for i in 0..31: spans.add(swatch(indexedColor(row * 32 + i), 1))
    lines.add(initLine(spans))
  lines.add(initLine(""))
  let columns = max(1, width)
  for (title, convert) in [("HSL (colorFromHsl)", proc(h: float32): Color = colorFromHsl(h, 0.8, 0.5)),
      ("HSLuv (colorFromHsluv), perceptually even", proc(h: float32): Color = colorFromHsluv(h, 90, 60))]:
    lines.add(initLine(initSpan(title, accent().bold())))
    var spans: seq[Span]
    for x in 0..<columns: spans.add(swatch(convert(float32((x * 360 div columns + hueOffset) mod 360)), 1))
    lines.add(initLine(spans))
  lines.add(initLine(""))
  # The accent at rising alpha: each cell is blended over the panel when it is written, so the
  # terminal only ever receives opaque colors. The text keeps a readable color from `contrastRatio`.
  lines.add(initLine(initSpan("Alpha (withBg(color, alpha))", accent().bold())))
  const label = " blended at write time "
  var ramp: seq[Span]
  let steps = max(1, min(columns, 32))
  for x in 0..<steps:
    let alpha = if steps == 1: 255 else: x * 255 div (steps - 1)
    let shown = blend(accentColor(), color(ColorKind.Reset), uint8(alpha), ColorChannel.Background)
    let ink = if contrastRatio(rgbColor(255, 255, 255), shown) >= contrastRatio(rgbColor(0, 0, 0),
        shown): rgbColor(255, 255, 255) else: rgbColor(0, 0, 0)
    ramp.add initSpan(if x < label.len: $label[x] else: " ",
      initStyle().withFg(ink).withBg(accentColor(), alpha))
  lines.add(initLine(ramp))
  lines.add(initLine([initSpan("Accent on background contrast: "),
    initSpan(formatFloat(contrastRatio(accentColor(), color(ColorKind.Reset)), ffDecimal, 1) & ":1",
      accent().bold())]))
  lines.add(initLine(""))
  lines.add(initLine([initSpan("Detected color depth: "),
    initSpan($detectColorDepth(), accent().bold()),
    initSpan(" · colors degrade to fit automatically")]))
  initText(lines)

proc renderNotes(frame: var Frame, area: Rect) =
  ## Word-wrapped notes of varying height in a scroll view, with a blank row between notes.
  let box = panel("Wrap + scroll").withPadding(initPadding(1, 1, 0, 0))
  notesHit = box.inner(area)
  frame.renderWidget(box, area)
  if notesHit.width < 4 or notesHit.height < 1: return
  var rows: seq[seq[Line]]
  noteHeights.setLen(0)
  for i, note in notes:
    let style = if i == selectedNote: accent() else: initStyle()
    var lines = wrap(initText([initLine([initSpan("• ", muted()), initSpan(note, style)])]),
      notesHit.width)
    if i < notes.high: lines.add initLine("")
    rows.add lines
    noteHeights.add lines.len
  notesBox.layout(notesHit, noteHeights)
  var cells: seq[CellOffset]
  let source = notes.join("\n")
  var starts: array[notes.len, int]
  for i in 1..<notes.len: starts[i] = starts[i-1] + notes[i-1].len + 1
  for slice in notesBox.visible:
    var offset = 0
    for r in 0..<slice.skip+slice.rows:
      let line = rows[slice.item][r]
      let text = $line
      let prefix = if r == 0: "• ".len else: 0
      let body = text[prefix..^1]
      if body.len == 0: continue
      let found = notes[slice.item].find(body, offset)
      if found >= 0: offset = found + body.len
      if r < slice.skip: continue
      let y = notesHit.y + slice.y + r - slice.skip
      frame.buffer[].setLine(notesHit.x, y, line, notesHit.width)
      if found >= 0:
        var x = notesHit.x + (if r == 0: 2 else: 0)
        for bounds in graphemeBounds(body):
          let w = cellWidth(body[bounds])
          let base = starts[slice.item]+found
          cells.add CellOffset(area: initRect(x,y,w,1), first: base+bounds.a, last: base+bounds.b+1)
          x += w
  noteSelection.register(controlId("notes"), source, cells)
  # The scrollbar replaces the panel's right border, as on the Widgets page.
  var bar = notesBox.scroll.toScrollbarState
  frame.renderStatefulWidget(initScrollbar().withBeginSymbol(none(string))
    .withEndSymbol(none(string)).withTrackSymbol("│").withTrackStyle(muted())
    .withThumbSymbol("┃").withThumbStyle(accent()),
    initRect(area.x, area.y + 1, area.width, max(0, area.height - 2)), bar)

proc selectNote(index: int) =
  selectedNote = clamp(index, 0, notes.high)
  var first = 0
  for i in 0..<selectedNote: first += noteHeights[i]
  # Reveal the note's text, not the blank row after it.
  notesBox.scroll.reveal(first, noteHeights[selectedNote] - int(selectedNote < notes.high))

proc render*(frame: var Frame, area: Rect) =
  let columns = horizontal([fill(3), fill(4), fill(3)]).split(area)
  frame.renderWidget(initParagraph(modifierText())
    .withBlock(panel("Modifiers + alignment").withPadding(horizontalPadding(1))), columns[0])
  let colorBlock = panel("Color").withPadding(horizontalPadding(1))
  colorHit = columns[1]
  frame.renderWidget(initParagraph(colorText(colorBlock.inner(columns[1]).width))
    .withBlock(colorBlock), columns[1])

  var rows: seq[Row]
  for (label, sample) in [("ASCII", "canopy"), ("Latin", "café"), ("Combining", "é"),
      ("CJK", "世界"), ("Emoji", "🌿"), ("ZWJ", "👩‍💻"), ("Flag", "🇯🇵"), ("Mixed", "a世🌿b")]:
    rows.add(initRow([label, sample, $displayWidth(sample)]))
  let side = vertical([length(rows.len + 3), fill()]).split(columns[2])
  frame.renderWidget(initTable(rows, [length(9), length(6), length(4)])
    .withHeader(initRow(["Kind", "Text", "Cols"]).withStyle(accent().bold()))
    .withBlock(panel("Unicode widths")), side[0])
  frame.renderNotes(side[1])

  for box in [columns[0], columns[1], side[0], side[1]]: frame.hoverPanel(box)
  frame.hoverRow(panel("").inner(side[0]))

proc handle*(event: input.Event): bool =
  let delta = event.wheel(colorHit)
  if delta != 0:
    hueOffset = (hueOffset + delta * 15 + 360) mod 360
    return true
  let notesDelta = event.wheel(notesHit)
  if notesDelta != 0:
    notesBox.scrollBy(notesDelta * 2)
    return true
  let click = event.clickPosition
  if click.isSome and notesHit.contains(click.get):
    let hit = notesBox.childAt(click.get)
    if hit.isSome: selectNote(hit.get.item)
    return true
  if not event.isPress: return false
  case event.key.code
  of KeyCode.Left: hueOffset = (hueOffset + 345) mod 360
  of KeyCode.Right: hueOffset = (hueOffset + 15) mod 360
  of KeyCode.Up: selectNote(selectedNote - 1)
  of KeyCode.Down: selectNote(selectedNote + 1)
  else: return false
  true

proc update*(now: MonoTime, active: bool): int = -1
