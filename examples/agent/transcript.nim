## The transcript: turns session entries into styled rows, wraps them to the panel width and
## draws the visible slice with a scrollbar. Rows are rebuilt every frame from the entries, so
## streaming text, spinners and expand/collapse need no bookkeeping beyond the scroll state. Each
## entry is one scroll item whose height is its row count.
import std/[monotimes, options, strutils, times]

import canopy
import canopy/ui/animation/index as animation
import style, session

type
  Row = object
    spans: seq[Span]
    header: bool ## Clicking the row toggles the entry.
    fill: Option[Color]
    fillFrom: int ## First column the fill covers.
  Chip* = tuple[area: Rect, prompt: string]
  Transcript* = object
    scroll*: ScrollState ## Follows the tail while new rows arrive.
    selected*: int ## Selected entry while the transcript has focus, or -1.
    area*: Rect ## Rows area of the last render.
    chips*: seq[Chip] ## Suggestion chips on the welcome screen.
    entries: seq[seq[Row]] ## Each entry's rows, after the blank row that separates it.
    heights: seq[int] ## Row count of each entry.

const
  outputLimit = 12 ## Output lines shown before "… N more lines".
  gutter = "  ⎿ " ## Leads the first line of a tool's or thought's body.
  indent = "    " ## Leads the lines after it.

func initTranscript*(): Transcript = Transcript(scroll: initScrollState(follow = true),
  selected: -1)

proc codeStyle(): Style = fg(scheme.info)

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
        result.add(initSpan(text[i + 2..<close], base.withFg(scheme.text).bold()))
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

proc wrap(spans: seq[Span], width: int): seq[seq[Span]] =
  for row in wrappedRows(initLine(spans), initStyle(), Alignment.Left, max(1, width), trim = true):
    result.add(row.toLine.spans)

proc clip(text: string, width: int): string =
  if displayWidth(text) <= width: text
  elif width <= 1: truncateWidth(text, max(0, width))
  else: truncateWidth(text, width - 1) & "…"

# Row builders.

proc add(rows: var seq[Row], spans: seq[Span], header = false,
    fill = none(Color), fillFrom = 0) =
  rows.add(Row(spans: spans, header: header, fill: fill, fillFrom: fillFrom))

proc paragraph(rows: var seq[Row], text: string, width: int, base: Style,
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
      rows.add(spans, fill = fill)
      firstRow = false

func toolName(kind: ToolKind): string =
  case kind
  of ToolKind.Read: "Read"
  of ToolKind.Search: "Search"
  of ToolKind.List: "List"
  of ToolKind.Shell: "Shell"
  of ToolKind.Edit: "Edit"
  of ToolKind.Write: "Write"

func expandable(entry: Entry): bool =
  case entry.kind
  of EntryKind.Tool: entry.status in {ToolStatus.Done, ToolStatus.Failed} and
    (entry.step.output.len > 0 or entry.step.diff.len > 0)
  of EntryKind.Thinking: entry.done
  else: false

proc elapsed(entry: Entry): Duration =
  (if entry.done: entry.finished else: clock) - entry.started

proc outputStyle(line: string): Style =
  if "[FAILED]" in line or "failed" in line.toLowerAscii: fg(scheme.error)
  elif "[OK]" in line or " passed" in line: fg(scheme.success)
  else: muted()

proc toolRows(rows: var seq[Row], entry: Entry, width: int, selected: bool) =
  let step = entry.step
  let (glyph, glyphColor) = case entry.status
    of ToolStatus.Pending, ToolStatus.Running: (spinner(), accentColor())
    of ToolStatus.Awaiting: ("?", scheme.warning)
    of ToolStatus.Done: ("✓", scheme.success)
    of ToolStatus.Failed: ("✗", scheme.error)
    of ToolStatus.Denied: ("⊘", scheme.faint)
    of ToolStatus.Interrupted: ("■", scheme.warning)
  var right: seq[Span]
  if entry.done and step.summary.len > 0 and entry.status in {ToolStatus.Done, ToolStatus.Failed}:
    right.add(initSpan(step.summary, if entry.status == ToolStatus.Failed: fg(scheme.error) else: muted()))
    right.add(initSpan("  "))
  if entry.status in {ToolStatus.Running, ToolStatus.Done, ToolStatus.Failed}:
    right.add(initSpan(formatDuration(entry.elapsed), faintStyle()))
  if entry.expandable:
    right.add(initSpan(if entry.expanded: "  ▾" else: "  ▸", faintStyle()))
  let name = toolName(step.tool)
  var left = @[initSpan(glyph & " ", fg(glyphColor).bold()),
    initSpan(name, (if entry.status == ToolStatus.Denied: faintStyle() else: muted()).bold()),
    initSpan("  ")]
  let room = width - spansWidth(left) - spansWidth(right) - 1
  let targetStyle = if entry.status == ToolStatus.Denied: faintStyle().crossedOut()
    else: fg(scheme.text)
  left.add(initSpan(clip(step.target, max(1, room)), targetStyle))
  let gap = max(1, width - spansWidth(left) - spansWidth(right))
  left.add(initSpan(repeat(' ', gap)))
  left.add(right)
  let fill = if selected: some(scheme.raisedSurface) else: none(Color)
  rows.add(left, header = true, fill = fill)

  let elbow = initSpan(gutter, faintStyle())
  case entry.status
  of ToolStatus.Awaiting:
    rows.add(@[elbow, initSpan("Waiting for your approval", fg(scheme.warning))])
    return
  of ToolStatus.Running, ToolStatus.Pending:
    rows.add(@[elbow] &
      shimmer(if step.tool == ToolKind.Shell: "Running…" else: "Working…", scheme.muted))
    return
  of ToolStatus.Denied:
    rows.add(@[elbow, initSpan("Denied", faintStyle())])
    return
  of ToolStatus.Interrupted:
    rows.add(@[elbow, initSpan("Interrupted", fg(scheme.warning))])
    return
  else: discard
  if not entry.expanded: return
  if step.diff.len > 0:
    let numberWidth = 4
    for line in step.diff:
      if line.sign == '@':
        rows.add(@[initSpan(indent), initSpan(clip(line.text, width - 4), fg(scheme.info).dim())])
        continue
      let number = if line.number > 0: align($line.number, numberWidth) else: repeat(' ', numberWidth)
      let (fill, style) = case line.sign
        of '+': (some(addBg), fg(addFg))
        of '-': (some(delBg), fg(delFg))
        else: (none(Color), muted())
      let text = clip(line.text, max(1, width - numberWidth - 8))
      rows.add(@[initSpan(indent), initSpan(number, faintStyle()),
        initSpan(" " & $line.sign & " ", style.bold()), initSpan(text, style)],
        fill = fill, fillFrom = 4)
  else:
    for i, line in step.output:
      let lead = initSpan(if i == 0: gutter else: indent, faintStyle())
      if i == outputLimit:
        rows.add(@[lead, initSpan("… " & $(step.output.len - outputLimit) & " more lines",
          faintStyle().italic())])
        break
      rows.add(@[lead, initSpan(clip(line, max(1, width - 4)), outputStyle(line))])

proc entryRows(rows: var seq[Row], entry: Entry, width: int, selected: bool) =
  case entry.kind
  of EntryKind.User:
    let bar = initSpan("▌ ", accent().withBg(scheme.surface))
    rows.paragraph(entry.text, width - 3, fg(scheme.text).withBg(scheme.surface),
      @[bar], @[bar], fill = some(scheme.surface))
  of EntryKind.Thinking:
    let fill = if selected: some(scheme.raisedSurface) else: none(Color)
    if not entry.done:
      rows.add(@[initSpan(orbit() & " ", accent())] & shimmer("Thinking", scheme.muted, bold = true) &
        @[initSpan("  " & formatDuration(entry.elapsed), faintStyle())], header = true)
    else:
      rows.add(@[initSpan("◇ ", faintStyle()), initSpan("Thought for " &
        formatDuration(entry.elapsed), muted().italic()),
        initSpan(if entry.expanded: "  ▾" else: "  ▸", faintStyle())], header = true, fill = fill)
    if not entry.done or entry.expanded:
      rows.paragraph(entry.text[0..<entry.shown], width, muted().italic(),
        @[initSpan(gutter, faintStyle())], @[initSpan(indent)])
  of EntryKind.Assistant:
    var text = entry.text[0..<entry.shown]
    rows.paragraph(text, width, fg(scheme.text), @[initSpan("◆ ", accent().bold())],
      @[initSpan("  ")])
    if not entry.done and rows.len > 0:
      rows[^1].spans.add(initSpan("▍", accent()))
  of EntryKind.Tool:
    rows.toolRows(entry, width, selected)
  of EntryKind.Notice:
    rows.add(@[initSpan("■ ", fg(scheme.warning)), initSpan(entry.text, fg(scheme.warning))])
  of EntryKind.Summary:
    let label = " " & entry.text & " "
    let side = max(2, (width - displayWidth(label)) div 2)
    rows.add(@[initSpan(repeat("─", side), fg(scheme.border)), initSpan(label, faintStyle()),
      initSpan(repeat("─", max(0, width - side - displayWidth(label))), fg(scheme.border))])

proc build(t: var Transcript, s: Session, width: int, focused: bool): int =
  ## Rebuilds every entry's rows and returns the total row count.
  t.entries.setLen(s.entries.len)
  t.heights.setLen(s.entries.len)
  for i, entry in s.entries:
    t.entries[i].setLen(0)
    if i > 0: t.entries[i].add(newSeq[Span]()) # Blank separator row.
    t.entries[i].entryRows(entry, width, focused and i == t.selected)
    t.heights[i] = t.entries[i].len
    result += t.heights[i]

# Selection.

proc reveal(t: var Transcript, entry: int) =
  ## Scrolls just enough to show the entry's first row.
  if entry < 0 or entry >= t.heights.len: return
  var row = if entry > 0: 1 else: 0
  for h in t.heights[0..<entry]: row += h
  t.scroll.reveal(row, 1)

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

proc anyCollapsed*(s: Session): bool =
  ## True when some tool call or thought could be expanded, so Ctrl+O expands rather than
  ## collapses.
  for entry in s.entries:
    if entry.expandable and not entry.expanded: return true

proc entryAt*(t: Transcript, position: Position): Option[int] =
  ## The entry whose header row is under `position`.
  if not t.area.contains(position): return
  let hit = itemAt(t.heights, t.scroll.offset, position.y - t.area.y)
  if hit.isSome and t.entries[hit.get.item][hit.get.row].header: some(hit.get.item)
  else: none(int)

proc chipAt*(t: Transcript, position: Position): Option[string] =
  ## The scenario prompt on the welcome row under `position`.
  for chip in t.chips:
    if chip.area.contains(position): return some(chip.prompt)

# Rendering.

const logo = [" ▗▄▟██▙▄▖ ", "▟████████▙", " ▀▀▜██▛▀▀ ", "    ▐▌    "]

proc renderWelcome(t: var Transcript, frame: var Frame, area: Rect) =
  ## The logo, a short introduction and a numbered list of scenarios. A short area drops the
  ## logo first, then the disclaimer, then the scenarios that do not fit.
  t.chips.setLen(0)
  var lines: seq[tuple[spans: seq[Span], scenario: int]]
  let listRows = library.len
  let showLogo = area.height >= logo.len + 1 + 6 + listRows
  let showNote = area.height >= 6 + listRows
  if showLogo:
    for i, row in logo:
      let shade = interpolate(accentColor(), glowColor(), float(i) / float(logo.len) * 0.6)
      lines.add((@[initSpan(row, fg(if i == logo.high: scheme.muted else: shade))], -1))
    lines.add((@[], -1))
  lines.add((shimmer("Canopy Agent", accentColor(), bold = true), -1))
  lines.add((@[initSpan("A scripted coding agent, drawn with Canopy.", muted())], -1))
  if showNote:
    lines.add((@[initSpan("Nothing here touches your files or the network.", faintStyle())], -1))
  lines.add((@[], -1))
  var shown = min(library.len, max(0, area.height - lines.len))
  if shown < library.len: shown = max(0, shown - 1) # Leave a row for the "more" line.
  for i in 0 ..< shown: lines.add((@[], i))
  if shown < library.len:
    lines.add((@[initSpan("+" & $(library.len - shown) & " more · ctrl+p", faintStyle())], -1))
  # Every scenario row has the same width, so the list lines up as one centered column.
  var widest = 0
  for scenario in library: widest = max(widest, displayWidth(scenario.prompt))
  let listWidth = min(widest + 5, area.width)
  let top = area.y + max(0, (area.height - lines.len) div 2)
  for i, (spans, scenario) in lines:
    let y = top + i
    if y >= area.bottom: break
    if scenario >= 0:
      let row = initRect(area.x + max(0, (area.width - listWidth) div 2), y, listWidth, 1)
      let hot = row.hovered
      let prompt = library[scenario].prompt
      if hot: frame.buffer[].setStyle(row, initStyle().withBg(scheme.raisedSurface))
      frame.buffer[].setLine(row.x, y, initLine(@[
        initSpan(" " & $(scenario + 1) & "  ", if hot: accent() else: faintStyle()),
        initSpan(prompt, if hot: accent() else: muted())]), row.width)
      t.chips.add((row, prompt))
      continue
    let width = spansWidth(spans)
    frame.renderWidget(initLine(spans), initRect(area.x + max(0, (area.width - width) div 2), y,
      min(width, area.width), 1))

proc render*(t: var Transcript, frame: var Frame, area: Rect, s: Session, focused: bool) =
  ## Draws the transcript inside `area` (no frame). Keeps following the tail when asked to.
  t.chips.setLen(0)
  let content = initRect(area.x + 1, area.y, max(1, area.width - 3), area.height)
  t.area = content
  if s.entries.len == 0:
    t.entries.setLen(0)
    t.heights.setLen(0)
    t.scroll.setExtent(0, content.height)
    t.renderWelcome(frame, area)
    return
  t.scroll.setExtent(t.build(s, content.width, focused), content.height)
  for slice in visibleSlices(t.heights, t.scroll.offset, content.height):
    for i in 0..<slice.rows:
      let row = t.entries[slice.item][slice.skip + i]
      let y = content.y + slice.y + i
      if row.fill.isSome:
        frame.buffer[].setStyle(initRect(content.x + row.fillFrom, y,
          max(0, content.width - row.fillFrom), 1), initStyle().withBg(row.fill.get))
      frame.buffer[].setLine(content.x, y, initLine(row.spans), content.width)
      if row.header and s.entries[slice.item].expandable and
          initRect(content.x, y, content.width, 1).hovered:
        frame.tint(initRect(content.x, y, content.width, 1), scheme.surface)
  if t.scroll.contentLength > content.height:
    var state = t.scroll.toScrollbarState
    frame.renderStatefulWidget(initScrollbar(ScrollbarOrientation.VerticalRight)
      .withThumbSymbol("┃").withTrackSymbol("│").withBeginSymbol(none(string))
      .withEndSymbol(none(string)).withThumbStyle(accent()).withTrackStyle(fg(scheme.border)),
      initRect(area.right - 1, area.y, 1, area.height), state)
