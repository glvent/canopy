## Canopy Agent: a coding-agent harness TUI driven by scripted runs. It shows how Canopy's
## widgets, interaction layer and animation fit together in one polished app: a streaming
## transcript with expandable tool calls, a plan and context side panel, a multi-line prompt,
## permission dialogs and a command palette. Nothing runs for real; there is no network access.
##
##   scripts/agent.sh                   # or: nim r examples/agent/agent.nim
##   scripts/agent.sh --autoplay        # start the first scenario at once
##   scripts/agent.sh --reduced-motion  # no spinners, shimmer or eased meters
##   scripts/agent.sh --square          # square pill ends if rounded ones show boxes
import std/[os, monotimes, options, strutils, times]

import canopy
import canopy/runtime/terminal/input
import canopy/ui/animation/index as animation
import canopy/ui/controls/index as controls
import style, session, transcript, sidebar, corners

let
  cmdPalette = actionId("agent.palette")
  cmdNew = actionId("agent.new")
  cmdRun = actionId("agent.run")
  cmdAuto = actionId("agent.auto-approve")
  cmdModel = actionId("agent.model")
  cmdExpand = actionId("agent.expand")
  cmdCollapse = actionId("agent.collapse")
  cmdSidebar = actionId("agent.sidebar")
  cmdAccent = actionId("agent.accent")
  cmdMotion = actionId("agent.motion")
  cmdQuit = actionId("agent.quit")
  allowOnce = actionId("agent.allow")
  allowAlways = actionId("agent.allow-always")
  denyTool = actionId("agent.deny")
  promptId = controlId("prompt")
  transcriptId = controlId("transcript")
  quitChord = parseChord("ctrl+c")

const
  sidebarMinWidth = 90 ## Narrower terminals hide the side panel.
  workspace = "~/timer-service"

var
  fm = initFocusManager()
  keys = block:
    var k = defaultKeymap()
    k.bindKey(GlobalContext, "ctrl+p", cmdPalette)
    # Chat convention: Enter sends, Alt+Enter (or Shift+Enter where the terminal reports it)
    # starts a new line.
    k.bindKey(TextAreaContext, "enter", TextSubmit, replace = true)
    k.bindKey(TextAreaContext, "alt+enter", TextNewline, replace = true)
    k.bindKey(TextAreaContext, "shift+enter", TextNewline, replace = true)
    k
  prompt = initTextAreaState(promptId)
  palette = initPaletteState(controlId("palette"))
  registry: CommandRegistry
  dialog = initDialogState(controlId("permission"), [])
  dialogTitle = ""
  dialogBody: Text
  dialogFor = -1 ## Entry the permission dialog was opened for.
  agent = initSession(getMonoTime())
  view = initTranscript()
  showSidebar = true
  shownContext = 0
  contextMeter = initTween(0.0, 0.0, DurationZero)
  dialogReveal = initTween(1.0, 1.0, DurationZero)
  toast = ""
  toastUntil: MonoTime
  quitting = false

proc theme(): ControlTheme =
  result = defaultTheme()
  result.text = fg(textColor)
  result.placeholder = faintStyle().italic()
  result.border = fg(line)
  result.focusedBorder = accent()
  result.label = accent().bold()
  result.help = faintStyle()
  result.shortcut = faintStyle()
  result.highlight = initStyle().withFg(accentColor()).withBg(surfaceHigh).bold()
  result.match = initStyle().bold().underlined()
  result.selection = initStyle().withBg(surfaceHigh)
  result.backdrop = fg(faint)
  result.marker = "› "

proc buildRegistry() =
  ## Rebuilt each time the palette opens, so descriptions show the current settings.
  var commands = @[command("new", "New session", cmdNew, description = "clear the transcript")]
  for i, scenario in library:
    commands.add(command("run-" & $i, "Run: " & scenario.title, cmdRun,
      description = scenario.prompt))
  commands.add([
    command("auto", "Toggle auto-approve", cmdAuto,
      description = if agent.autoApprove: "on" else: "off"),
    command("model", "Switch model", cmdModel, description = models[agent.model][0]),
    command("expand", "Expand all tool calls", cmdExpand),
    command("collapse", "Collapse all tool calls", cmdCollapse),
    command("sidebar", "Toggle side panel", cmdSidebar),
    command("accent", "Cycle accent color", cmdAccent, description = accentNames[accentIndex]),
    command("motion", "Toggle reduced motion", cmdMotion,
      description = if animator.reducedMotion: "on" else: "off"),
    command("quit", "Quit", cmdQuit, shortcut = "ctrl+c")])
  registry = initCommandRegistry(commands)

proc notify(message: string, now: MonoTime) =
  toast = message
  toastUntil = now + initDuration(seconds = 3)

proc send(text: string, now: MonoTime, scenario = none(Scenario)) =
  let text = text.strip
  if text.len == 0: return
  if agent.running:
    notify("The agent is busy. Press Esc to stop it first.", now)
    return
  agent.submit(text, now, scenario)
  view.scroll.scrollToEnd()
  view.selected = -1

# Permission dialog.

proc openPermission(index: int) =
  let step = agent.entries[index].step
  let what = case step.tool
    of ToolKind.Shell: "run a shell command"
    of ToolKind.Edit: "edit a file"
    of ToolKind.Write: "create a file"
    else: "use a tool"
  let shown = if step.tool == ToolKind.Shell: "$ " & step.target else: step.target
  var lines = @[initLine(initSpan("The agent wants to " & what & ":", fg(textColor))), initLine(""),
    initLine([initSpan("  "), initSpan(shown, fg(info).bold())])]
  if step.diff.len > 0:
    lines.add(initLine([initSpan("  "), initSpan(step.summary & " lines", faintStyle())]))
  lines.add(initLine(""))
  lines.add(initLine(initSpan("Always allow turns on auto-approve for this session.",
    faintStyle())))
  dialogTitle = "Allow " & (case step.tool
    of ToolKind.Shell: "Shell"
    of ToolKind.Edit: "Edit"
    of ToolKind.Write: "Write"
    else: "tool") & "?"
  dialogBody = initText(lines)
  dialog = initDialogState(controlId("permission"), [dialogButton("allow", "Allow", allowOnce),
    dialogButton("always", "Always allow", allowAlways), dialogButton("deny", "Deny", denyTool)])
  dialog.open(fm)
  dialogFor = index
  dialogReveal.cancel()
  dialogReveal = initTween(0.0, 1.0, initDuration(milliseconds = 200), easing = cubicOut,
    role = MotionRole.Decorative)
  animator.play(dialogReveal)

proc syncContext() =
  ## Eases the context meter toward the session's real use.
  let used = agent.contextUsed
  if used == shownContext: return
  shownContext = used
  contextMeter.cancel()
  contextMeter = initTween(contextMeter.value, used / contextLimit,
    initDuration(milliseconds = 400), easing = cubicOut, role = MotionRole.Decorative)
  animator.play(contextMeter)

# Rendering.

proc sidebarShown(area: Rect): bool = showSidebar and area.width >= sidebarMinWidth

proc barArea(full: Rect): Rect =
  ## The header and status bar row inset so their ends line up with the side panel's content, or
  ## with the transcript and prompt when the panel is hidden.
  let inset = if full.sidebarShown: 2 else: 3
  initRect(full.x + 1, full.y, max(0, full.width - inset), 1)

proc header(frame: var Frame, full: Rect) =
  let area = full.barArea
  var left = pill("◆ Canopy Agent", surface, accentColor())
  left.add(initSpan("  "))
  left.add(initSpan(agent.title, fg(textColor).bold()))
  let path = @[initSpan(" · " & workspace, faintStyle())]
  # Segments in display order with a priority each; the least important drop first when the
  # header is too narrow for all of them. The workspace path goes before any of them.
  var segments: seq[tuple[spans: seq[Span], rank: int]]
  if not full.sidebarShown:
    var done = 0
    for item in agent.plan:
      if item.state == PlanState.Done: inc done
    if agent.plan.len > 0:
      segments.add((@[initSpan("plan " & $done & "/" & $agent.plan.len & "   ", muted())], 1))
  if agent.entries.len > 0: # A fresh session has no time or tokens worth showing.
    segments.add((@[initSpan(formatDuration(clock - agent.started) & "   ", faintStyle())], 3))
    segments.add((@[initSpan(formatCount(agent.tokensIn + agent.tokensOut) & " tokens   ",
      faintStyle())], 2))
  segments.add((pill(models[agent.model][0], subtle, surfaceHigh, bold = false), 0))
  var room = area.width - spansWidth(left) - 2
  var keep = newSeq[bool](segments.len)
  for rank in 0..3:
    for i, segment in segments:
      if segment.rank == rank and spansWidth(segment.spans) <= room:
        keep[i] = true
        room -= spansWidth(segment.spans)
  if spansWidth(path) <= room: left.add(path)
  frame.buffer[].setLine(area.x, area.y, initLine(left), area.width)
  var right: seq[Span]
  for i, segment in segments:
    if keep[i]: right.add(segment.spans)
  let width = spansWidth(right)
  if width > 0:
    frame.buffer[].setLine(area.right - width, area.y, initLine(right), width)

proc statusBar(frame: var Frame, full: Rect) =
  let area = full.barArea
  let (badge, fore, back) = case agent.phase
    of Phase.Idle:
      if agent.running: (spinner() & " Working", surface, accentColor())
      else: ("● Ready", success, surfaceHigh)
    of Phase.Thinking: (spinner() & " Thinking", surface, accentColor())
    of Phase.Streaming: (spinner() & " Responding", surface, accentColor())
    of Phase.Running: (spinner() & " Running tool", surface, accentColor())
    of Phase.Awaiting: ("? Awaiting approval", surface, warning)
  var left = pill(badge, fore, back)
  left.add(initSpan("  "))
  let hints =
    if fm.isFocused(transcriptId): "↑↓: select · enter: expand · esc: back"
    elif agent.running: "esc: stop · tab: transcript · ctrl+p: commands"
    elif agent.entries.len == 0: "enter: send · ctrl+p: commands"
    else: "enter: send · tab: transcript · ctrl+p: commands"
  var right: seq[Span]
  if toast.len > 0 and clock < toastUntil:
    right.add(initSpan(toast, fg(warning)))
  elif agent.autoApprove:
    right.add(pill("auto-approve", surface, warning))
  let room = area.width - spansWidth(left) - spansWidth(right) - 2
  var used = 0
  for i, hint in pairs(hints.split(" · ")):
    let spans = (if i > 0: @[initSpan("  ")] else: @[]) & keyHints(hint)
    if used + spansWidth(spans) > room: break
    left.add(spans)
    used += spansWidth(spans)
  frame.buffer[].setLine(area.x, area.y, initLine(left), area.width)
  let width = min(spansWidth(right), area.width - spansWidth(left))
  if width > 0:
    frame.buffer[].setLine(area.right - width, area.y, initLine(right), width)

const promptRadius = 1.0
  ## Corner radius of the prompt box where the terminal shows images, as a fraction of the cell
  ## width: 0 is square, 1 is the largest curve a corner cell can hold.

proc promptBox(frame: var Frame, area: Rect, t: ControlTheme) =
  ## A raised band like the user messages in the transcript, with a bar on the left that lights
  ## up with focus. Where the terminal shows images its corners are rounded tiles and a row is
  ## left blank above and below it; elsewhere half-block top and bottom edges with blank corners
  ## notch its corners and leave half a row of space instead. Hints sit at the right of its last
  ## row.
  let smooth = corners.available()
  let band = if smooth: initRect(area.x + 1, area.y + 1, max(0, area.width - 3), area.height - 2)
    else: initRect(area.x + 1, area.y, max(0, area.width - 3), area.height)
  if band.width < 8 or band.height < (if smooth: 3 else: 5): return
  let body = if smooth: band else: initRect(band.x, band.y + 1, band.width, band.height - 2)
  let focused = fm.isFocused(promptId)
  let barColor = if focused: accentColor() else: line
  if not smooth: frame.renderWidget(filledBlock(surface), band)
  for y in body.y..<body.bottom:
    frame.buffer[].setStringn(band.x, y, "▌", 1, fg(barColor).withBg(surface))
  let hint =
    if agent.running: "esc to stop"
    elif focused and prompt.text.len > 0: "enter to send · alt+enter for newline"
    else: ""
  if hint.len > 0 and displayWidth(hint) + 6 < band.width:
    frame.buffer[].setStringn(band.right - displayWidth(hint) - 2, body.bottom - 1, hint,
      displayWidth(hint), faintStyle())
  let placeholder = if agent.running: "The agent is working. You can type your next message."
    else: "Ask the agent to fix, build or explain something"
  frame.renderControl(fm, initTextArea(placeholder, t).withWrap(),
    initRect(band.x + 2, body.y + 1, band.width - 4, body.height - 2), prompt)
  frame.tint(body, surface)
  if smooth: frame.roundCorners(band, surface, some(barColor), promptRadius)

proc render(frame: var Frame) =
  let area = frame.area
  let t = theme()
  let rows = vertical([length(1), length(1), fill(), length(1)]).split(area)
  frame.header(rows[0])
  var main = rows[2]
  let focused = fm.isFocused(transcriptId)
  let split = area.sidebarShown
  # The main column, a gap, a divider and the side panel.
  var divider = -1
  if split:
    let columns = horizontal([fill(), length(1), length(1), length(sidebar.width)]).split(rows[2])
    main = columns[0]
    divider = columns[2].x
    frame.render(columns[3], agent, contextMeter.value)
  # The prompt grows with its wrapped rows; its text is 7 cells narrower than the column.
  let promptRows = clamp(prompt.wrappedLineCount(main.width - 7), 1, 6) + 4
  let body = vertical([fill(), length(promptRows)]).split(main)
  if split:
    for y in rows[2].y..<rows[2].bottom:
      let style = if focused and y < body[1].y: accent() else: fg(line)
      frame.buffer[].setStringn(divider, y, "│", 1, style)
  let modal = dialog.isOpen or palette.isOpen
  let pointer = hoverPoint
  if modal: hoverPoint = none(Position) # No hover feedback under a modal.
  fm.register(transcriptId, body[0])
  view.render(frame, body[0], agent, focused)
  frame.promptBox(body[1], t)
  frame.statusBar(rows[3])
  hoverPoint = pointer
  let commands = initPalette(placeholder = "Search commands", theme = t)
  frame.renderControl(fm, commands, area, palette, registry)
  if palette.isOpen:
    frame.tint(commands.popupArea(area, palette.matches(registry).len), surface)
  let permission = initDialog(dialogTitle, dialogBody, t).withSize(62, 0)
    .withReveal(dialogReveal.value)
  frame.renderControl(fm, permission, area, dialog)
  if dialog.isOpen: frame.tint(permission.dialogArea(dialog, area), surface)
  # Controls clear their own areas, so the app background goes in last, under everything.
  frame.tint(area, base)

# Events.

proc perform(r: EventResult, now: MonoTime) =
  if r.action.isNone: return
  let a = r.action.get
  if a == TextSubmit:
    let text = prompt.text
    if text.strip.len > 0 and not agent.running:
      prompt.setText("")
    send(text, now)
  elif a == allowOnce: agent.approve(now)
  elif a == allowAlways: agent.approve(now, always = true)
  elif a == denyTool: agent.deny(now)
  elif a == cmdNew:
    agent.clear(now)
    view = initTranscript()
    fm.focus(promptId)
  elif a == cmdRun:
    let index = parseInt(r.subject.split('-')[^1])
    send(library[index].prompt, now, some(library[index]))
  elif a == cmdAuto:
    agent.autoApprove = not agent.autoApprove
    notify("Auto-approve " & (if agent.autoApprove: "on" else: "off"), now)
  elif a == cmdModel:
    agent.model = (agent.model + 1) mod models.len
    notify("Model: " & models[agent.model][0], now)
  elif a == cmdExpand: agent.setExpanded(true)
  elif a == cmdCollapse: agent.setExpanded(false)
  elif a == cmdSidebar: showSidebar = not showSidebar
  elif a == cmdAccent: accentIndex = (accentIndex + 1) mod accentNames.len
  elif a == cmdMotion:
    animator.reducedMotion = not animator.reducedMotion
    notify("Reduced motion " & (if animator.reducedMotion: "on" else: "off"), now)
  elif a == cmdQuit: quitting = true

proc handleTranscript(route: Route, now: MonoTime): EventResult =
  let event = route.event
  if event.kind == input.EventKind.Mouse:
    case event.mouse.kind
    of MouseEventKind.ScrollUp: view.scroll.scrollBy(-3); return consumed()
    of MouseEventKind.ScrollDown: view.scroll.scrollBy(3); return consumed()
    else: discard
    let click = event.clickPosition
    if click.isNone: return consumed(false)
    let chip = view.chipAt(click.get)
    if chip.isSome:
      send(chip.get, now)
      fm.focus(promptId)
      return consumed()
    let entry = view.entryAt(click.get)
    if entry.isSome:
      view.selected = entry.get
      discard agent.toggle(entry.get)
    return consumed()
  if not event.isPress: return
  let page = max(1, view.area.height - 2)
  case event.key.code
  of KeyCode.Up: view.moveSelection(agent, -1)
  of KeyCode.Down: view.moveSelection(agent, 1)
  of KeyCode.PageUp: view.scroll.scrollBy(-page)
  of KeyCode.PageDown: view.scroll.scrollBy(page)
  of KeyCode.Home: view.scroll.scrollTo(0)
  of KeyCode.End: view.scroll.scrollToEnd()
  of KeyCode.Enter:
    if not agent.toggle(view.selected): return
  else:
    if event.key.text == " ":
      if not agent.toggle(view.selected): return
    else: return
  consumed()

proc handle(event: input.Event): bool =
  ## Returns false to quit.
  let now = getMonoTime()
  clock = now
  if event.isPress and chordOf(event.key) == quitChord: return false
  if event.kind == input.EventKind.Mouse:
    hoverPoint = some(initPosition(event.mouse.column, event.mouse.row))
  let wasFocused = fm.focused
  let route = fm.route(event)
  var r = palette.handle(registry, fm, route, keys)
  if not r.consumed: r = dialog.handle(fm, route, keys)
  if not r.consumed and route.allowsApplication:
    r = prompt.handle(route, keys)
    if not r.consumed and route.targets(transcriptId): r = handleTranscript(route, now)
  if not r.consumed: r = fm.handleTraversal(route, keys)
  if not r.consumed:
    let action = keys.resolveApplication(route)
    if action == some(cmdPalette):
      buildRegistry()
      palette.open(fm)
      r = consumed()
  perform(r, now)
  if agent.entries.len == 0 and fm.isFocused(transcriptId): fm.focus(promptId) # Nothing to select.
  if fm.focused != wasFocused and fm.isFocused(transcriptId): view.selectLast(agent)
  if quitting: return false
  if r.consumed or route.modal.isSome or not event.isPress: return true
  if event.key.code == KeyCode.Escape:
    if agent.running: agent.stop(now)
    elif fm.isFocused(transcriptId): fm.focus(promptId)
  elif event.key.text == "q" and not fm.isFocused(promptId) and
      (event.key.modifiers * {KeyModifier.Control, KeyModifier.Alt}) == {}:
    return false
  true

proc run() =
  var capabilities = defaultInputCapabilities()
  capabilities.mouseCapture = true
  capabilities.bracketedPaste = true
  buildRegistry()
  withTerminal(terminal, initAnsiBackend()):
    defer: corners.release()
    withInput(events, initInput(capabilities = capabilities, rawMode = false)):
      fm.focus(promptId)
      if "--autoplay" in commandLineParams():
        send(library[0].prompt, getMonoTime(), some(library[0]))
      while true:
        let now = getMonoTime()
        clock = now
        var timeout = agent.update(now)
        if agent.awaiting.isSome and not dialog.isOpen and dialogFor != agent.entries.high:
          openPermission(agent.entries.high)
        if not dialog.isOpen and agent.phase != Phase.Awaiting: dialogFor = -1
        syncContext()
        discard animator.advance(now)
        corners.updateSize(terminal.windowSize())
        discard terminal.drawInteractive(fm, frame):
          render(frame)
        if motion() and (agent.running or agent.entries.len == 0):
          timeout.wakeWithin(spinnerMs)
        if toast.len > 0:
          if clock < toastUntil: timeout.wakeWithin(int((toastUntil - clock).inMilliseconds) + 1)
          else: toast = ""
        let wake = animator.nextWake(getMonoTime())
        if wake.isSome:
          timeout.wakeWithin(int((wake.get.inNanoseconds + 999_999) div 1_000_000))
        let event = events.poll(timeout)
        if events.eof: break
        if event.isSome:
          discard animator.advance(getMonoTime())
          if not handle(event.get): break

let params = commandLineParams()
if "--round" in params: roundCaps = true
if "--square" in params: roundCaps = false
if "--reduced-motion" in params: animator.reducedMotion = true
run()
