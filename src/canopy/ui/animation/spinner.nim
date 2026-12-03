## Spinners (Canopy extension): frame sets and the frame to show at a time the caller passes in.
## Nothing here reads a clock or schedules redraws; use `wakeIn` to fold the next frame change
## into the event loop's poll timeout.
import std/times

type
  Spinner* = object
    ## `frames` cycle every `interval`; `still` replaces them under reduced motion.
    frames*: seq[string]
    interval*: Duration
    still*: string

const
  BrailleFrames* = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]
  OrbitFrames* = ["◐", "◓", "◑", "◒"]
  BrailleSpinner* = Spinner(frames: @BrailleFrames, interval: initDuration(milliseconds = 80),
    still: "●")
  OrbitSpinner* = Spinner(frames: @OrbitFrames, interval: initDuration(milliseconds = 160),
    still: "◐")

func frameIndex(count: int, elapsed, interval: Duration): int =
  if count == 0 or interval <= DurationZero or elapsed <= DurationZero: 0
  else: int((elapsed.inNanoseconds div interval.inNanoseconds) mod count.int64)

func frameAt*(frames: openArray[string], elapsed, interval: Duration): string =
  ## The frame showing `elapsed` after the spinner started, advancing every `interval`. Empty
  ## when there are no frames; the first frame when `elapsed` or `interval` is not positive.
  if frames.len == 0: "" else: frames[frameIndex(frames.len, elapsed, interval)]

func frame*(spinner: Spinner, elapsed: Duration, reducedMotion = false): string =
  ## The frame at `elapsed`, or `still` (the first frame if `still` is empty) under reduced
  ## motion.
  if reducedMotion:
    if spinner.still.len > 0: spinner.still
    else: frameAt(spinner.frames, DurationZero, spinner.interval)
  else: frameAt(spinner.frames, elapsed, spinner.interval)

func wakeIn*(spinner: Spinner, elapsed: Duration, reducedMotion = false): int =
  ## Milliseconds, rounded up, until the frame changes after `elapsed`; -1 when it never does
  ## (reduced motion, one frame or no interval), to fold into the poll timeout.
  if reducedMotion or spinner.frames.len < 2 or spinner.interval <= DurationZero: return -1
  let step = spinner.interval.inNanoseconds
  let left = step - (if elapsed <= DurationZero: 0'i64 else: elapsed.inNanoseconds mod step)
  int((left + 999_999) div 1_000_000)
