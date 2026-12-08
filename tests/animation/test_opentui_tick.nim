## `Ticks` against OpenTUI's animation tick conformance vectors (tools/opentui/README.md), and
## `Timers` on their own.
##
## `animate` is OpenTUI's test loop of the same name (packages/rust/crates/opentui/tests/
## animation.rs, MIT): an idle loop stepped 1 ms at a time that paints at most 60 frames a second,
## wakes for the tick clock, and runs the due ticks before each frame.
import std/[algorithm, json, math, os, sequtils, strformat, sugar, unittest]
import canopy/ui/timers
import ../support/paths

type
  Animated = object
    frames: float          # Frames per second after the first second.
    ticks: seq[float]      # Each subscriber's ticks per second after the first second.
    gaps: seq[seq[float]]  # Each subscriber's gaps between ticks, in ms.
  Count = object
    ticks: int
    gaps: seq[float]
    last: float
    seen: bool

const frameInterval = 1_000_000_000 div 60 # Nanoseconds, as Rust's `Duration / 60`.

proc animate(rates, offsets: seq[float], live: bool, content: seq[int], seconds: int): Animated =
  let start = getMonoTime()
  var now = start
  var ticks = initTicks(start)
  var counts = newSeq[Count](rates.len)
  var needsFrame = false
  var lastFrame = none(MonoTime)
  var frames = 0
  proc ms(time: MonoTime): float = float((time - start).inNanoseconds)/1e6
  for millis in 0..<(1+seconds)*1000:
    for index, fps in rates:
      if int(offsets[index]) != millis: continue
      capture index:
        discard ticks.subscribe(now, fps, proc(tick: Tick) =
          let time = ms(now)
          if time <= 1000.0: return
          counts[index].ticks += tick.ticks
          if counts[index].seen: counts[index].gaps.add(time - counts[index].last)
          counts[index].last = time
          counts[index].seen = true
          needsFrame = true)
    if content.contains(millis): needsFrame = true
    let finish = now + initDuration(milliseconds = 1)
    while true:
      # The tick timer only asks for a frame; the frame runs the ticks.
      let due = ticks.nextDue
      if due.isSome and due.get <= now: needsFrame = true
      let wanted = needsFrame or live
      proc slot(): MonoTime =
        if lastFrame.isNone: now
        else: max(lastFrame.get + initDuration(nanoseconds = frameInterval), now)
      if wanted and slot() == now:
        ticks.run(now)
        needsFrame = false
        lastFrame = some(now)
        if millis >= 1000: inc frames
      var next = none(MonoTime)
      let timer = ticks.nextDue
      if timer.isSome and timer.get > now: next = timer
      if needsFrame or live:
        let frame = slot()
        if next.isNone or frame < next.get: next = some(frame)
      if next.isNone or next.get > finish:
        now = finish
        break
      now = next.get
  result.frames = frames/seconds
  for count in counts:
    result.ticks.add count.ticks/seconds
    result.gaps.add count.gaps

func numbers(node: JsonNode): seq[float] = node.elems.mapIt(it.getFloat)

suite "OpenTUI animation tick conformance":
  let fixture = parseFile(FixturesDir / "opentui" / "animation_tick.json")

  test "the fixture is the pinned schema":
    check fixture["schemaVersion"].getInt == 1
    check fixture["dependencies"]["opentui"].getStr == "c958ac51041445e0ba03ddfa9487d48846f948a5"
    check fixture["cases"].len == 15

  test "subscribers share the fastest rate's frames":
    var ran = 0
    for row in fixture["cases"]:
      if row["kind"].getStr != "opentui-animation-tick": continue
      let options = row["input"]["options"]
      # OpenTUI's Rust clock has no tolerance option either; those rows are for its TypeScript core.
      if options.hasKey("tolerance"): continue
      checkpoint row["name"].getStr
      let run = animate(numbers(row["input"]["rates"]), numbers(row["input"]["offsets"]),
        options.hasKey("live"), @[], 5)
      # `rust` holds the values for a 60 fps cap that paces frames 1/60 s apart, as this loop does.
      let frames = if options.hasKey("rust"): options["rust"][0].getFloat
        else: row["expected"]["frames"].getFloat
      let expected = if options.hasKey("rust"): numbers(options["rust"][1])
        else: numbers(row["expected"]["ticks"])
      check run.frames == frames
      check run.ticks == expected
      inc ran
    check ran == 12

  test "frames never exceed the fastest rate plus content frames":
    var row: JsonNode
    for candidate in fixture["cases"]:
      if candidate["kind"].getStr == "opentui-animation-bound": row = candidate
    let bound = row["input"]
    var seed = bound["seed"].getBiggestInt
    proc below(count: int): int =
      # Park-Miller, as in OpenTUI's suites, so the trials are the same.
      seed = seed*48271 mod 2147483647
      int(floor(float(seed-1)/2147483646.0*float(count)))
    let (bases, divisors, mixed) = (numbers(bound["bases"]), numbers(bound["divisors"]),
      numbers(bound["mixed"]))
    let seconds = bound["seconds"].getInt
    for trial in 0..<bound["trials"].getInt:
      let base = bases[below(bases.len)]
      let count = 1+below(3)
      var rates: seq[float]
      for _ in 0..<count:
        rates.add(if trial mod 3 == 2: mixed[below(mixed.len)] else: base/divisors[below(divisors.len)])
      var offsets: seq[float]
      for _ in rates: offsets.add float(below(200))
      let length = below(40)
      var content: seq[int]
      for _ in 0..<length: content.add 1000+below(2000)
      content.sort()
      let alone = animate(@[], @[], false, content, seconds)
      let run = animate(rates, offsets, false, content, seconds)
      checkpoint &"trial {trial}, rates {rates}, offsets {offsets}, frames {run.frames}, alone {alone.frames}"
      let fastest = max(rates)
      check run.frames <= min(fastest, 60.0)+alone.frames
      for index, fps in rates:
        let slack = min(1000.0/fps, 1000.0/fastest)+1000.0/60.0+1.0
        check abs(run.ticks[index]-fps) <= 1.0
        for gap in run.gaps[index]: check abs(gap-1000.0/fps) <= slack

suite "tick clock":
  let start = getMonoTime()
  proc at(ms: int): MonoTime = start + initDuration(milliseconds = ms)

  test "a subscriber never ticks in the wake it joins, and a late wake counts the missed ticks":
    var ticks = initTicks(start)
    var seen: seq[Tick]
    let id = ticks.subscribe(at(0), 10.0, proc(tick: Tick) = seen.add tick)
    check ticks.len == 1
    check ticks.run(at(0)) == 0
    check ticks.nextDue == some(at(100))
    check ticks.run(at(100)) == 1
    check ticks.run(at(100)) == 0
    check ticks.run(at(420)) == 1
    check seen.mapIt(it.ticks) == @[1, 3]
    check seen[1].elapsed == initDuration(milliseconds = 320)
    check ticks.unsubscribe(id)
    check not ticks.unsubscribe(id)
    check ticks.nextDue.isNone

  test "a slower rate wakes the loop only at the end of its window":
    var ticks = initTicks(start)
    discard ticks.subscribe(at(0), 20.0, nil)
    discard ticks.subscribe(at(0), 8.0, nil)
    check ticks.nextDue == some(at(50))
    check ticks.run(at(50)) == 1
    # 8 fps is due at 125 ms and ticks from 62.5 ms on, so the 100 ms frame carries it.
    check ticks.run(at(100)) == 2

  test "a rate must be positive and finite":
    var ticks = initTicks(start)
    expect ValueError: discard ticks.subscribe(at(0), 0.0, nil)
    expect ValueError: discard ticks.subscribe(at(0), Inf, nil)
    expect ValueError: discard ticks.subscribe(at(0), NaN, nil)

  test "a callback may end itself and add another subscriber":
    var ticks = initTicks(start)
    var ran = 0
    var id: TickId
    id = ticks.subscribe(at(0), 10.0, proc(tick: Tick) =
      inc ran
      ticks.unsubscribe(id)
      discard ticks.subscribe(at(100), 10.0, proc(tick: Tick) = inc ran))
    check ticks.run(at(100)) == 1
    check ticks.len == 1
    check ticks.run(at(200)) == 1
    check ran == 2

suite "timers":
  let start = getMonoTime()
  proc at(ms: int): MonoTime = start + initDuration(milliseconds = ms)
  func ms(n: int): Duration = initDuration(milliseconds = n)

  test "one-shot timers fire once, earliest first, then in the order added":
    var timers: Timers
    let late = timers.after(at(0), ms(30))
    let first = timers.after(at(0), ms(10))
    let second = timers.after(at(0), ms(10))
    check timers.len == 3
    check timers.nextDue == some(at(10))
    check timers.takeDue(at(9)).isNone
    check timers.takeDue(at(40)).get.id == first
    check timers.takeDue(at(40)).get.id == second
    check timers.takeDue(at(40)).get.id == late
    check timers.takeDue(at(40)).isNone
    check timers.len == 0 and timers.nextDue.isNone

  test "a zero or negative delay is due at once":
    var timers: Timers
    discard timers.after(at(5), DurationZero)
    discard timers.after(at(5), ms(-3))
    check timers.takeDue(at(5)).isSome and timers.takeDue(at(5)).isSome

  test "a repeating timer keeps its phase and skips turns a stalled loop missed":
    var timers: Timers
    var ran = 0
    let id = timers.every(at(0), ms(10), proc() = inc ran)
    let fired = timers.takeDue(at(10)).get
    fired.callback()
    check fired.id == id and ran == 1
    check timers.nextDue == some(at(20))
    check timers.takeDue(at(95)).isSome
    check timers.takeDue(at(95)).isNone
    check timers.nextDue == some(at(105))
    check timers.cancel(id)
    check not timers.cancel(id)
    check timers.len == 0

  test "an interval under a millisecond counts as one":
    var timers: Timers
    discard timers.every(at(0), DurationZero)
    check timers.nextDue == some(at(1))

  test "ids are never reused, and a far delay saturates":
    var timers: Timers
    let a = timers.after(at(0), ms(1))
    timers.clear()
    let b = timers.after(at(0), initDuration(days = 400*365))
    check a != b and $a == "1" and $b == "2"
    check timers.nextDue == some(MonoTime.high)
