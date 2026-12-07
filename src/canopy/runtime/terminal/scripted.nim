## Scripted event source for in-process application tests (Canopy extension). Not re-exported by
## `import canopy`.
##
## Re-exports the event types and constructors (`KeyCode`, `MouseButton`, `keyEvent`, ...).
##
## `ScriptedInput` replays events on a virtual clock. It has the `poll`, `eof` and `inputClock`
## an `App` reads, so an application loop runs unchanged against a `TestBackend`:
##
## ```nim
## var events = initScriptedInput()
## events.typeText("hello")
## events.press(KeyCode.Enter, afterMs = 100)
## withTerminal(terminal, initTestBackend(80, 24)):
##   var app = initApp(terminal, events, animator)
##   runLoop(app)              # returns once the script runs out
##   doAssert terminal.backend.buffer.findText("hello").isSome
## ```
##
## Each event is due `afterMs` after the one pushed before it (the first, after the start).
## `poll` returns a due event at once; otherwise it moves the clock forward by the timeout, or to
## the next event when that comes sooner, so animations and deadlines run in virtual time.
import std/[monotimes, options, times]

import ../../core/text/unicode
import ./events

export events

type
  Scheduled = object
    at: MonoTime
    event: Event
  ScriptedInput* = object
    eof*: bool
      ## Set by the first `poll` after the last event.
    timeouts*: seq[int]
      ## Every timeout passed to `poll`, in order.
    clock: MonoTime
    last: MonoTime
    queue: seq[Scheduled]
    stalled: int

const stallLimit = 1000

proc later(t: MonoTime, ms: int): MonoTime =
  ## `t` plus `ms` milliseconds, saturating at the latest representable time.
  let room = high(int64) - t.ticks
  if ms.int64 >= room div 1_000_000: MonoTime.high
  else: t + initDuration(milliseconds = ms)

proc initScriptedInput*(start = getMonoTime()): ScriptedInput =
  ## An empty script whose clock starts at `start`.
  ScriptedInput(clock: start, last: start)

func inputClock*(s: ScriptedInput): MonoTime =
  ## The virtual time: the time of the last event returned or timeout waited out.
  s.clock

func pending*(s: ScriptedInput): int =
  ## Events not yet returned.
  s.queue.len

proc push*(s: var ScriptedInput, event: Event, afterMs = 0) =
  ## Schedules `event` `afterMs` milliseconds after the previously pushed one, and clears `eof`
  ## so a loop can run again over events pushed after the script ran out.
  if afterMs < 0: raise newException(ValueError, "afterMs must not be negative")
  s.eof = false
  s.last = later(s.last, afterMs)
  s.queue.add Scheduled(at: s.last, event: event)

proc press*(s: var ScriptedInput, code: KeyCode, modifiers: KeyModifiers = {}, afterMs = 0) =
  ## A key press. For a character key use `typeText`, or `push(keyEvent(...))` with modifiers.
  s.push(keyEvent(code, modifiers = modifiers), afterMs)

proc typeText*(s: var ScriptedInput, text: string, afterMs = 0) =
  ## One key press per grapheme; the first is due after `afterMs`, the rest with it. A line
  ## break (`\r`, `\n` or `\r\n`) presses Enter and `\t` presses Tab, as a terminal sends them.
  ## An empty `text` pushes nothing, so its delay is dropped: use `wait` for a pause.
  var delay = afterMs
  for g in graphemes(text):
    let event = case g
      of "\r", "\n", "\r\n": keyEvent(KeyCode.Enter)
      of "\t": keyEvent(KeyCode.Tab)
      else: keyEvent(KeyCode.Character, g)
    s.push(event, delay)
    delay = 0

proc click*(s: var ScriptedInput, x, y: int, button = MouseButton.Left, afterMs = 0) =
  ## A press and release of `button` at cell (`x`, `y`).
  s.push(mouseEvent(MouseEventKind.Down, x, y, button), afterMs)
  s.push(mouseEvent(MouseEventKind.Up, x, y, button))

proc wait*(s: var ScriptedInput, ms: int) =
  ## A `Wake` due `ms` after the previous event: lets the application run that long before the
  ## next scripted event, or before the script ends.
  s.push(wakeEvent(), ms)

proc poll*(s: var ScriptedInput, timeoutMs: int): Option[Event] =
  ## Returns the next event if it is due within `timeoutMs` (negative: no limit), moving the clock
  ## to its time; otherwise moves the clock by `timeoutMs` (saturating) and returns none. With nothing left,
  ## sets `eof` and returns none. Raises `ValueError` after 1000 polls in a row that neither
  ## return an event nor move the clock, which means the application spins on zero timeouts.
  s.timeouts.add timeoutMs
  if s.queue.len == 0:
    s.eof = true
    return none(Event)
  let due = s.queue[0].at
  if due <= s.clock or timeoutMs < 0 or
      later(s.clock, timeoutMs) >= due:
    s.clock = max(s.clock, due)
    s.stalled = 0
    result = some(s.queue[0].event)
    s.queue.delete(0)
  else:
    if timeoutMs == 0:
      inc s.stalled
      if s.stalled >= stallLimit:
        raise newException(ValueError, "ScriptedInput: " & $stallLimit &
          " polls in a row with a zero timeout and no event due")
    else:
      s.stalled = 0
    s.clock = later(s.clock, timeoutMs)
    result = none(Event)
