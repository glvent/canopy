## One-shot and repeating timers, and a shared animation tick clock (Canopy extension). Not
## re-exported by `import canopy`.
##
## Both are plain tables over `MonoTime`: they never read a clock or sleep. The owner asks
## `nextDue` how long it may wait, and calls `takeDue` or `run` with the time it woke at. `App`
## does this in `next`, so applications normally use `app.after`, `app.every` and `app.onTick`;
## the tables are public for loops that do not use `App`.
##
## `Ticks` follows OpenTUI's `onAnimationTick` scheduler (packages/rust/crates/opentui/src/app/
## tick.rs at the commit tools/opentui/README.md pins, MIT). Due index `i` of a subscriber at
## `fps` falls `i * 1000 / fps` ms after the clock's start, so equal rates tick together. The
## fastest rate wakes the loop at its own due times; a slower rate wakes it only half an interval
## after its due time, and ticks on any wake from half an interval before it. Slower animations
## so share the fastest one's frames. tests/fixtures/opentui/animation_tick.json is the oracle.
import std/[monotimes, options, times]

export monotimes, options, times

type
  TimerId* = distinct int
    ## Names one timer of a `Timers` table. Ids count up from 1 and are never reused.
  TimerProc* = proc() {.closure.}
  TimerEntry = object
    id: TimerId
    due: MonoTime
    interval: Duration # Zero for a one-shot timer.
    callback: TimerProc
  Timers* = object
    ## The timers of one event loop.
    lastId: int
    entries: seq[TimerEntry]
  FiredTimer* = object
    ## A timer `takeDue` took: its id and its callback (nil when it was added without one).
    id*: TimerId
    callback*: TimerProc

  Tick* = object
    ## One call of a tick callback.
    elapsed*: Duration
      ## Time since this subscriber's previous tick, or since it subscribed.
    ticks*: int
      ## The due times this tick covers: 1, or more after a late wake. Advance by this count.
  TickId* = distinct int
    ## Names one subscriber of a `Ticks` clock.
  TickProc* = proc(tick: Tick) {.closure.}
  Ticker = object
    id: TickId
    fps: float
    next: int64 # The next due index.
    last: float # The time of the last tick, in ms since the clock's start.
    callback: TickProc
  Ticks* = object
    ## Animation subscribers on one shared clock.
    start: MonoTime
    lastId: int
    tickers: seq[Ticker]

func `==`*(a, b: TimerId): bool {.borrow.}
func `$`*(id: TimerId): string {.borrow.}
func `==`*(a, b: TickId): bool {.borrow.}
func `$`*(id: TickId): string {.borrow.}

# About a century: a later time counts as never.
const never = 100*365*24*60*60

func later(t: MonoTime, delay: Duration): MonoTime =
  ## `t` plus `delay`, saturating at the latest representable time.
  let room = high(int64) - t.ticks
  let nanos = if delay.inSeconds >= never: room else: delay.inNanoseconds
  if nanos >= room: MonoTime.high else: t + initDuration(nanoseconds = max(0'i64, nanos))

proc add(timers: var Timers, due: MonoTime, interval: Duration, callback: TimerProc): TimerId =
  inc timers.lastId
  result = TimerId(timers.lastId)
  timers.entries.add TimerEntry(id: result, due: due, interval: interval, callback: callback)

proc after*(timers: var Timers, now: MonoTime, delay: Duration, callback: TimerProc = nil): TimerId =
  ## A timer due once, `delay` after `now`. A zero or negative delay is due at once.
  timers.add(later(now, delay), DurationZero, callback)

proc every*(timers: var Timers, now: MonoTime, interval: Duration,
    callback: TimerProc = nil): TimerId =
  ## A timer due every `interval`, first one interval after `now`. An interval under 1 ms counts
  ## as 1 ms: a zero interval would be due forever within one wake.
  let interval = max(interval, initDuration(milliseconds = 1))
  timers.add(later(now, interval), interval, callback)

proc cancel*(timers: var Timers, id: TimerId): bool {.discardable.} =
  ## Removes a timer. False when it already fired or was cancelled.
  for i, entry in timers.entries:
    if entry.id == id:
      timers.entries.delete(i)
      return true

func len*(timers: Timers): int = timers.entries.len
  ## Timers not yet fired or cancelled; a repeating timer counts until it is cancelled.

func nextDue*(timers: Timers): Option[MonoTime] =
  ## The earliest due time, or none with no timer.
  for entry in timers.entries:
    if result.isNone or entry.due < result.get: result = some(entry.due)

proc takeDue*(timers: var Timers, now: MonoTime): Option[FiredTimer] =
  ## Takes the earliest timer due at `now`; among equal due times, the one added first. A
  ## one-shot timer is removed. A repeating timer moves one interval on; when that is still not
  ## after `now` (the loop stalled), it moves to one interval after `now` instead, so missed
  ## turns are skipped and do not fire in a burst. Call it until it returns none.
  var index = -1
  for i, entry in timers.entries:
    if entry.due <= now and (index < 0 or entry.due < timers.entries[index].due or
        (entry.due == timers.entries[index].due and int(entry.id) < int(timers.entries[index].id))):
      index = i
  if index < 0: return
  let entry = timers.entries[index]
  result = some(FiredTimer(id: entry.id, callback: entry.callback))
  if entry.interval == DurationZero:
    timers.entries.delete(index)
  else:
    var due = later(entry.due, entry.interval)
    if due <= now: due = later(now, entry.interval)
    timers.entries[index].due = due

proc clear*(timers: var Timers) =
  ## Removes every timer. Ids keep counting.
  timers.entries.setLen(0)

# Half an interval, in ms × fps: a tick runs on any wake from this far before its due time.
const window = 500.0

func initTicks*(start: MonoTime): Ticks =
  ## A tick clock whose due times count from `start`.
  Ticks(start: start)

func elapsedMs(ticks: Ticks, now: MonoTime): float =
  float(max(0'i64, (now - ticks.start).inNanoseconds))/1e6

func reach(time, fps: float): int64 =
  ## The last due index a wake at `time` reaches.
  int64((time*fps + window)/1000.0)

proc subscribe*(ticks: var Ticks, now: MonoTime, fps: float, callback: TickProc): TickId =
  ## Calls `callback` `fps` times a second from the next `run` on, until `unsubscribe`. The
  ## subscriber starts from the first due index `now` does not reach, so it never ticks in the
  ## wake it joins. Raises `ValueError` unless `fps` is positive and finite.
  if not (fps > 0 and fps < Inf): raise newException(ValueError, "fps must be positive and finite")
  let time = ticks.elapsedMs(now)
  inc ticks.lastId
  result = TickId(ticks.lastId)
  ticks.tickers.add Ticker(id: result, fps: fps, next: reach(time, fps)+1, last: time,
    callback: callback)

proc unsubscribe*(ticks: var Ticks, id: TickId): bool {.discardable.} =
  ## Ends a subscriber. False when it already ended.
  for i, ticker in ticks.tickers:
    if ticker.id == id:
      ticks.tickers.delete(i)
      return true

func len*(ticks: Ticks): int = ticks.tickers.len
  ## The subscribers.

func nextDue*(ticks: Ticks): Option[MonoTime] =
  ## When the loop must wake for a tick: the fastest rate's next due time, or the end of a
  ## slower rate's window when that comes first. None with no subscriber. A `run` at this time
  ## always ticks.
  if ticks.tickers.len == 0: return
  var fastest = 0.0
  for ticker in ticks.tickers: fastest = max(fastest, ticker.fps)
  var due = Inf
  var owner = 0
  for i, ticker in ticks.tickers:
    let late = if ticker.fps == fastest: 0.0 else: window
    let at = (float(ticker.next)*1000.0 + late)/ticker.fps
    if at < due: (due, owner) = (at, i)
  if due*1e6 >= float(high(int64) - ticks.start.ticks): return some(MonoTime.high)
  var nanos = int64(due*1e6)
  # Rounding must not land a nanosecond short of the tick it wakes for.
  while reach(float(nanos)/1e6, ticks.tickers[owner].fps) < ticks.tickers[owner].next: inc nanos
  some(ticks.start + initDuration(nanoseconds = nanos))

proc run*(ticks: var Ticks, now: MonoTime): int {.discardable.} =
  ## Runs every tick due by `now` and returns how many callbacks ran. Call it on every wake,
  ## whatever caused it, before drawing. A subscriber added by a callback waits for its first due
  ## time; one ended by a callback does not run.
  let time = ticks.elapsedMs(now)
  var ids: seq[TickId]
  for ticker in ticks.tickers: ids.add ticker.id
  for id in ids:
    var callback: TickProc
    var tick: Tick
    for ticker in ticks.tickers.mitems:
      if ticker.id != id: continue
      let reached = reach(time, ticker.fps)
      if reached >= ticker.next:
        tick = Tick(elapsed: initDuration(nanoseconds = int64(max(0.0, time-ticker.last)*1e6)),
          ticks: int(reached+1-ticker.next))
        ticker.next = reached+1
        ticker.last = time
        callback = ticker.callback
      break
    if tick.ticks > 0:
      inc result
      if callback != nil: callback(tick)
