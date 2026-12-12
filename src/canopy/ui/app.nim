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
## `next` also runs what hangs off the loop's clock and the terminal's byte stream:
##
## - Timers. `after` and `every` add one, `onTick` subscribes to the shared animation clock,
##   and `next` fires the due ones after each poll and never sleeps past the next one. On a
##   `ScriptedInput` they run in virtual time.
## - Terminal replies. When the source has `takeReplies(source): seq[string]`, `next` puts every
##   reply into `terminalState` and returns none, as for a `Wake`. `query` asks the terminal.
## - Signals. `handleSignals` makes an `Input` catch SIGINT, SIGTERM, SIGHUP, SIGTSTP and
##   SIGCONT; `next` then restores the terminal before the process ends or stops, and takes it
##   back when the process continues. `suspend` does the same around a proc, for `$EDITOR`.
##
## `Animator.advance` raises when time goes backwards, and `initApp` advances the animator to the
## source's clock. A fake clock runs ahead of real time, so an animator one `App` drove on a fake
## clock cannot be reused with a source that starts at `getMonoTime()`: use a fresh animator, or
## start the second source where the first one stopped.
import std/[monotimes, options, times]

import ../runtime/terminal/index as terminal
import ../runtime/terminal/events
import ./controls/common
from ./animation/playback import Animator, Update, advance, pollTimeout, earliest
import ../runtime/terminal/state
from ../runtime/terminal/input import raiseDefault
import ./timers
from ../runtime/backends/recording import Recording, recordEvent, trackFrames, restart

export options, monotimes, state, timers

const QueryTimeoutMs* = 1000
  ## How long `next` waits for the answer to `query` before it stops reading `ESC ]`, `ESC P`
  ## and `ESC _` strings as replies, so a terminal that never answers cannot swallow Alt keys.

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
  timers*: Timers
    ## One-shot and repeating timers; add them with `after` and `every`.
  ticks*: Ticks
    ## The animation tick clock; subscribe with `onTick`.
  fired*: seq[TimerId]
    ## The timers the last `next` fired, in firing order, for timers added without a callback.
  terminalState*: TerminalState
    ## What the terminal's replies have said so far. `changed` holds what the last `next`
    ## changed.
  stopSignal*: Option[LifecycleSignal]
    ## The signal that ended the loop, when `exitOnSignal` is off.
  exitOnSignal*: bool
    ## On by default: after a SIGINT, SIGTERM or SIGHUP, `next` restores the terminal and ends
    ## the process with that signal's default action. When off, `next` only sets `done` and
    ## `stopSignal`, so the application can clean up and leave its loop itself.
  recording*: Recording
    ## Set by `record`: `next` adds every event it returns to it. Nil when not recording.
  queries: int # `query` calls whose DA1 has not come back.
  queryDeadline: MonoTime

proc clockOf[S](source: S): MonoTime =
  mixin inputClock
  when compiles(inputClock(source)): inputClock(source)
  else: getMonoTime()

proc initApp*[B, S](terminal: var Terminal[B], events: var S, animator: Animator = nil): App[B, S] =
  ## Starts the clock and advances `animator` once to it.
  result = App[B, S](terminalRef: addr terminal, eventsRef: addr events, animator: animator,
    now: clockOf(events), exitOnSignal: true)
  result.ticks = initTicks(result.now)
  result.terminalState = initTerminalState()
  when compiles(events.wakeOnReply = true): events.wakeOnReply = true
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

proc after*[B, S](app: var App[B, S], ms: int, callback: TimerProc = nil): TimerId
    {.discardable.} =
  ## A timer that fires once, `ms` milliseconds after `now`, from inside `next`. Without a
  ## callback, look for its id in `fired`.
  app.timers.after(app.now, initDuration(milliseconds = max(0, ms)), callback)

proc every*[B, S](app: var App[B, S], ms: int, callback: TimerProc = nil): TimerId
    {.discardable.} =
  ## A timer that fires every `ms` milliseconds (at least 1) until `cancel`. A loop that
  ## stalled past several turns gets one firing, not a burst.
  app.timers.every(app.now, initDuration(milliseconds = max(1, ms)), callback)

proc cancel*[B, S](app: var App[B, S], id: TimerId): bool {.discardable.} =
  ## Removes a timer. False when it already fired or was cancelled.
  app.timers.cancel(id)

proc onTick*[B, S](app: var App[B, S], fps: float, callback: TickProc): TickId {.discardable.} =
  ## Calls `callback` `fps` times a second from inside `next`, on a clock every subscriber
  ## shares, so animations at different rates tick in the same wakes. Raises `ValueError` unless
  ## `fps` is positive and finite.
  app.ticks.subscribe(app.now, fps, callback)

proc cancel*[B, S](app: var App[B, S], id: TickId): bool {.discardable.} =
  ## Ends a tick subscriber. False when it already ended.
  app.ticks.unsubscribe(id)

proc query*[B, S](app: var App[B, S], queries = AllTerminalQueries) =
  ## Asks the terminal for `queries`. The answers arrive in `terminalState` over the next calls
  ## of `next`, which reads string replies until the terminal's DA1 answer, or for
  ## `QueryTimeoutMs`. The source needs `write(source, data)`, as `Input` has; with a source
  ## that lacks it, such as `ScriptedInput`, nothing is written. An empty set asks nothing.
  mixin write
  if queries == {}: return
  when compiles(write(app.eventsRef[], "")):
    when compiles(app.terminalRef[].backend.transport):
      write(app.eventsRef[], stateQuerySequence(queries, app.terminalRef[].backend.transport))
    else: write(app.eventsRef[], stateQuerySequence(queries))
  when compiles(app.eventsRef[].parser.awaitReplies(true)):
    app.eventsRef[].parser.awaitReplies(true)
    when compiles(app.eventsRef[].parser.queryCursor(true)):
      if TerminalQuery.Features in queries: app.eventsRef[].parser.queryCursor(true)
  inc app.queries
  app.queryDeadline = app.now + initDuration(milliseconds = QueryTimeoutMs)

func querying*[B, S](app: App[B, S]): bool = app.queries > 0
  ## Whether an answer to `query` is still awaited.

proc handleSignals*[B, S](app: var App[B, S]): bool {.discardable.} =
  ## Makes the source catch SIGINT, SIGTERM, SIGHUP, SIGTSTP and SIGCONT (on Windows, the
  ## console's control events), which `next` then acts on. False when the source cannot, or
  ## another input owns the signals. `restore` of the source undoes it.
  mixin enableLifecycleSignals
  when compiles(enableLifecycleSignals(app.eventsRef[])): enableLifecycleSignals(app.eventsRef[])
  else: false

proc release[B, S](app: var App[B, S]) =
  mixin restore
  when compiles(restore(app.eventsRef[])):
    let signals = (when compiles(app.eventsRef[].lifecycleSignalsEnabled):
      app.eventsRef[].lifecycleSignalsEnabled else: false)
    restore(app.eventsRef[])
    # Restoring the source drops its signal handlers; a paused application keeps them.
    when compiles(enableLifecycleSignals(app.eventsRef[])):
      if signals: discard enableLifecycleSignals(app.eventsRef[])
  restore(app.terminalRef[])

proc reclaim[B, S](app: var App[B, S]) =
  mixin init
  resume(app.terminalRef[])
  when compiles(init(app.eventsRef[])): init(app.eventsRef[])

proc suspend*[B, S](app: var App[B, S], body: proc() {.closure.}) =
  ## Gives the terminal back (leaves the alternate screen, raw mode and the input modes), runs
  ## `body`, then takes it again and repaints everything on the next draw. For running
  ## `$EDITOR` or a pager. The terminal is taken back even when `body` raises.
  app.release()
  try: body()
  finally: app.reclaim()

proc settle[B, S](app: var App[B, S]) =
  # Everything `next` does besides polling: replies, signals, timers and ticks.
  mixin takeReplies, takeSignals, signalsHandled, restore
  when compiles(takeReplies(app.eventsRef[])):
    for reply in takeReplies(app.eventsRef[]):
      if app.terminalState.apply(reply) and app.queries > 0: dec app.queries
      if reply in ["\e[?997;1n", "\e[?997;2n"]:
        app.query({TerminalQuery.Foreground, TerminalQuery.Background})
  if app.queries > 0 and app.now >= app.queryDeadline: app.queries = 0
  when compiles(app.eventsRef[].parser.awaitReplies(false)):
    if app.queries == 0 and app.eventsRef[].parser.awaitingReplies:
      app.eventsRef[].parser.awaitReplies(false)
  when compiles(takeSignals(app.eventsRef[])):
    let signals = takeSignals(app.eventsRef[])
    for signal in [LifecycleSignal.Interrupt, LifecycleSignal.Terminate, LifecycleSignal.Hangup]:
      if signal in signals:
        app.done = true
        app.stopSignal = some(signal)
        if app.exitOnSignal:
          restore(app.eventsRef[])
          restore(app.terminalRef[])
          signalsHandled(app.eventsRef[])
          raiseDefault(signal)
        break
    if LifecycleSignal.Suspend in signals and not app.done:
      app.release()
      raiseDefault(LifecycleSignal.Suspend) # Returns when the process is continued.
      app.reclaim()
    elif LifecycleSignal.Continue in signals and not app.done:
      # Stopped by a signal that cannot be caught: the modes may be gone, so set them again.
      app.release()
      app.reclaim()
  app.fired.setLen(0)
  while true:
    let timer = app.timers.takeDue(app.now)
    if timer.isNone: break
    app.fired.add timer.get.id
    if timer.get.callback != nil: timer.get.callback()
  app.ticks.run(app.now)

func msUntil(now, due: MonoTime): int =
  # Rounded up, so a wake is never a fraction of a millisecond early.
  if due <= now: 0
  else: int(min(int64(high(int32)), ((due-now).inNanoseconds + 999_999) div 1_000_000))

proc next*[B, S](app: var App[B, S], deadline = -1): Option[Event] =
  ## Waits for one event, at most until `deadline` milliseconds from `now` (negative: no
  ## deadline of the application's own), the animator's next frame, the next timer or the next
  ## tick, whichever is soonest. Then advances the animator to the new `now`, records terminal
  ## replies in `terminalState`, acts on signals, fires the due timers and ticks, and sets `done`
  ## at end of input. Returns `none` on a timeout and for `Wake` events: in both cases the caller
  ## only redraws.
  mixin poll
  app.now = clockOf(app.eventsRef[])
  app.terminalState.changed = {}
  var timeout = if app.animator != nil: app.animator.pollTimeout(app.now, deadline)
    else: deadline
  for due in [app.timers.nextDue, app.ticks.nextDue]:
    if due.isSome: timeout = earliest(timeout, msUntil(app.now, due.get))
  if app.queries > 0: timeout = earliest(timeout, msUntil(app.now, app.queryDeadline))
  result = poll(app.eventsRef[], timeout)
  app.now = clockOf(app.eventsRef[])
  if app.animator != nil: app.lastUpdate = app.animator.advance(app.now)
  when compiles(app.eventsRef[].eof):
    if app.eventsRef[].eof: app.done = true
  app.settle()
  if result.isSome and result.get.kind == EventKind.Wake: result = none(Event)
  if app.recording != nil and result.isSome: app.recording.recordEvent(result.get)

proc record*[B, S](app: var App[B, S], recording: Recording) =
  ## Records the loop into `recording` (Canopy extension): restarts it on the event source's
  ## clock, adds a frame hook so each frame's draw time covers rendering, and makes `next` add
  ## every event it returns. The frames themselves come from the backend, so wrap it in a
  ## `RecordingTerminal` over the same recording; see `canopy/runtime/backends/recording`.
  let events = app.eventsRef
  recording.clock = proc(): MonoTime = clockOf(events[])
  recording.restart()
  app.recording = recording
  app.terminalRef[].trackFrames(recording)
