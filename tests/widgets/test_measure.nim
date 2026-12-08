## The `measure(widget, width)` contract.
import std/unittest

import canopy

type
  Fixed = object
  Negative = object
  Opaque = object

func measure(w: Fixed, width: int): int = width div 2
func measure(w: Negative, width: int): int = -5

suite "measure":
  test "built-in widgets report the rows they need at a width":
    let paragraph = initParagraph("one two three four").withWrap(initWrap())
    check paragraph.measure(80) == 1
    check paragraph.measure(9) == 3
    check paragraph.measure(5) == 4
    check initParagraph("a\nb\nc").measure(10) == 3
    check initList([initListItem("a"), initListItem("b"), initListItem("c")]).measure(10) == 3
    check initList([initListItem("a"), initListItem("b")]).withBlock(initBlock().withBorders(AllBorders)).measure(10) == 4
    check initBlock().measure(10) == 0
    check initBlock().withBorders(AllBorders).measure(10) == 2
    check initText("a\nb").measure(3) == 2
    check initLine("abc").measure(1) == 1
    check initSpan("abc").measure(1) == 1

  test "hasMeasure and measureHeight see any type with a measure proc":
    check hasMeasure(initParagraph("x"))
    check hasMeasure(Fixed())
    check not hasMeasure(Opaque())
    check not hasMeasure(42)
    check measureHeight(Fixed(), 10) == 5
    check measureHeight(Negative(), 10) == 0
    check measureHeight(initParagraph("a\nb"), 4) == 2
