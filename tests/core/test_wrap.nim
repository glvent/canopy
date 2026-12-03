## Public wrapping and paragraph measurement: every measure agrees with what Paragraph renders.
import std/[options, random, unittest]

import canopy

const Words = ["a", "Canopy", "wrap", "measure", "世界", "café", "x", "longerwordthanmost", "  ",
    " ", "👩‍🔬", "end."]

proc randomText(r: var Rand): Text =
  var lines: seq[Line]
  for _ in 0..r.rand(4):
    var content = ""
    for i in 0..r.rand(12):
      if i > 0: content.add(if r.rand(5) == 0: "  " else: " ")
      content.add Words[r.rand(Words.high)]
    if r.rand(6) == 0: content = ""
    lines.add initLine(content)
  initText(lines)

proc markerRow(p: Paragraph, width: int): int =
  ## Renders `p` with one extra "§" line and returns the row the marker lands on, which is the
  ## number of rows the original content filled.
  var marked = p
  marked.text.lines.add initLine("§")
  let height = p.lineCount(width) + 4
  var buf = initBuffer(initRect(0, 0, width, height))
  marked.render(buf.area, buf)
  let inner = p.blockWidget.inner(buf.area)
  result = -1
  for y in inner.y..<inner.bottom:
    for x in inner.x..<inner.right:
      if buf[x, y].symbol == "§": return y - inner.y

suite "Wrap and paragraph measurement":
  test "wrappedHeight, wrap, lineCount and rendered rows agree":
    var r = initRand(302)
    for _ in 0..<400:
      let text = randomText(r)
      let width = r.rand(1..30)
      for trim in [true, false]:
        let expected = wrappedHeight(text, width, trim)
        check wrap(text, width, trim).len == expected
        var total = 0
        for line in text.lines: total += wrapLine(line, initStyle(), Alignment.Left, width, trim).len
        check total == expected
        let plain = initParagraph(text).withWrap(trim)
        check plain.lineCount(width) == expected
        check markerRow(plain, width) == expected
        let boxed = plain.withBlock(initBlock().withBorders(AllBorders).withPadding(
            horizontalPadding(1)))
        check boxed.lineCount(width + 4) == expected + 2
        check markerRow(boxed, width + 4) == expected

  test "row starts index the source graphemes":
    var r = initRand(7)
    for _ in 0..<200:
      let line = randomText(r).lines[0]
      var source: seq[StyledGrapheme]
      for g in line.styledGraphemes(initStyle()): source.add g
      let width = r.rand(1..12)
      var last = 0
      for row in wrapLine(line, initStyle(), Alignment.Left, width, r.rand(1) == 0):
        check row.start >= last
        last = row.start
        if row.graphemes.len > 0: check row.graphemes[0] == source[row.start]

  test "unwrapped paragraphs count logical lines and ignore scroll":
    let p = initParagraph("one\ntwo words here\nthree").withScroll(2, 0)
    check p.lineCount(3) == 3
    check p.lineWidth == 14
    check p.withBlock(initBlock().withBorders(AllBorders)).lineWidth == 16
    check p.withBlock(initBlock().withTitle("t")).lineCount(10) == 4

  test "block space counts borders, title rows and padding":
    let b = initBlock().withBorders({Border.Left, Border.Top}).withPadding(initPadding(1, 2, 3, 4))
    check b.horizontalSpace == 4
    check b.verticalSpace == 8
    check initBlock().withTitleBottom("t").verticalSpace == 1
    check initBlock().horizontalSpace == 0

  test "toLine merges equal styles and keeps alignment":
    let line = initLine([initSpan("ab"), initSpan("cd"), initSpan("e", initStyle().bold())])
    let row = wrapLine(line, initStyle(), Alignment.Center, 10, true)[0]
    let rebuilt = row.toLine
    check rebuilt.spans.len == 2
    check rebuilt.spans[0].content == "abcd"
    check rebuilt.alignment == some(Alignment.Center)
    check wrap(initText("abc def"), 3) == @[initLine("abc").withAlignment(Alignment.Left),
      initLine("def").withAlignment(Alignment.Left)]

  test "wrapLine stops at the row limit":
    let line = initLine("one two three four")
    let all = wrapLine(line, initStyle(), Alignment.Left, 5, true)
    check all.len == 4
    check wrapLine(line, initStyle(), Alignment.Left, 5, true, maxRows = 2) == all[0..1]
    check wrapLine(line, initStyle(), Alignment.Left, 5, true, maxRows = 0).len == 0

  test "zero width wraps to nothing":
    check wrappedHeight(initLine("abc"), 0) == 0
    check wrap(initText("abc"), 0).len == 0
    check initParagraph("abc").withWrap(true).lineCount(0) == 0
