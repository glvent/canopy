## Pasting into TextArea and TextInput against OpenTUI's paste conformance vectors
## (tools/opentui/README.md).
##
## Two Canopy settings differ from OpenTUI's defaults, and the test accounts for both: an
## editor expands a tab to `tabWidth` spaces, and a single-line editor drops line breaks only
## under `NewlinePolicy.Strip` (the default turns them into spaces).
import std/[json, os, strutils, unittest]

import canopy/ui/controls/index

import ../support/[opentui_support, paths, interaction_support]

suite "OpenTUI paste conformance":
  let fixture = parseFile(FixturesDir / "opentui" / "paste.json")

  test "the fixture is the pinned schema":
    check fixture["schemaVersion"].getInt == 1
    check fixture["cases"].len == 18

  test "a paste leaves what OpenTUI's Textarea and Input hold":
    for row in fixture["cases"]:
      checkpoint row["name"].getStr
      let pasted = unhex(row["input"]["pasted"].getStr)
      var area = initTextAreaState(id("area"), "x")
      area.editor.moveDocumentEnd()
      area.insertText(pasted)
      check area.text == row["expected"]["textarea"].getStr.replace("\t", "    ")
      var line = initTextInputState(id("line"), "x", newlinePolicy = NewlinePolicy.Strip)
      line.editor.moveDocumentEnd()
      line.insertText(pasted)
      check line.text == row["expected"]["input"].getStr.replace("\t", "    ")
