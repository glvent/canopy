## Canopy showcase: every widget, styling, layout, animation and input feature in one
## interactive app. Run it in a real terminal from the repository root:
##
##   nim r examples/showcase/showcase.nim
##   nim r examples/showcase/showcase.nim --inline   # inline viewport in normal scrollback
##   nim r examples/showcase/showcase.nim --square   # square tabs if rounded ends show boxes
##   nim r examples/showcase/showcase.nim --key-events  # log key repeats and releases
##
## Each page lives in its own module and exposes `help`, `render`, `handle` and `update`.
import std/[os, monotimes, times]

import canopy
import canopy/runtime/terminal/[input, capabilities]
import canopy/ui/animation/index as animation
import canopy/ui/interaction/index as interaction
import canopy/ui/app
import canopy/ui/interaction/selection
import canopy/ui/widgets/image
import common, recording
import ../shared/kitty_corners
import canopy/runtime/backends/recording as recorder
import widgets_page, charts_page, text_page, motion_page, jobs_page, input_page, controls_page,
  recorder_page, content_page

const pageNames = ["Widgets", "Charts", "Text & color", "Motion", "Jobs", "Input", "Controls",
  "Recorder", "Lab"]

var
  page = 0
  tabHits: array[pageNames.len, Rect]
  contentArea: Rect
  pageTransition: Transition
  frames = 0
  cellUpdates = 0
  screen: Size

proc pageHelp(): string =
  case page
  of 0: widgets_page.help
  of 1: charts_page.help
  of 2: text_page.help
  of 3: motion_page.help
  of 4: jobs_page.help
  of 5: input_page.help
  of 6: controls_page.help
  of 7: recorder_page.help
  else: content_page.help

proc renderPage(frame: var Frame, area: Rect) =
  case page
  of 0: widgets_page.render(frame, area)
  of 1: charts_page.render(frame, area)
  of 2: text_page.render(frame, area)
  of 3: motion_page.render(frame, area)
  of 4: jobs_page.render(frame, area)
  of 5: input_page.render(frame, area)
  of 6: controls_page.render(frame, area)
  of 7: recorder_page.render(frame, area)
  else: content_page.render(frame, area)

proc handlePage(event: input.Event): bool =
  case page
  of 0: widgets_page.handle(event)
  of 1: charts_page.handle(event)
  of 2: text_page.handle(event)
  of 3: motion_page.handle(event)
  of 4: jobs_page.handle(event)
  of 5: input_page.handle(event)
  of 6: controls_page.handle(event)
  of 7: recorder_page.handle(event)
  else: content_page.handle(event)

proc updatePages(now: MonoTime): int =
  ## Every page updates, so jobs keep running in the background; the result is the soonest
  ## page deadline.
  earliest([widgets_page.update(now, page == 0), charts_page.update(now, page == 1),
    text_page.update(now, page == 2), motion_page.update(now, page == 3),
    jobs_page.update(now, page == 4), input_page.update(now, page == 5),
    controls_page.update(now, page == 6), recorder_page.update(now, page == 7),
    content_page.update(now, page == 8)])

proc showcase(frame: var Frame) =
  let global = initLine(keyHints("Tab/1-9: page · t: theme · m: motion · q: quit") &
    @[initSpan(" ", muted())]).rightAligned()
  var local = initLine(@[initSpan(" ")] & keyHints(pageHelp()))
  if local.width > frame.area.width: local = initLine(pageHelp())
  let stackHints = local.width + global.width > frame.area.width
  let breathing = if stackHints: 0 else: 1
  let areas = vertical([length(1), length(breathing), fill(), length(1 - breathing),
    length(1)]).split(frame.area)
  var brand = initLine([initSpan(" ◆ ", accent().bold()), initSpan("Canopy", initStyle().bold()),
    initSpan(" showcase  ", muted())])
  let dim = muted()

  let compactBrand = initLine([initSpan(" ◆ ", accent().bold()), initSpan("Canopy ", initStyle().bold())])
  let numbered = compactBrand.width + pillsWidth(pageNames, numbered = true) <= frame.area.width
  let tabsWidth = pillsWidth(pageNames, numbered)

  # Live stats sit on the right. When the row gets narrow, the least useful ones go first;
  # the theme and motion state stay longest because they answer the t and m keys.
  var room = areas[0].width - brand.width - tabsWidth - 2
  let candidates = [($cellUpdates, "cells", 1), ($frames, "frames", 3),
    ($screen.width & "×" & $screen.height, "", 2),
    (themeNames[themeIndex], if animator.reducedMotion: "· reduced motion" else: "", 0)]
  proc statsFor(dropRank: int): Line =
    var spans: seq[Span]
    for (value, label, rank) in candidates:
      if rank >= dropRank: continue
      if spans.len > 0: spans.add(initSpan(" · ", dim))
      spans.add(initSpan(value, accent()))
      if label.len > 0: spans.add(initSpan(" " & label, dim))
    spans.add(initSpan(" "))
    initLine(spans).rightAligned()
  if statsFor(1).width > room:
    # Keep the theme and motion state visible before the brand's subtitle.
    brand = compactBrand
    room = areas[0].width - brand.width - tabsWidth - 2
  var statsLine = initLine("")
  for dropRank in countdown(candidates.len, 1):
    let line = statsFor(dropRank)
    if line.width <= room:
      statsLine = line
      break
  let header = horizontal([length(brand.width), fill(), length(statsLine.width)]).split(areas[0])
  frame.renderWidget(brand, header[0])
  frame.renderWidget(statsLine, header[2])
  frame.hoverItem(header[0])
  frame.hoverItem(header[2])

  frame.renderPills(header[1], pageNames, page, tabHits, numbered)

  contentArea = areas[2]
  renderPage(frame, contentArea)
  if pageTransition != nil: pageTransition.apply(frame.buffer[], contentArea)

  let footer = horizontal([fill(), length(global.width)]).split(areas[4])
  frame.renderWidget(local, if stackHints: areas[3] else: footer[0])
  frame.renderWidget(global, footer[1])
  let localArea = if stackHints: areas[3] else: footer[0]
  frame.hoverItem(initRect(localArea.x, localArea.y, min(local.width, localArea.width), 1))
  frame.hoverItem(footer[1])

proc showPage(index: int) =
  let next = (index + pageNames.len) mod pageNames.len
  if next == page: return
  page = next
  if lastFrame.content.len == 0 or contentArea.width == 0: return
  if pageTransition != nil: pageTransition.cancel()
  pageTransition = initTransition(lastFrame, contentArea, initDuration(milliseconds = 220),
    TransitionEffect.Wipe, TransitionDirection.Left)
  animator.play(pageTransition)

proc handleEvent(event: input.Event): bool =
  ## Returns false when the app should exit.
  result = true
  fm.trackPointer(event)
  input_page.record(event)
  # The controls page sees events first: its fields and dialogs own q, Escape and digits.
  if page == 6 and handlePage(event): return
  if event.isPress and (event.key.text == "q" or event.key.code == KeyCode.Escape or
      (event.key.text == "c" and KeyModifier.Control in event.key.modifiers)):
    return false
  let click = event.clickPosition
  if click.isSome:
    for i, hit in tabHits:
      if hit.contains(click.get): showPage(i); return
  if (page != 6 and handlePage(event)) or not event.isPress: return
  case event.key.code
  of KeyCode.Tab:
    showPage(page + (if KeyModifier.Shift in event.key.modifiers: -1 else: 1))
  of KeyCode.BackTab: showPage(page - 1)
  else:
    case event.key.text
    of "1", "2", "3", "4", "5", "6", "7", "8", "9": showPage(ord(event.key.text[0]) - ord('1'))
    of "t": cycleTheme()
    of "m": animator.reducedMotion = not animator.reducedMotion
    else: discard

proc runLoop*[B, S](app: var App[B, S]) =
  ## Runs until the user quits or input ends. `App` owns every animator advance.
  let selectionHook = noteSelection.attach(app.terminal)
  defer: discard app.terminal.removeFrameHook(selectionHook)
  var shortcuts = initKeyLayer()
  shortcuts.bindKey("input", "g g", actionId("clear"))
  shortcuts.bindKey("input", "<leader> t", actionId("theme"))
  var sequence: KeySequenceState
  defer:
    sequence.clear(app.timers)
    input_page.shortcutHint = ""
  while not app.done:
    let timeout = updatePages(app.now)
    let window = app.terminal.windowSize()
    screen = window.columnsRows
    kitty_corners.updateSize(window)
    widgets_page.images.updateSize(window)
    if recorder_page.redrawAll:
      # Recording just started: redraw every cell so the first frame holds the whole screen.
      recorder_page.redrawAll = false
      app.terminal.clear()
    app.terminal.backend.cellUpdates = 0
    lastFrame = app.draw(showcase).buffer
    cellUpdates = app.terminal.backend.cellUpdates
    kitty_corners.send(app.terminal)
    widgets_page.images.send(app.terminal)
    inc frames
    # A wake only means the jobs worker ticked; `next` returns none and the next pass picks it up.
    let event = app.next(timeout)
    input_page.themeMode = app.terminalState.themeMode
    if TerminalChange.Theme in app.terminalState.changed:
      scheme = defaultThemeColors()
      if input_page.themeMode == some(ThemeMode.Light):
        scheme.surface = color(ColorKind.White)
        scheme.raisedSurface = color(ColorKind.Gray)
      scheme.muted = color(ColorKind.DarkGray)
      setTheme(themeIndex)
    controls_page.eventTime(app.now)
    if page == 2 and event.isSome:
      let ev = event.get
      if noteSelection.handle(ev, app.now): continue
      if ev.isPress and ev.key.text == "y" and noteSelection.selectedText.len > 0:
        app.terminal.copyToClipboard(noteSelection.selectedText)
        continue
    discard sequence.expire(app.timers, app.fired)
    if page == 5 and event.isSome:
      let match = sequence.resolve([shortcuts], ["input"], event.get, app.timers, app.now)
      input_page.shortcutHint = if sequence.pending: sequence.pendingHints[0] else: ""
      if match.consumed:
        input_page.record(event.get)
        if match.action == some(actionId("clear")): input_page.clearLog()
        if match.action == some(actionId("theme")): cycleTheme()
        continue
    else:
      if page != 5: sequence.clear(app.timers)
      if not sequence.pending: input_page.shortcutHint = ""
    if event.isSome and not handleEvent(event.get): break

proc run() =
  var capabilities = defaultInputCapabilities()
  capabilities.mouseCapture = true
  capabilities.keyEvents = "--key-events" in commandLineParams()
  # RecordingBackend is the custom-backend demo: it wraps the backend and counts cells. Under it,
  # RecordingTerminal keeps the frames for the Recorder page while recording is on.
  withTerminal(terminal, initRecordingBackend(initRecordingTerminal(initAnsiBackend(),
      recorder_page.recording))):
    defer:
      kitty_corners.release(terminal)
      widgets_page.images.release(terminal, widgets_page.gradient)
    withInput(events, initInput(capabilities = capabilities, rawMode = false)):
      var waker = initWaker()
      events.attach(waker)
      # Resizes then end the wait at once instead of on the next 50 ms check; restore removes it.
      input_page.resizeSignal = events.enableResizeSignal()
      input_page.keyEvents = capabilities.keyEvents
      input_page.terminalCaps = events.queryCapabilities()
      widgets_page.images.protocol = imageProtocol(input_page.terminalCaps, detectColorDepth())
      # Terminals with the Kitty keyboard protocol also draw curly and dotted underlines; others
      # may read `4:3` as underline plus italics, so they keep straight ones.
      terminal.backend.inner.inner.underlineStyles = input_page.terminalCaps.kittyKeyboard.isSome
      jobs_page.startWorker(waker)
      defer:
        jobs_page.stopWorker(); events.detach(); waker.close()
      var app = initApp(terminal, events, animator)
      input_page.signals = app.handleSignals()
      app.record(recorder_page.recording)
      # The answers arrive in `app.terminalState` over the next polls.
      terminal.setThemeUpdates(true)
      app.query({TerminalQuery.Background, TerminalQuery.Theme})
      runLoop(app)

when isMainModule:
  import inline_demo
  if "--round" in commandLineParams(): pillCaps = RoundCaps
  if "--square" in commandLineParams(): pillCaps = SquareCaps
  if "--inline" in commandLineParams(): runInlineDemo()
  else: run()
