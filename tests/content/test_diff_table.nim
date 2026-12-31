import std/[unittest, os, json, sets, strutils, sequtils]
import canopy
import canopy/ui/widgets/[diff, texttable]
import ../support/paths

suite "Diff and TextTable":
  test "first patch and all upstream hunk boundaries":
    let cases = parseFile(FixturesDir/"opentui"/"diff.json")["cases"]
    check cases.len == 15
    for row in cases:
      if row["expected"].kind == JString:
        expect ValueError: discard parsePatch(row["input"].getStr)
      else:
        check %parsePatch(row["input"].getStr).mapIt(it.lines) == row["expected"]
  test "Myers reconstructs both inputs and preserves common lines":
    for a in [newSeq[string](), @["a"], @["a","b","a"], @["a","b","c"]]:
      for b in [newSeq[string](), @["b"], @["a","a"], @["b","a","c"]]:
        let edits = myers(a,b)
        check edits.filterIt(it[0]!='+').mapIt(it[1..^1]) == a
        check edits.filterIt(it[0]!='-').mapIt(it[1..^1]) == b
    check myers(["a","b"],["a","c"]) == @[" a","-b","+c"]
  test "split wrapping, concealment and shared scroll":
    var d = diffTexts("old longer text\nsame","new\nsame",true)
    let rows = d.lines(23)
    check rows.len > 2
    for row in rows: check ($row).find("│") == 11
    d.concealed.incl 2
    check d.lines(23).len == rows.len-1
    var other = d
    syncScroll(d,other,1)
    check other.offset == 1
  test "fitting and TSV preserve logical cell content":
    var grid = initTextTable(@[@["a","界"],@["b","longer line"]])
    grid.selected = initRect(0,0,2,2)
    check grid.tsv == "a\t界\nb\tlonger line"
    grid.fullWidth = true
    for fit in ColumnFit:
      grid.fit = fit
      for w in 6..40:
        for row in grid.lines(w): check row.width == w
    grid.border = GridBorder.Double
    check ($grid.lines(10)[0]).startsWith("╔")
