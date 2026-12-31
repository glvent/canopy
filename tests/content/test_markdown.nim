import std/[json, unittest, os, options, strutils]
import canopy
import std/unicode as uni
import canopy/ui/widgets/markdown
import ../support/paths

proc screen(md: Markdown, width: int): string =
  var lines: seq[string]
  for line in md.lines(width): lines.add uni.strip($line,leading = false)
  lines.join("\n")

proc markers(md: var Markdown, value: JsonNode) =
  if value.kind != JNull:
    md.checked = value["checked"].getStr
    md.unchecked = value["unchecked"].getStr

suite "Markdown":
  test "task marker oracle, including live changes and hanging indentation":
    let cases = parseFile(FixturesDir/"opentui"/"markdown_tasks.json")["cases"]
    check cases.len == 7
    for row in cases:
      let input = row["input"]
      let width = input["width"].getInt
      var md = initMarkdown(input["source"].getStr, streaming = true)
      md.conceal = input["conceal"].getBool
      md.markers(input["markers"])
      check md.screen(width) == row["expected"]["frame"].getStr
      if row["expected"].hasKey("then"):
        let update = row["expected"]["then"]
        md.markers(update[0])
        check md.screen(width) == update[1].getStr

  test "cell links, nested styles and HTML5 references":
    let md = initMarkdown("**hello** [世界](https://example.com) &amp; &copy; &#x41;")
    check md.screen(40) == "hello 世界 (https://example.com) & © A"
    check md.targetAt(9,0,40) == some("https://example.com")
    var b = initBuffer(initRect(0,0,40,1))
    md.render(b.area,b)
    check Modifier.Bold in b[0,0].modifiers
    check b[6,0].link.url == "https://example.com"
    check detectLinks("(https://example.com/a(b)).")[0].url == "https://example.com/a(b)"

  test "every upstream stream finishes like a fresh parse":
    let cases = parseFile(FixturesDir/"opentui"/"markdown.json")["cases"]
    check cases.len == 870
    var frameCases, checkedFrames: int
    for row in cases:
      let name = row["name"].getStr
      var stream = initMarkdown(streaming = true, math = name.startsWith("math"))
      stream.conceal = not name.startsWith("source ")
      var input = ""
      for i in 0..<row["input"]["chunks"].len:
        let chunk = row["input"]["chunks"][i]
        let before = stream.committedBlockCount
        let value = chunk.getStr
        let split = value.len div 2
        stream.append(value[0..<split])
        stream.append(value[split..^1])
        if row["expected"].hasKey("frames") and i < row["expected"]["frames"].len-1:
          doAssert stream.screen(60) == row["expected"]["frames"][i].getStr, name
          inc checkedFrames
        input.add value
        doAssert stream.committedBlockCount >= before
      stream.finish()
      stream.conceal = not name.startsWith("source ")
      var reference = initMarkdown(input,math = stream.math)
      reference.conceal = stream.conceal
      doAssert stream.blocks == reference.blocks, name
      doAssert stream.screen(60) == reference.screen(60), name
      if row["expected"].hasKey("frames"):
        inc frameCases
        inc checkedFrames
        let frames = row["expected"]["frames"]
        let expected = frames[frames.len-1].getStr
        doAssert stream.screen(60) == expected, name
    check frameCases == 110
    check checkedFrames == 159

  test "streamed Markdown commits only stable top-level rows":
    let cases = parseFile(FixturesDir/"opentui"/"markdown_blocks.json")["cases"]
    check cases.len == 1
    for row in cases:
      let width = row["input"]["width"].getInt
      var md = initMarkdown(streaming = true)
      for chunk in row["input"]["chunks"]: md.append(chunk.getStr)
      check md.committedBlockCount == row["expected"]["committed"].getInt
      let ranges = md.blockRows(width)
      check ranges.len == row["expected"]["rows"].len
      for i,bounds in ranges:
        check %[bounds.first,bounds.last] == row["expected"]["rows"][i]
      var t = initTerminal(initTestBackend(width,24),splitFooter(4))
      defer: t.restore()
      var surface: ScrollbackSurface
      surface.commit(t,md,width)
      surface.commit(t,md,width)
      check surface.committedRows == 9
      check t.pendingScrollback == 1
      md.finish()
      surface.commit(t,md,width)
      check surface.committedRows == 15
