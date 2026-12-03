## React-style components on Canopy, using the small layer in `ui.nim`.
## Run it in a terminal from the repository root:
##
##   nim r examples/components/components.nim
##
## Each component is a procedure that returns an `Element`. The whole tree is rebuilt from
## `App` on every frame; Canopy diffs the painted cells, so only changes reach the terminal.
import canopy
import canopy/runtime/terminal/input
import ui

type
  Task = object
    title: string
    done: bool
  App = ref object
    count: int
    tasks: seq[Task]
    added: int
    status: string

proc counter(app: App): Element =
  box(column(
    text("clicks: " & $app.count, initStyle().bold()),
    row(
      button("-", proc() = dec(app.count)),
      button("+", proc() = inc(app.count)),
      button("reset", proc() = app.count = 0)).withGap(1)),
    "Counter")

proc taskRow(app: App, i: int): Element =
  ## `i` is a parameter, so each row's handler captures its own index.
  let task = app.tasks[i]
  let mark = if task.done: "✔ " else: "○ "
  let style = if task.done: initStyle().darkGray().crossedOut() else: initStyle()
  text(mark & task.title, style)
    .onClick(proc() = app.tasks[i].done = not app.tasks[i].done)
    .keyed("task " & task.title)

proc taskList(app: App): Element =
  var rows: seq[Element]
  for i in 0 ..< app.tasks.len: rows.add(app.taskRow(i))
  if rows.len == 0: rows.add(text("Nothing to do.", initStyle().darkGray()))
  var remaining = 0
  for task in app.tasks:
    if not task.done: inc remaining
  box(column(
    column(rows),
    spacer(),
    row(
      button("add task", proc() =
        inc app.added
        app.tasks.add(Task(title: "New task " & $app.added))),
      button("clear done", proc() =
        var kept: seq[Task]
        for task in app.tasks:
          if not task.done: kept.add(task)
        app.status = "Cleared " & $(app.tasks.len - kept.len) & " task(s)."
        app.tasks = kept),
      spacer(),
      text($remaining & " left", initStyle().darkGray())).withGap(1)),
    "Tasks").grow()

proc view(app: App): Element =
  column(
    row(
      text(" ◆ Canopy components", initStyle().green().bold()),
      spacer(),
      text("Tab: focus · Enter/Space/click: press · q: quit ", initStyle().darkGray())),
    row(app.counter, app.taskList).withGap(1).grow(),
    text(" " & app.status, initStyle().darkGray()))

proc main() =
  let app = App(status: "Ready.", tasks: @[
    Task(title: "Write the component layer", done: true),
    Task(title: "Try it in a real terminal"),
    Task(title: "Decide whether it belongs in src/")])
  var ui: Ui
  var capabilities = defaultInputCapabilities()
  capabilities.mouseCapture = true
  withTerminal(terminal, initAnsiBackend()):
    withInput(events, initInput(capabilities = capabilities, rawMode = false)):
      while true:
        discard terminal.draw(proc(frame: var Frame) =
          ui.render(view(app), frame.area, frame.buffer[]))
        let event = events.poll(-1)
        if events.eof: break
        if event.isNone or ui.handle(event.get): continue
        let key = event.get.key
        if event.get.kind == EventKind.Key and key.kind != KeyEventKind.Release and
            (key.text == "q" or key.code == KeyCode.Escape or
            (key.text == "c" and KeyModifier.Control in key.modifiers)):
          break

when isMainModule: main()