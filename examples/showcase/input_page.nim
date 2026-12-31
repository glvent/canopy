## Input events: keys with modifiers, mouse buttons, drags and wheel, bracketed paste, focus
## and resize, beside what the terminal reported about itself at startup. Input is a separate
## import and stays owned by the application.
import std/[monotimes, strutils]

import canopy
import canopy/runtime/terminal/[input, capabilities, state]
import common

const
  help* = "g g or c: clear log · Space t: theme · click, drag or paste"
  maxLog = 200

var
  log: seq[string]
  shortcutHint*: string
  pointer = none(Position)
  pointerArea: Rect
  counts: array[input.EventKind, int]
  terminalCaps*: TerminalCapabilities ## From `queryCapabilities` before the first frame.
  keyEvents*, resizeSignal*: bool
  themeMode*: Option[ThemeMode] ## From `App.terminalState`, once the terminal has answered.
  signals*: bool ## Whether `App.handleSignals` took the lifecycle signals.

const protocolDocs = "https://sw.kovidgoyal.net/kitty/protocol-extensions/"

proc describe(event: input.Event): string =
  case event.kind
  of input.EventKind.Key:
    var mods: seq[string]
    for m in event.key.modifiers: mods.add($m)
    result = "Key " & $event.key.kind & " " & $event.key.code
    if event.key.text.len > 0: result.add(" " & escape(event.key.text))
    if mods.len > 0: result.add(" [" & mods.join("+") & "]")
  of input.EventKind.Mouse:
    result = "Mouse " & $event.mouse.kind & " at " & $event.mouse.column & "," & $event.mouse.row
    if event.mouse.button.isSome: result.add(" " & $event.mouse.button.get)
  of input.EventKind.Resize: result = "Resize " & $event.width & "×" & $event.height
  of input.EventKind.Paste: result = "Paste " & $event.text.len & " bytes: " & escape(event.text)
  of input.EventKind.FocusGained: result = "Focus gained"
  of input.EventKind.FocusLost: result = "Focus lost"
  of input.EventKind.Unsupported: result = "Unsupported sequence " & escape(event.raw)
  of input.EventKind.Wake: result = "Wake"

proc record*(event: input.Event) =
  ## Called for every event, so the log also shows keys the app handles globally.
  inc counts[event.kind]
  log.add(describe(event))
  if log.len > maxLog: log.delete(0)
  if event.kind == input.EventKind.Mouse:
    pointer = some(initPosition(event.mouse.column, event.mouse.row))

proc renderTerminal(frame: var Frame, area: Rect) =
  ## Each answer is underlined by how sure it is: no line for a reported feature, a dotted line
  ## when the terminal did not finish answering, a curly one for a feature it lacks.
  let caps = terminalCaps
  let unsure = initStyle().withUnderlineStyle(UnderlineStyle.Dotted).withUnderlineColor(scheme.muted)
  let missing = initStyle().withUnderlineStyle(UnderlineStyle.Curly).withUnderlineColor(scheme.error)
  proc answer(known: bool, text: string): Span =
    initSpan(text, if not caps.complete: unsure elif known: initStyle() else: missing)
  proc row(name: string, value: Span): Line = initLine([initSpan(name.alignLeft(12), muted()), value])
  let lines = @[
    row("Colors", initSpan($caps.colorDepth)),
    row("Sync output", answer(caps.synchronizedOutput, if caps.synchronizedOutput: "yes" else: "no")),
    row("Kitty keys", answer(caps.kittyKeyboard.isSome,
      if caps.kittyKeyboard.isSome: "flags " & $caps.kittyKeyboard.get else: "no")),
    row("Images", answer(caps.kittyGraphics, if caps.kittyGraphics: "yes" else: "no")),
    row("Version", answer(caps.version.len > 0, if caps.version.len > 0: caps.version else: "unknown")),
    row("Key events", initSpan(if keyEvents: "on" else: "off")),
    row("Resize", initSpan(if resizeSignal: "SIGWINCH" else: "polled")),
    row("Theme", initSpan(if themeMode.isSome: toLowerAscii($themeMode.get) else: "not reported")),
    row("Signals", initSpan(if signals: "restore on exit" else: "default")),
    initLine(""),
    initLine(initSpan("Kitty protocol docs", accent().withLink(protocolDocs).underlined()))]
  frame.renderWidget(initParagraph(initText(lines)).withBlock(panel("Terminal")), area)

proc render*(frame: var Frame, area: Rect) =
  let columns = horizontal([fill(), length(32)]).split(area)
  let logBlock = panel(if shortcutHint.len > 0: "Next key · " & shortcutHint else: "Event log · newest first")
  let visible = logBlock.inner(columns[0]).height
  var lines: seq[Line]
  for i in countdown(log.high, max(0, log.len - visible)):
    lines.add(initLine(log[i]).patchStyle(if i == log.high: accent().bold() else: initStyle()))
  if lines.len == 0: lines.add(initLine(initSpan("Waiting for input…", initStyle().dim())))
  frame.renderWidget(initParagraph(initText(lines)).withBlock(logBlock), columns[0])

  let side = vertical([length(9), length(13), fill()]).split(columns[1])
  var rows: seq[Row]
  for kind in input.EventKind: rows.add(initRow([$kind, $counts[kind]]))
  frame.renderWidget(initTable(rows, [fill(), length(6)])
    .withBlock(panel("Event counts")), side[0])
  renderTerminal(frame, side[1])
  let trackBlock = panel("Pointer")
  pointerArea = trackBlock.inner(side[2])
  frame.renderWidget(trackBlock, side[2])
  if pointer.isSome:
    let p = pointer.get
    frame.renderWidget(initParagraph("Last pointer: " & $p.x & "," & $p.y &
      "\nMove into this box and click.").withWrap(true), pointerArea)
    if pointerArea.contains(p):
      frame.buffer[][p.x, p.y].setSymbol("◆")
      frame.buffer[][p.x, p.y].setStyle(accent().bold())

  for box in [columns[0], side[0], side[1]]: frame.hoverPanel(box)
  frame.hoverRow(logBlock.inner(columns[0]))

proc clearLog*() =
  log.setLen(0)
  for kind in input.EventKind: counts[kind] = 0

proc handle*(event: input.Event): bool =
  if event.isPress and event.key.text == "c":
    clearLog()
    return true
  false

proc update*(now: MonoTime, active: bool): int = -1
