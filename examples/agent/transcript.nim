## The transcript: turns session entries into styled rows, wraps them to the panel width and
## draws the visible slice with a scrollbar. Rows are rebuilt every frame from the entries, so
## streaming text, spinners and expand/collapse need no bookkeeping beyond the scroll position.
import std/[monotimes, options, strutils, times]

import canopy
import canopy/ui/animation/index as animation
import style, session

type
  Row = object
    spans: seq[Span]
    entry: int ## Owning entry, or -1.
    header: bool ## Clicking the row toggles the entry.
    fill: Option[Color]
    fillFrom: int ## First column the fill covers.
  Chip* = tuple[area: Rect, prompt: string]
  Transcript* = object
    top*: int ## First visible row.
    follow*: bool ## Stick to the bottom while new rows arrive.
    selected*: int ## Selected entry while the transcript has focus, or -1.
    area*: Rect ## Rows area of the last render.
    chips*: seq[Chip] ## Suggestion chips on the welcome screen.
    rows: seq[Row]
    firstRow: seq[int] ## Row index of each entry's first row.

const outputLimit = 12 ## Output lines shown before "… N more lines".

func initTranscript*(): Transcript = Transcript(follow: true, selected: -1)

proc codeStyle(): Style = fg(info)

# Inline markup and wrapping.

proc inline(text: string, base: Style): seq[Span] =
  ## `**bold**` and `` `code` `` spans; everything else keeps `base`.
  var i = 0
  var plain = ""
  template flush() =
    if plain.len > 0: result.add(initSpan(plain, base)); plain = ""
  while i < text.len:
    if text.continuesWith("**", i):
      let close = text.find("**", i + 2)
      if close > i + 2:
        flush()
        result.add(initSpan(text[i + 2..<close], base.withFg(textColor).bold()))
        i = close + 2
        continue
    elif text[i] == '`':
      let close = text.find('`', i + 1)
      if close > i + 1:
        flush()
        result.add(initSpan(text[i + 1..<close], codeStyle()))
        i = close + 1
        continue
    plain.add(text[i])
    inc i
  flush()

proc wrap(spans: openArray[Span], width: int): seq[seq[Span]] =
  ## Greedy word wrap over grapheme cells; a word longer than the width is split.
  type Cell = tuple[text: string, style: Style, width: int]
  var cells: seq[Cell]
  for span in spans:
    for g in graphemes(span.content): cells.add((g, span.style, graphemeWidth(g)))
  let width = max(1, width)
  var lines: seq[seq[Cell]] = @[@[]]
  var used = 0
  var lastSpace = -1
  for cell in cells:
    if used + cell.width > width and lines[^1].len > 0:
      if cell.text == " ":
        lines.add(@[])
        used = 0
        lastSpace = -1
        continue
      if lastSpace >= 0:
        let carry = lines[^1][lastSpace + 1..^1]
        lines[^1].setLen(lastSpace)
        lines.add(carry)
        used = 0
        for c in carry: used += c.width
      else:
        lines.add(@[])
        used = 0
      lastSpace = -1
    if cell.text == " ": lastSpace = lines[^1].len
    lines[^1].add(cell)
    used += cell.width
  for line in lines:
    var spansOut: seq[Span]
    for cell in line:
      if spansOut.len > 0 and spansOut[^1].style == cell.style: spansOut[^1].content.add(cell.text)
      else: spansOut.add(initSpan(cell.text, cell.style))
    result.add(spansOut)

proc clip(text: string, width: int): string =
  if displayWidth(text) <= width: text
  elif width <= 1: truncateWidth(text, max(0, width))
  else: truncateWidth(text, width - 1) & "…"

# Row builders.

proc add(rows: var seq[Row], entry: int, spans: seq[Span], header = false,
    fill = none(Color), fillFrom = 0) =
  rows.add(Row(spans: spans, entry: entry, header: header, fill: fill, fillFrom: fillFrom))

proc paragraph(rows: var seq[Row], entry: int, text: string, width: int, base: Style,
    first, rest: seq[Span], fill = none(Color)) =
  ## Wraps markup `text` with `first` before the first row and `rest` before the others.
  ## Lines starting with "- " become bullets with a hanging indent.
  var firstRow = true
  let indent = spansWidth(first)
  for raw in text.split('\n'):
    let bullet = raw.startsWith("- ")
    let body = if bullet: raw[2..^1] else: raw
    let bodyWidth = width - indent - (if bullet: 2 else: 0)
    for i, wrapped in wrap(inline(body, base), bodyWidth):
      var spans = if firstRow: first else: rest
      if bullet: spans.add(initSpan(if i == 0: "• " else: "  ", accent()))
      spans.add(wrapped)
      rows.add(entry, spans, fill = fill)
      firstRow = false

func toolName(kind: ToolKind): string =
  case kind
  of ToolKind.Read: "Read"
  of ToolKind.Search: "Search"
  of ToolKind.List: "List"
  of ToolKind.Shell: "Shell"
  of ToolKind.Edit: "Edit"
  of ToolKind.Write: "Write"

proc toolColor(kind: ToolKind): Color =
  case kind
  of ToolKind.Read, ToolKind.Search, ToolKind.List: info
  of ToolKind.Shell: warning
  of ToolKind.Edit, ToolKind.Write: accentColor()

func expandable(entry: Entry): bool =
  case entry.kind
  of EntryKind.Tool: entry.status in {ToolStatus.Done, ToolStatus.Failed} and
    (entry.step.output.len > 0 or entry.step.diff.len > 0)
  of EntryKind.Thinking: entry.done
  else: false

proc elapsed(entry: Entry): Duration =
  (if entry.done: entry.finished else: clock) - entry.started

proc outputStyle(line: string): Style =
  if "[FAILED]" in line or "failed" in line.toLowerAscii: fg(failure)
  elif "[OK]" in line or " passed" in line: fg(success)
  else: muted()

proc toolRows(rows: var seq[Row], index: int, entry: Entry, width: int, selected: bool) =
  let step = entry.step
  let (glyph, glyphColor) = case entry.status
    of ToolStatus.Pending, ToolStatus.Running: (spinner(), accentColor())
    of ToolStatus.Awaiting: ("?", warning)
    of ToolStatus.Done: ("✓", success)
    of ToolStatus.Failed: ("✗", failure)
    of ToolStatus.Denied: ("⊘", faint)
    of ToolStatus.Interrupted: ("■", warning)
  var right: seq[Span]
  if entry.done and step.summary.len > 0 and entry.status in {ToolStatus.Done, ToolStatus.Failed}:
    right.add(initSpan(step.summary, if entry.status == ToolStatus.Failed: fg(failure) else: muted()))
    right.add(initSpan("  "))
  if entry.status in {ToolStatus.Running, ToolStatus.Done, ToolStatus.Failed}:
    right.add(initSpan(formatDuration(entry.elapsed), faintStyle()))
  if entry.expandable:
    right.add(initSpan(if entry.expanded: "  ▾" else: "  ▸", faintStyle()))
  let name = toolName(step.tool)
  var left = @[initSpan(glyph & " ", fg(glyphColor).bold()),
    initSpan(name, (if entry.status == ToolStatus.Denied: faintStyle()
      else: fg(toolColor(step.tool))).bold()), initSpan("  ")]
  let room = width - spansWidth(left) - spansWidth(right) - 1
  let targetStyle = if entry.status == ToolStatus.Denied: faintStyle().crossedOut()
    else: fg(textColor)
  left.add(initSpan(clip(step.target, max(1, room)), targetStyle))
  let gap = max(1, width - spansWidth(left) - spansWidth(right))
  left.add(initSpan(repeat(' ', gap)))
  left.add(right)
  let fill = if selected: some(surfaceHigh) else: none(Color)
  rows.add(index, left, header = true, fill = fill)

  let rule = initSpan("  │ ", faintStyle())
  case entry.status
  of ToolStatus.Awaiting:
    rows.add(index, @[initSpan("  ╰ ", faintStyle()), initSpan("Waiting for your approval",
      fg(warning))])
    return
  of ToolStatus.Running, ToolStatus.Pending:
    rows.add(index, @[initSpan("  ╰ ", faintStyle())] &
      shimmer(if step.tool == ToolKind.Shell: "Running…" else: "Working…", subtle))
    return
  of ToolStatus.Denied:
    rows.add(index, @[initSpan("  ╰ ", faintStyle()), initSpan("Denied", faintStyle())])
    return
  of ToolStatus.Interrupted:
    rows.add(index, @[initSpan("  ╰ ", faintStyle()), initSpan("Interrupted", fg(warning))])
    return
  else: discard
  if not entry.expanded: return
  if step.diff.len > 0:
    let numberWidth = 4
    for line in step.diff:
      if line.sign == '@':
        rows.add(index, @[initSpan("  ", faintStyle()), initSpan(clip(line.text, width - 2),
          fg(info).dim())])
        continue
      let number = if line.number > 0: align($line.number, numberWidth) else: repeat(' ', numberWidth)
      let (fill, style) = case line.sign
        of '+': (some(addBg), fg(addFg))
        of '-': (some(delBg), fg(delFg))
        else: (none(Color), muted())
      let text = clip(line.text, max(1, width - numberWidth - 6))
      rows.add(index, @[initSpan("  "), initSpan(number, faintStyle()),
        initSpan(" " & $line.sign & " ", style.bold()), initSpan(text, style)],
        fill = fill, fillFrom = 2)
  else:
    for i, line in step.output:
      if i == outputLimit:
        rows.add(index, @[rule, initSpan("… " & $(step.output.len - outputLimit) & " more lines",
          faintStyle().italic())])
        break
      rows.add(index, @[rule, initSpan(clip(line, max(1, width - 4)), outputStyle(line))])

proc entryRows(rows: var seq[Row], index: int, entry: Entry, width: int, selected: bool) =
  case entry.kind
  of EntryKind.User:
    let bar = initSpan("▌ ", accent().withBg(surface))
    rows.paragraph(index, entry.text, width - 3, fg(textColor).withBg(surface).bold(),
      @[bar], @[bar], fill = some(surface))
  of EntryKind.Thinking:
    let fill = if selected: some(surfaceHigh) else: none(Color)
    if not entry.done:
      rows.add(index, @[initSpan(orbit() & " ", accent())] & shimmer("Thinking", subtle, bold = true) &
        @[initSpan("  " & formatDuration(entry.elapsed), faintStyle())], header = true)
    else:
      rows.add(index, @[initSpan("◇ ", faintStyle()), initSpan("Thought for " &
        formatDuration(entry.elapsed), muted().italic()),
        initSpan(if entry.expanded: "  ▾" else: "  ▸", faintStyle())], header = true, fill = fill)
    if not entry.done or entry.expanded:
      let rule = initSpan("  │ ", faintStyle())
      rows.paragraph(index, entry.text[0..<entry.shown], width, muted().italic(), @[rule], @[rule])
  of EntryKind.Assistant:
    var text = entry.text[0..<entry.shown]
    rows.paragraph(index, text, width, fg(textColor), @[initSpan("◆ ", accent().bold())],
      @[initSpan("  ")])
    if not entry.done and rows.len > 0:
      rows[^1].spans.add(initSpan("▍", accent()))
  of EntryKind.Tool:
    rows.toolRows(index, entry, width, selected)
  of EntryKind.Notice:
    rows.add(index, @[initSpan("■ ", fg(warning)), initSpan(entry.text, fg(warning))])
  of EntryKind.Summary:
    let label = " " & entry.text & " "
    let side = max(2, (width - displayWidth(label)) div 2)
    rows.add(index, @[initSpan(repeat("─", side), fg(line)), initSpan(label, faintStyle()),
      initSpan(repeat("─", max(0, width - side - displayWidth(label))), fg(line))])

proc build(t: var Transcript, s: Session, width: int, focused: bool) =
  t.rows.setLen(0)
  t.firstRow.setLen(0)
  for i, entry in s.entries:
    if i > 0: t.rows.add(-1, @[])
    t.firstRow.add(t.rows.len)
    t.rows.entryRows(i, entry, width, focused and i == t.selected)

# Scrolling and selection.

func maxTop(t: Transcript): int = max(0, t.rows.len - t.area.height)

proc scrollBy*(t: var Transcript, delta: int) =
  t.top = clamp(t.top + delta, 0, t.maxTop)
  t.follow = t.top >= t.maxTop

proc scrollToEnd*(t: var Transcript) =
  t.follow = true
  t.top = t.maxTop

proc reveal(t: var Transcript, entry: int) =
  ## Scrolls just enough to show the entry's first row.
  if entry < 0 or entry >= t.firstRow.len: return
  let row = t.firstRow[entry]
  if row < t.top: t.top = row
  elif row >= t.top + t.area.height: t.top = row - t.area.height + 1
  t.top = clamp(t.top, 0, t.maxTop)
  t.follow = t.top >= t.maxTop

func selectable(entry: Entry): bool = entry.kind in {EntryKind.Tool, EntryKind.Thinking}

proc moveSelection*(t: var Transcript, s: Session, delta: int) =
  ## Steps to the previous or next tool call or thought.
  var i = if t.selected < 0: (if delta > 0: -1 else: s.entries.len) else: t.selected
  while true:
    i += delta
    if i < 0 or i >= s.entries.len: return
    if s.entries[i].selectable:
      t.selected = i
      t.reveal(i)
      return

proc selectLast*(t: var Transcript, s: Session) =
  if t.selected >= 0 and t.selected < s.entries.len: return
  t.selected = -1
  t.moveSelection(s, -1)

proc toggle*(s: var Session, entry: int): bool =
  ## Expands or collapses an entry; false when it has nothing to show.
  if entry < 0 or entry >= s.entries.len or not s.entries[entry].expandable: return false
  s.entries[entry].expanded = not s.entries[entry].expanded
  true

proc entryAt*(t: Transcript, position: Position): Option[int] =
  ## The entry whose header row is under `position`.
  if not t.area.contains(position): return
  let row = t.top + position.y - t.area.y
  if row < t.rows.len and t.rows[row].header: some(t.rows[row].entry) else: none(int)

proc chipAt*(t: Transcript, position: Position): Option[string] =
  for chip in t.chips:
    if chip.area.contains(position): return some(chip.prompt)

# Rendering.

const logo = [" ▗▄▟██▙▄▖ ", "▟████████▙", " ▀▀▜██▛▀▀ ", "    ▐▌    "]

proc renderWelcome(t: var Transcript, frame: var Frame, area: Rect) =
  t.chips.setLen(0)
  var lines: seq[tuple[spans: seq[Span], chip: string]]
  for i, row in logo:
    let shade = interpolate(accentColor(), glowColor(), float(i) / float(logo.len) * 0.6)
    lines.add((@[initSpan(row, fg(if i == logo.high: subtle else: shade))], ""))
  lines.add((@[], ""))
  lines.add((shimmer("Canopy Agent", accentColor(), bold = true), ""))
  lines.add((@[initSpan("A scripted coding agent, drawn with Canopy.", muted())], ""))
  lines.add((@[initSpan("Nothing here touches your files or the network.", faintStyle())], ""))
  lines.add((@[], ""))
  lines.add((@[initSpan("Try one of these", faintStyle())], ""))
  for i in 0..2:
    lines.add((@[], ""))
    lines.add((@[], library[i].prompt))
  let top = area.y + max(0, (area.height - lines.len) div 2)
  for i, (spans, prompt) in lines:
    let y = top + i
    if y >= area.bottom: break
    var row = spans
    if prompt.len > 0:
      let width = displayWidth(prompt) + 4
      let x = area.x + max(0, (area.width - width) div 2)
      let chip = initRect(x, y, min(width, area.width), 1)
      let hot = chip.hovered
      let (fore, back) = if hot: (surface, accentColor()) else: (textColor, surfaceHigh)
      row = pill("› " & prompt, fore, back, bold = hot)
      t.chips.add((chip, prompt))
    let width = spansWidth(row)
    frame.renderWidget(initLine(row), initRect(area.x + max(0, (area.width - width) div 2), y,
      min(width, area.width), 1))

proc render*(t: var Transcript, frame: var Frame, area: Rect, s: Session, focused: bool) =
  ## Draws the transcript inside `area` (no frame). Keeps following the tail when asked to.
  t.chips.setLen(0)
  let content = initRect(area.x + 1, area.y, max(1, area.width - 3), area.height)
  t.area = content
  if s.entries.len == 0:
    t.rows.setLen(0)
    t.top = 0
    t.renderWelcome(frame, area)
    return
  t.build(s, content.width, focused)
  if t.follow: t.top = t.maxTop
  t.top = clamp(t.top, 0, t.maxTop)
  for i in 0..<content.height:
    let index = t.top + i
    if index >= t.rows.len: break
    let row = t.rows[index]
    let y = content.y + i
    if row.fill.isSome:
      frame.buffer[].setStyle(initRect(content.x + row.fillFrom, y,
        max(0, content.width - row.fillFrom), 1), initStyle().withBg(row.fill.get))
    frame.buffer[].setLine(content.x, y, initLine(row.spans), content.width)
    if row.header and s.entries[row.entry].expandable and
        initRect(content.x, y, content.width, 1).hovered:
      frame.tint(initRect(content.x, y, content.width, 1), surface)
  if t.rows.len > content.height:
    var state = initScrollbarState(t.rows.len).withPosition(t.top)
      .withViewportContentLength(content.height)
    frame.renderStatefulWidget(initScrollbar(ScrollbarOrientation.VerticalRight)
      .withThumbSymbol("┃").withTrackSymbol("│").withBeginSymbol(none(string))
      .withEndSymbol(none(string)).withThumbStyle(accent()).withTrackStyle(fg(line)),
      initRect(area.right - 1, area.y, 1, area.height), state)
