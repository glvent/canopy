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
    var frameCases: int
    for row in cases:
      let name = row["name"].getStr
      var stream = initMarkdown(streaming = true, math = name.startsWith("math"))
      var input = ""
      for chunk in row["input"]["chunks"]:
        let before = stream.committedBlockCount
        let value = chunk.getStr
        let split = value.len div 2
        stream.append(value[0..<split])
        stream.append(value[split..^1])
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
        let frames = row["expected"]["frames"]
        let expected = frames[frames.len-1].getStr
        doAssert stream.screen(60) == expected, name
    check frameCases == 110
