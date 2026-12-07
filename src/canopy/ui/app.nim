## Opt-in application step object (Canopy extension). Not re-exported by `import canopy`.
##
## `App` does the bookkeeping every Canopy loop repeats, while the application keeps its own
## `while` loop: it merges the animator's next frame with the application's own deadline into one
## poll timeout, polls the event source, advances the animator to the time of the poll, drops
## `Wake` events, and records end of input.
##
## ```nim
## withTerminal(terminal, initAnsiBackend()):
##   withInput(events, initInput()):
##     var app = initApp(terminal, events, animator)
##     while not app.done:
##       app.draw(render)
##       let event = app.next(jobs.msLeft(app.now))
##       if event.isSome and not handle(event.get): break
## ```
##
## The event source is duck-typed: anything with `poll(source, timeoutMs): Option[Event]` works.
## When it has an exported `eof` field, `next` copies it into `done`; when it has
## `inputClock(source): MonoTime` taking the source by value (not `var`), `App` reads time from
## it instead of `getMonoTime()`, so tests can run on a fake clock. Both are detected with
## `compiles`, so a private `eof` or a `var` `inputClock` is silently ignored: a loop over such a
## source never ends, or runs on the real clock.
##
## `Animator.advance` raises when time goes backwards, and `initApp` advances the animator to the
## source's clock. A fake clock runs ahead of real time, so an animator one `App` drove on a fake
## clock cannot be reused with a source that starts at `getMonoTime()`: use a fresh animator, or
## start the second source where the first one stopped.
import std/[monotimes, options]

import ../runtime/terminal/index as terminal
import ../runtime/terminal/events
import ./controls/common
from ./animation/playback import Animator, Update, advance, pollTimeout

export options, monotimes

type App*[B, S] = object
  ## Borrows the terminal and the event source, so create it inside `withTerminal` and
  ## `withInput` and do not keep it past them.
  terminalRef: ptr Terminal[B]
  eventsRef: ptr S
  animator*: Animator
    ## May be nil. Every `advance` of it must go through `next`, because `advance` raises when
    ## time goes backwards.
  now*: MonoTime
    ## The time of the last poll; draw and update with it rather than `getMonoTime()`.
  done*: bool
    ## Set by `next` when the source reports end of input; the application may set it too.
  lastUpdate*: Update
    ## What the last `animator.advance` changed and fired.

proc clockOf[S](source: S): MonoTime =
  mixin inputClock
  when compiles(inputClock(source)): inputClock(source)
  else: getMonoTime()

proc initApp*[B, S](terminal: var Terminal[B], events: var S, animator: Animator = nil): App[B, S] =
  ## Starts the clock and advances `animator` once to it.
  result = App[B, S](terminalRef: addr terminal, eventsRef: addr events, animator: animator,
    now: clockOf(events))
  if animator != nil: result.lastUpdate = animator.advance(result.now)

proc terminal*[B, S](app: App[B, S]): var Terminal[B] =
  ## The borrowed terminal.
  app.terminalRef[]

proc events*[B, S](app: App[B, S]): var S =
  ## The borrowed event source.
  app.eventsRef[]

proc draw*[B, S](app: var App[B, S], render: proc(frame: var Frame) {.closure.}): CompletedFrame
    {.discardable.} =
  ## Renders one frame with `Terminal.draw`.
  app.terminalRef[].draw(render)

template drawInteractive*[B, S](app: var App[B, S], fm: var FocusManager,
    frame, body: untyped): CompletedFrame =
  ## Renders one frame with `Terminal.drawInteractive`, so `body` can use `var` state.
  ## Inside a generic proc, name the frame something no visible routine is called (not
  ## `frame` when `frame` funcs are in scope): generics bind such names before the template runs.
  drawInteractive(terminal(app), fm, frame, body)

proc next*[B, S](app: var App[B, S], deadline = -1): Option[Event] =
  ## Waits for one event, at most until `deadline` milliseconds from `now` (negative: no
  ## deadline of the application's own) or the animator's next frame, whichever is sooner. Then
  ## advances the animator to the new `now` and sets `done` at end of input. Returns `none` on a
  ## timeout and for `Wake` events: in both cases the caller only redraws.
  mixin poll
  app.now = clockOf(app.eventsRef[])
  let timeout = if app.animator != nil: app.animator.pollTimeout(app.now, deadline)
    else: deadline
  result = poll(app.eventsRef[], timeout)
  app.now = clockOf(app.eventsRef[])
  if app.animator != nil: app.lastUpdate = app.animator.advance(app.now)
  when compiles(app.eventsRef[].eof):
    if app.eventsRef[].eof: app.done = true
  if result.isSome and result.get.kind == EventKind.Wake: result = none(Event)
