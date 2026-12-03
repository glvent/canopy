## Spinner frames from caller-supplied time (Canopy extension).
import std/[times, unittest]

import canopy/ui/animation/index

func ms(value: int): Duration = initDuration(milliseconds = value)

suite "spinners":
  test "frames advance every interval and wrap":
    check frameAt(OrbitFrames, ms(0), ms(100)) == "◐"
    check frameAt(OrbitFrames, ms(99), ms(100)) == "◐"
    check frameAt(OrbitFrames, ms(100), ms(100)) == "◓"
    check frameAt(OrbitFrames, ms(450), ms(100)) == "◐"
    check BrailleSpinner.frame(ms(80 * 11)) == BrailleFrames[1]

  test "degenerate input shows the first frame or nothing":
    check frameAt(OrbitFrames, ms(-50), ms(100)) == "◐"
    check frameAt(OrbitFrames, ms(500), DurationZero) == "◐"
    check frameAt(newSeq[string](), ms(500), ms(100)) == ""

  test "reduced motion shows the still glyph and never wakes":
    check BrailleSpinner.frame(ms(240), reducedMotion = true) == "●"
    check Spinner(frames: @["a", "b"], interval: ms(10)).frame(ms(15), true) == "a"
    check BrailleSpinner.wakeIn(ms(10), reducedMotion = true) == -1
    check Spinner(frames: @["a"], interval: ms(10)).wakeIn(ms(3)) == -1

  test "wakeIn rounds up to the next frame change":
    check BrailleSpinner.wakeIn(ms(0)) == 80
    check BrailleSpinner.wakeIn(ms(79)) == 1
    check BrailleSpinner.wakeIn(ms(80)) == 80
    check BrailleSpinner.wakeIn(initDuration(microseconds = 79_500)) == 1
    check OrbitSpinner.wakeIn(ms(170)) == 150
