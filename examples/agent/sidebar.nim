## The side panel: the agent's plan, context use, token rate, touched files and session stats.
import std/strutils

import canopy
import canopy/ui/animation/index as animation
import style, session

const width* = 34

proc planRows(s: Session): seq[seq[Span]] =
  if s.plan.len == 0:
    return @[@[initSpan("No plan yet", faintStyle().italic())]]
  for item in s.plan:
    case item.state
    of PlanState.Done:
      result.add(@[initSpan("✓ ", fg(scheme.success)), initSpan(item.text, faintStyle().crossedOut())])
    of PlanState.Active:
      let glyph = if s.running: orbit() else: "◐"
      result.add(@[initSpan(glyph & " ", accent().bold()), initSpan(item.text, fg(scheme.text).bold())])
    of PlanState.Todo:
      result.add(@[initSpan("○ ", faintStyle()), initSpan(item.text, muted())])

proc renderLines(frame: var Frame, area: Rect, lines: seq[seq[Span]]) =
  for i, spans in lines:
    if i >= area.height: break
    frame.buffer[].setLine(area.x, area.y + i, initLine(spans), area.width)

proc rightAligned(left: seq[Span], right: seq[Span], width: int): seq[Span] =
  result = left
  result.add(initSpan(repeat(' ', max(1, width - spansWidth(left) - spansWidth(right)))))
  result.add(right)

proc renderBar(frame: var Frame, area: Rect, ratio: float) =
  ## A thin meter: accent cells fade toward the glow color as they fill.
  let filled = int(float(area.width) * clamp(ratio, 0.0, 1.0) + 0.5)
  for x in 0..<area.width:
    let style = if x < filled:
        fg(interpolate(accentColor(), glowColor(), float(x) / float(max(1, area.width)) * 0.5))
      else: fg(scheme.border)
    frame.buffer[].setStringn(area.x + x, area.y, "━", 1, style)

proc heading(frame: var Frame, x, y, width: int, title: string, detail = "") =
  var spans = @[initSpan(title.toUpperAscii, muted().bold())]
  if detail.len > 0: spans.add(initSpan(" " & detail, faintStyle()))
  frame.buffer[].setLine(x, y, initLine(spans), width)

proc render*(frame: var Frame, area: Rect, s: Session, contextRatio: float) =
  ## `contextRatio` is the tweened context use, so the meter glides instead of jumping.
  ## Sections are stacked under quiet headings and cut off at the bottom of `area`.
  let inner = initRect(area.x + 1, area.y, max(1, area.width - 2), area.height)
  var y = inner.y
  template section(title: string, detail: string, body: untyped) =
    if y < inner.bottom:
      frame.heading(inner.x, y, inner.width, title, detail)
      inc y
      body
      inc y

  let plan = s.planRows
  var doneCount = 0
  for item in s.plan:
    if item.state == PlanState.Done: inc doneCount
  let planDetail = if s.plan.len > 0: $doneCount & "/" & $s.plan.len else: ""
  section("Plan", planDetail):
    let shown = min(plan.len, max(0, inner.bottom - y))
    frame.renderLines(initRect(inner.x, y, inner.width, shown), plan)
    y += shown

  section("Context", ""):
    if inner.bottom - y >= 3:
      let used = s.contextUsed
      frame.renderLines(initRect(inner.x, y, inner.width, 1), @[rightAligned(
        @[initSpan(formatCount(used), fg(scheme.text).bold()), initSpan(" / " &
          formatCount(contextLimit), faintStyle())],
        @[initSpan($int(contextRatio * 100 + 0.5) & "%", accent())], inner.width)])
      frame.renderBar(initRect(inner.x, y + 1, inner.width, 1), contextRatio)
      let rate = @[initSpan("tokens/s ", faintStyle()),
        initSpan(align($(s.tokenSamples[^1] * 1000 div 400), 3), muted())]
      let sparkWidth = max(0, inner.width - spansWidth(rate) - 2)
      var peak = 1
      for v in s.tokenSamples: peak = max(peak, v)
      frame.renderWidget(initSparkline(s.tokenSamples).withStyle(fg(accentColor()).dim())
        .withMax(uint64(max(peak, 30))), initRect(inner.x, y + 2, sparkWidth, 1))
      frame.renderLines(initRect(inner.right - spansWidth(rate), y + 2, spansWidth(rate), 1),
        @[rate])
      y += 3

  var fileLines: seq[seq[Span]]
  for file in s.files:
    let stats = @[initSpan("+" & $file.added, fg(scheme.success)), initSpan(" "),
      initSpan("-" & $file.removed, fg(scheme.error))]
    let room = inner.width - spansWidth(stats) - 1
    var path = file.path
    if displayWidth(path) > room: path = "…" & path[max(0, path.len - room + 1)..^1]
    fileLines.add(rightAligned(@[initSpan(path, fg(scheme.text))], stats, inner.width))
  if fileLines.len == 0: fileLines.add(@[initSpan("No changes yet", faintStyle().italic())])
  section("Files", if s.files.len > 0: $s.files.len else: ""):
    let shown = min(min(fileLines.len, 6), max(0, inner.bottom - y))
    frame.renderLines(initRect(inner.x, y, inner.width, shown), fileLines)
    y += shown

  let approve = if s.autoApprove: @[initSpan("on", fg(scheme.warning).bold())]
    else: @[initSpan("ask", muted())]
  section("Session", ""):
    let info = initRect(inner.x, y, inner.width, max(0, inner.bottom - y))
    frame.renderLines(info, @[
      rightAligned(@[initSpan("Model", faintStyle())],
        @[initSpan(models[s.model][0], fg(scheme.text))], info.width),
      rightAligned(@[initSpan("Tools run", faintStyle())], @[initSpan($s.toolsRun, fg(scheme.text))],
        info.width),
      rightAligned(@[initSpan("Tokens", faintStyle())], @[initSpan(formatCount(s.tokensIn) &
        " in · " & formatCount(s.tokensOut) & " out", fg(scheme.text))], info.width),
      rightAligned(@[initSpan("Cost", faintStyle())], @[initSpan("$" &
        formatFloat(s.cost, ffDecimal, 3), fg(scheme.text))], info.width),
      rightAligned(@[initSpan("Auto-approve", faintStyle())], approve, info.width)])
