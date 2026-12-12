## Canopy Agent: a coding-agent harness TUI driven by scripted runs. It shows how Canopy's
## widgets, interaction layer and animation fit together in one app: a streaming transcript with
## expandable tool calls, a multi-line prompt, a status line, permission dialogs, a command
## palette and a plan and context panel on demand. Nothing runs for real; there is no network
## access.
##
##   scripts/agent.sh                   # or: nim r examples/agent/agent.nim
##   scripts/agent.sh --autoplay        # start the first scenario at once
##   scripts/agent.sh --reduced-motion  # no spinners, shimmer or eased meters
##   scripts/agent.sh --record out.cast # save the session as an asciicast (.svg, .json too)
##   scripts/agent.sh test              # drive every UI path in a pseudo-terminal
import std/[json, os, monotimes, options, strutils, times]

import canopy
import canopy/runtime/terminal/[input, capture]
import canopy/ui/animation/index as animation
import canopy/ui/controls/index as controls
import canopy/ui/app
import canopy/runtime/backends/recording as recorder
import style, session, transcript, sidebar

let
  cmdPalette = actionId("agent.palette")
  cmdNew = actionId("agent.new")
  cmdRun = actionId("agent.run")
  cmdAuto = actionId("agent.auto-approve")
  cmdModel = actionId("agent.model")
  cmdExpand = actionId("agent.expand")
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
  sidebarMinWidth = 110 ## Narrower terminals hide the side panel.
  columnWidth = 100 ## The transcript and prompt column never grows wider.
  panelGap = 3 ## Cells between the column and the side panel; the scrollbar takes the first.
  workspace = "~/timer-service"

var
  keys = block:
    var k = defaultKeymap()
    k.bindKey(GlobalContext, "ctrl+p", cmdPalette)
    k.bindKey(GlobalContext, "ctrl+o", cmdExpand)
    k.bindKey(GlobalContext, "ctrl+b", cmdSidebar)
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
  committed = 0
  agent = initSession(getMonoTime())
  view = initTranscript()
  showSidebar = false
  shownContext = 0
  contextMeter = initTween(0.0, 0.0, DurationZero)
  dialogReveal = initTween(1.0, 1.0, DurationZero)
  toasts = initToastQueue(limit = 1)
  screen: Rect ## The terminal area of the last frame.
  quitting = false

proc theme(): ControlTheme =
  ## The control styles follow the palette; a few quieter choices override them.
  result = controlTheme(scheme)
  result.placeholder = faintStyle().italic()
  result.label = accent().bold()
  result.help = faintStyle()
  result.match = initStyle().bold().underlined()
  result.backdrop = fg(scheme.faint)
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
    command("expand", "Expand or collapse tool calls", cmdExpand, shortcut = "ctrl+o"),
    command("sidebar", "Toggle side panel", cmdSidebar, shortcut = "ctrl+b"),
    command("accent", "Cycle accent color", cmdAccent, description = accentNames[accentIndex]),
    command("motion", "Toggle reduced motion", cmdMotion,
      description = if animator.reducedMotion: "on" else: "off"),
    command("quit", "Quit", cmdQuit, shortcut = "ctrl+c")])
  registry = initCommandRegistry(commands)

proc notify(message: string, now: MonoTime) =
  toasts.push(message, now)

proc send(text: string, now: MonoTime, scenario = none(Scenario)) =
  let text = text.strip
  if text.len == 0: return
  if agent.running:
    notify("The agent is busy. Press Esc to stop it first.", now)
    return
  agent.submit(text, now, scenario)
  view.box.scroll.scrollToEnd()
  view.selected = -1

# Permission dialog.

proc openPermission(index: int) =
  let step = agent.entries[index].step
  let shown = if step.tool == ToolKind.Shell: "$ " & step.target else: step.target
  var lines = @[initLine(initSpan(shown, fg(scheme.info).bold()))]
  if step.tool == ToolKind.Shell:
    lines.add(initLine(initSpan("in " & workspace, faintStyle())))
  if step.diff.len > 0:
    let counted = if step.summary.endsWith("lines"): step.summary else: step.summary & " lines"
    lines.add(initLine(initSpan(counted, faintStyle())))
    # A preview of the first changed lines, in the transcript's diff colors.
    const previewRows = 4
    const previewWidth = 50
    var changed = 0
    for line in step.diff:
      if line.sign notin {'+', '-'}: continue
      if changed == previewRows: break
      inc changed
      let (fore, back) = if line.sign == '+': (addFg, addBg) else: (delFg, delBg)
      var text = $line.sign & " " & line.text
      if displayWidth(text) > previewWidth: text = truncateWidth(text, previewWidth - 1) & "…"
      text.add(spaces(previewWidth - displayWidth(text)))
      lines.add(initLine(initSpan(text, initStyle().withFg(fore).withBg(back))))
    var rest = 0
    for line in step.diff:
      if line.sign in {'+', '-'}: inc rest
    if rest > changed:
      lines.add(initLine(initSpan("… " & $(rest - changed) & " more changed lines",
        faintStyle())))
  dialogTitle = case step.tool
    of ToolKind.Shell: "Allow shell command?"
    of ToolKind.Edit: "Allow edit?"
    of ToolKind.Write: "Allow new file?"
    else: "Allow tool?"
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

type Layout = object
  header, status, bars: Rect ## `bars` is the row width the header and status line share.
  transcript, prompt: Rect
  panel: Rect ## Empty when the side panel is hidden.

proc panelShown(area: Rect): bool = showSidebar and area.width >= sidebarMinWidth

proc layout(area: Rect): Layout =
  ## A centered group: the transcript and prompt column, capped at `columnWidth`, and the side
  ## panel to its right when shown. The header and status line span the whole group.
  let rows = vertical([length(1), length(1), fill(), length(1)]).split(area)
  let margin = if area.width >= 24: 2 else: 0
  let panel = area.panelShown
  let groupWidth = min(area.width - 2 * margin,
    columnWidth + (if panel: sidebar.width + panelGap else: 0))
  let groupX = area.x + (area.width - groupWidth) div 2
  var column = initRect(groupX, rows[2].y, groupWidth, rows[2].height)
  if panel:
    result.panel = initRect(groupX + groupWidth - sidebar.width, rows[2].y, sidebar.width,
      rows[2].height)
    column.width = result.panel.x - panelGap - groupX
  result.bars = initRect(groupX, 0, groupWidth - (if panel: 1 else: 0), 1)
  result.header = initRect(result.bars.x, rows[0].y, result.bars.width, rows[0].height)
  result.status = initRect(result.bars.x, rows[3].y, result.bars.width, rows[3].height)
  # The prompt grows with its wrapped rows; its text is 6 cells narrower than the column.
  let promptRows = clamp(prompt.wrappedLineCount(max(1, column.width - 6)), 1, 6) + 2
  let parts = vertical([fill(), length(1), length(promptRows)]).split(column)
  # The transcript reaches one cell further on each side: its rows have a one-cell left inset
  # and its scrollbar sits just right of the column.
  let left = max(area.x, column.x - 1)
  let right = min(area.right, column.right + 1)
  result.transcript = initRect(left, parts[0].y, max(0, right - left), parts[0].height)
  result.prompt = parts[2]

proc fitRight(frame: var Frame, area: Rect, spans: seq[Span]) =
  let width = min(spansWidth(spans), area.width)
  if width > 0: frame.buffer[].setLine(area.right - width, area.y, initLine(spans), width)

proc header(frame: var Frame, area: Rect) =
  let left = @[initSpan("◆ canopy", accent().bold()), initSpan("  "),
    initSpan(agent.title, muted())]
  let model = @[initSpan(models[agent.model][0], faintStyle())]
  frame.buffer[].setLine(area.x, area.y, initLine(left), area.width)
  if spansWidth(left) + spansWidth(model) + 2 <= area.width: frame.fitRight(area, model)

proc phaseSpans(): seq[Span] =
  let busy = case agent.phase
    of Phase.Idle: (if agent.running: "Working" else: "")
    of Phase.Thinking: "Thinking"
    of Phase.Streaming: "Responding"
    of Phase.Running: "Running tool"
    of Phase.Awaiting: ""
  if agent.phase == Phase.Awaiting:
    @[initSpan("? Awaiting approval", fg(scheme.warning).bold())]
  elif busy.len > 0: @[initSpan(spinner() & " ", accent()), initSpan(busy, fg(scheme.text))]
  else: @[initSpan("● ", fg(scheme.success)), initSpan("Ready", muted())]

proc statusBar(frame: var Frame, area: Rect) =
  ## The phase on the left, then session facts; key hints, or a passing message, on the right.
  ## Every item has a rank, and the least important drop first when the row is too narrow.
  let phase = phaseSpans()
  type Item = tuple[spans: seq[Span], rank: int, right: bool]
  var items: seq[Item]
  if agent.autoApprove: items.add((@[initSpan("auto-approve", fg(scheme.warning))], 0, false))
  var done = 0
  for item in agent.plan:
    if item.state == PlanState.Done: inc done
  if agent.plan.len > 0:
    items.add((@[initSpan("plan " & $done & "/" & $agent.plan.len, faintStyle())], 2, false))
  if agent.entries.len > 0: # A fresh session has no context, time or tokens worth showing.
    let percent = int(agent.contextUsed / contextLimit * 100 + 0.5)
    items.add((@[initSpan($percent & "% context", faintStyle())], 3, false))
  if toasts.len > 0 and clock < toasts.items[^1].until:
    items.add((@[initSpan(toasts.items[^1].text, fg(scheme.text))], 0, true))
  else:
    let hints =
      if dialog.isOpen: "enter: allow · esc: deny"
      elif palette.isOpen: "enter: run · esc: close"
      elif fm.isFocused(transcriptId): "enter: expand · esc: back"
      elif agent.running: "esc: stop"
      elif fm.isFocused(promptId) and prompt.text.len > 0: "alt+enter: new line"
      else: "ctrl+p: commands"
    for i, hint in keyHints(hints): items.add((hint, [1, 4][min(i, 1)], true))
  # Keep items by rank while they fit, each with room for its separator.
  var room = area.width - spansWidth(phase)
  var keep = newSeq[bool](items.len)
  for rank in 0..7:
    for i, item in items:
      if item.rank == rank and spansWidth(item.spans) + 3 <= room:
        keep[i] = true
        room -= spansWidth(item.spans) + 3
  var left = phase
  var right: seq[Span]
  for i, item in items:
    if not keep[i]: continue
    if item.right:
      if right.len > 0: right.add(initSpan("   "))
      right.add(item.spans)
    else:
      left.add(initSpan(if left.len == phase.len: "   " else: " · ", faintStyle()))
      left.add(item.spans)
  frame.buffer[].setLine(area.x, area.y, initLine(left), area.width)
  frame.fitRight(area, right)

proc promptBox(frame: var Frame, area: Rect, t: ControlTheme) =
  ## A rounded box that lights up with focus, with a `›` before the text.
  if area.width < 8 or area.height < 3: return
  let focused = fm.isFocused(promptId)
  let border = if focused: accent() else: fg(scheme.border)
  frame.renderWidget(borderedBlock().withBorderType(BorderType.Rounded).withBorderStyle(border),
    area)
  let inner = initRect(area.x + 2, area.y + 1, area.width - 4, area.height - 2)
  frame.buffer[].setStringn(inner.x, inner.y, "›", 1, if focused: accent().bold() else: faintStyle())
  let placeholder = if agent.running: "Type your next message"
    else: "Ask the agent to fix, build or explain something"
  frame.renderControl(fm, initTextArea(placeholder, t).withWrap(),
    initRect(inner.x + 2, inner.y, max(1, inner.width - 2), inner.height), prompt)

proc paintButtons(frame: var Frame) =
  ## Restyles the dialog's buttons as solid labels: the focused one filled with the accent,
  ## the others with the raised surface. Brackets and arrows go; the fill shows focus.
  for i in 0..dialog.buttons.high:
    let area = dialog.buttons[i].state.area
    if area.isEmpty: continue
    let id = dialog.buttonId(i)
    let style = if fm.isFocused(id): fg(scheme.background).withBg(accentColor()).bold()
      elif fm.hovered(id): fg(scheme.text).withBg(scheme.border)
      else: fg(scheme.text).withBg(scheme.raisedSurface)
    let label = "  " & dialog.buttons[i].label & "  "
    frame.buffer[].setStringn(area.x, area.y, label, area.width, style)

proc render(frame: var Frame) =
  let area = frame.area
  screen = area
  let t = theme()
  let l = area.layout
  frame.header(l.header)
  let focused = fm.isFocused(transcriptId)
  if not l.panel.isEmpty: frame.render(l.panel, agent, contextMeter.value)
  if committed == 0: fm.register(transcriptId, l.transcript)
  if committed == 0: view.render(frame, l.transcript, agent, focused)
  elif committed < agent.entries.len:
    var live = Session(entries: agent.entries[committed..^1])
    view.render(frame, l.transcript, live, focused)
  frame.promptBox(l.prompt, t)
  frame.statusBar(l.status)
  let commands = initPalette(placeholder = "Search commands", theme = t)
  frame.renderControl(fm, commands, area, palette, registry)
  if palette.isOpen:
    frame.tint(commands.popupArea(area, palette.matches(registry).len), scheme.surface)
  let permission = initDialog(dialogTitle, dialogBody, t).withSize(62, 0)
    .withReveal(dialogReveal.value)
  frame.renderControl(fm, permission, area, dialog)
  if dialog.isOpen:
    frame.paintButtons()
    frame.tint(permission.dialogArea(dialog, area), scheme.surface)
  # Controls clear their own areas, so the app background goes in last, under everything.
  frame.tint(area, scheme.background)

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
    committed = 0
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
  elif a == cmdExpand:
    if agent.entries.len > 0: agent.setExpanded(agent.anyCollapsed)
  elif a == cmdSidebar:
    showSidebar = not showSidebar
    if showSidebar and not screen.panelShown:
      notify("The side panel needs a terminal " & $sidebarMinWidth & " columns wide", now)
  elif a == cmdAccent: cycleAccent()
  elif a == cmdMotion:
    animator.reducedMotion = not animator.reducedMotion
    notify("Reduced motion " & (if animator.reducedMotion: "on" else: "off"), now)
  elif a == cmdQuit: quitting = true

proc handleTranscript(route: Route, now: MonoTime): EventResult =
  let event = route.event
  if event.kind == input.EventKind.Mouse:
    if view.box.handleScroll(event, now, step = 3): return consumed()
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
  case event.key.code
  of KeyCode.Up: view.moveSelection(agent, -1)
  of KeyCode.Down: view.moveSelection(agent, 1)
  of KeyCode.PageUp, KeyCode.PageDown, KeyCode.Home, KeyCode.End:
    discard view.box.handleScroll(event, now)
  of KeyCode.Enter:
    if not agent.toggle(view.selected): return
  else:
    if event.key.text == " ":
      if not agent.toggle(view.selected): return
    else: return
  consumed()

proc handle(event: input.Event): bool =
  ## Returns false to quit.
  let now = clock
  if event.isPress and chordOf(event.key) == quitChord: return false
  let wasFocused = fm.focused
  let route = fm.route(event)
  var r = palette.handle(registry, fm, route, keys)
  if not r.consumed: r = dialog.handle(fm, route, keys)
  if not r.consumed and route.modal.isNone and agent.entries.len == 0 and
      fm.isFocused(promptId) and prompt.text.len == 0 and event.isPress and
      (event.key.modifiers * {KeyModifier.Control, KeyModifier.Alt}) == {} and
      event.key.text.len == 1 and event.key.text[0] in {'1'..'9'}:
    # On the welcome screen a digit runs the scenario with that number.
    let index = ord(event.key.text[0]) - ord('1')
    if index < library.len:
      send(library[index].prompt, now, some(library[index]))
      r = consumed()
  if not r.consumed and route.allowsApplication:
    r = prompt.handle(route, keys)
    if committed == 0 and not r.consumed and route.targets(transcriptId): r = handleTranscript(route, now)
  if not r.consumed: r = fm.handleTraversal(route, keys)
  if not r.consumed and route.modal.isNone:
    # App shortcuts wait while a dialog or the palette is open.
    let action = keys.resolveApplication(route)
    if action == some(cmdPalette):
      buildRegistry()
      palette.open(fm)
      r = consumed()
    elif action.isSome and action.get in [cmdExpand, cmdSidebar]:
      r = emitted(action.get, "")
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

proc prepare*() =
  ## Builds the palette and focuses the prompt; call once before `runLoop`.
  buildRegistry()
  fm.focus(promptId)

proc autoplay*(now: MonoTime) =
  ## Starts the first scenario.
  send(library[0].prompt, now, some(library[0]))

proc runLoop*[B, S](app: var App[B, S], captured: OutputCapture = nil) =
  ## Runs until the user quits or input ends. `App` owns the clock and every animator advance.
  while not app.done:
    clock = app.now
    var timeout = agent.update(clock)
    if agent.awaiting.isSome and not dialog.isOpen and dialogFor != agent.entries.high:
      openPermission(agent.entries.high)
    if not dialog.isOpen and agent.phase != Phase.Awaiting: dialogFor = -1
    syncContext()
    if app.terminal.viewport.mode == ScreenMode.SplitFooter:
      if captured != nil: captured.drain(app.terminal)
      while committed < agent.entries.len:
        let entry = agent.entries[committed]
        if not entry.done and entry.kind in {EntryKind.Thinking, EntryKind.Assistant, EntryKind.Tool}: break
        app.terminal.writeToScrollback(entry.historyRows(app.terminal.viewportArea.width))
        inc committed
      if app.terminal.pendingScrollback > 8: timeout = 0
    discard app.drawInteractive(fm, f): # Not `frame`: a generic binds that to the spinner func.
      render(f)
    if captured != nil: timeout = earliest(timeout, 50)
    if motion() and (agent.running or agent.entries.len == 0):
      timeout = earliest(timeout, spinnerMs)
    toasts.prune(clock)
    timeout = earliest(timeout, toasts.msLeft(clock))
    let event = app.next(timeout)
    if event.isSome:
      clock = app.now
      if not handle(event.get): break

proc saveRecording*(recording: Recording, path: string) =
  ## Writes `recording` by `path`'s extension: `.svg` is the last screen, `.json` every frame
  ## and event, anything else an asciicast v2 file for asciinema.
  let content = case path.splitFile.ext.toLowerAscii
    of ".svg": recording.toSvg()
    of ".json": $recording.toJson()
    else: recording.toAsciicast()
  writeFile(path, content)

proc recordPath(): string =
  ## The path after `--record`, or "" without one.
  let params = commandLineParams()
  let at = params.find("--record")
  if at >= 0 and at < params.high: params[at + 1] else: ""

proc run() =
  var capabilities = defaultInputCapabilities()
  capabilities.mouseCapture = true
  capabilities.bracketedPaste = true
  prepare()
  # The recording stays paused without --record, so the wrapper only passes calls on.
  let path = recordPath()
  let recording = newRecording()
  recording.paused = path.len == 0
  let split = "--split" in commandLineParams()
  let viewport = if split: splitFooter() else: fullscreenViewport()
  let captured = if split: startCapture() else: nil
  defer:
    if captured != nil: captured.close()
  let output = if split: captured.output else: stdout
  withTerminal(terminal, initRecordingTerminal(initAnsiBackend(output = output, alternateScreen = not split), recording), viewport):
    defer:
      if captured != nil: terminal.writeToScrollback(captured.stopCapture())
    withInput(events, initInput(output = output, capabilities = capabilities, rawMode = false)):
      discard events.enableResizeSignal()
      var app = initApp(terminal, events, animator)
      # A kill or a closed terminal restores the screen first; SIGTSTP and SIGCONT give the
      # terminal back and take it again.
      discard app.handleSignals()
      if path.len > 0: app.record(recording)
      if "--autoplay" in commandLineParams(): autoplay(app.now)
      runLoop(app, captured)
  # Written once the terminal is restored, after a quit; a signal that ends the process skips it.
  if path.len > 0: recording.saveRecording(path)

when isMainModule:
  if "--reduced-motion" in commandLineParams(): animator.reducedMotion = true
  run()
