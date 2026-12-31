## Converts OpenTUI conformance vectors to Canopy schema-v1 fixtures.
##
## Usage: `nim r tools/opentui/import.nim <opentui-checkout> [output-dir]`. The checkout must be at
## the pinned commit; the importer refuses any other. See tools/opentui/README.md.
import std/[json, os, osproc, strutils]

const
  PinnedCommit* = "c958ac51041445e0ba03ddfa9487d48846f948a5"
  Sources = [
    ("packages/core/src/tests/markdown-block-rows.conformance.json", "markdown_blocks.json"),
    ("packages/core/src/renderables/editor-controls.conformance.json", "editor_controls.json"),
    ("packages/core/src/renderables/input-max-length.conformance.json", "input_max_length.json"),
    ("packages/core/src/renderables/diff.conformance.json", "diff.json"),
    ("packages/core/src/renderables/markdown.conformance.json", "markdown.json"),
    ("packages/core/src/renderables/markdown-task-markers.conformance.json", "markdown_tasks.json"),
    ("packages/native/src/tests/fixtures/text-corpus.json", "select.json"),
    ("packages/core/src/tests/fixtures/interaction-machines.json", "interaction_machines.json"),
    ("packages/native/src/tests/fixtures/terminal-replies.json", "terminal_replies.json"),
    ("packages/core/src/lib/stdin-parser.conformance.json", "stdin_parser.json"),
    ("packages/core/src/renderables/paste.conformance.json", "paste.json"),
    ("packages/core/src/theme-mode.conformance.json", "theme_mode.json"),
    ("packages/core/src/tests/animation-tick.conformance.json", "animation_tick.json")]

func hex(bytes: string): string =
  for c in bytes: result.add toHex(ord(c), 2).toLowerAscii

# A step is one read: text (its UTF-8 bytes), byte values, or null for the Escape timeout.
func stepNode(step: JsonNode): JsonNode =
  case step.kind
  of JNull: newJNull()
  of JString: %hex(step.getStr)
  of JArray:
    var bytes = ""
    for b in step: bytes.add char(b.getInt)
    %hex(bytes)
  else: raise newException(ValueError, "unexpected step: " & $step)

func parserCases(source: JsonNode): JsonNode =
  result = newJArray()
  for row in source["rows"]:
    var steps = newJArray()
    for step in row[1]: steps.add stepNode(step)
    var input = %*{"steps": steps, "kitty": false, "pending": []}
    if row.len > 4:
      if row[4].hasKey("kitty"): input["kitty"] = row[4]["kitty"]
      if row[4].hasKey("pending"): input["pending"] = row[4]["pending"]
    var item = %*{"kind": "opentui-stdin-parser", "name": row[0], "input": input,
      "expected": {"events": row[2]}}
    if row.len > 3 and row[3].kind == JString: item["issue"] = row[3]
    result.add item

func pasteCases(source: JsonNode): JsonNode =
  result = newJArray()
  for row in source["rows"]:
    result.add %*{"kind": "opentui-paste", "name": row[0], "input": {"pasted": hex(row[1].getStr)},
      "expected": {"textarea": row[2], "input": row[3]}}

func themeCases(source: JsonNode): JsonNode =
  result = newJArray()
  for row in source["rows"]:
    var item = %*{"kind": "opentui-theme-mode", "name": row[0],
      "input": {"reply": hex(row[1].getStr)}, "expected": {"mode": row[2]}}
    if row.len > 3: item["issue"] = row[3]
    result.add item

func tickCases(source: JsonNode): JsonNode =
  result = newJArray()
  for row in source["frames"]:
    result.add %*{"kind": "opentui-animation-tick", "name": row[0],
      "input": {"rates": row[1], "offsets": row[2], "options": row[3]},
      "expected": {"frames": row[4], "ticks": row[5]}}
  result.add %*{"kind": "opentui-animation-bound", "name": "bound", "input": source["bound"],
    "expected": {}}

func replyCases(source: JsonNode): JsonNode =
  result = newJArray()
  for row in source["rows"]:
    var reads = newJArray()
    for chunk in row[1]: reads.add stepNode(chunk)
    let context = if row.len > 3: row[3] else: newJObject()
    result.add %*{"kind": "opentui-terminal-replies", "name": row[0],
      "input": {"reads": reads, "context": context}, "expected": row[2]}

proc main() =
  if paramCount() < 1: quit("usage: import <opentui-checkout> [output-dir]", 2)
  let checkout = paramStr(1)
  let output = if paramCount() > 1: paramStr(2) else: "tests/fixtures/opentui"
  let (head, code) = execCmdEx("git -C " & quoteShell(checkout) & " rev-parse HEAD")
  if code != 0 or head.strip != PinnedCommit:
    quit("checkout is not at " & PinnedCommit & ": " & head.strip, 1)
  createDir(output)
  for (path, name) in Sources:
    let source = parseFile(checkout / path)
    if name == "interaction_machines.json": source["format"] = %"State maps to [expected value, transitions]"
    let cases = case name
      of "markdown.json", "markdown_tasks.json":
        var documents = newJArray()
        for row in source["rows"]:
          if name == "markdown.json":
            var expected = %*{"html": row[2], "fails": row[3]}
            if row.len > 4: expected["frames"] = row[4]
            documents.add %*{"kind": "opentui-markdown", "name": row[0],
              "input": {"chunks": row[1]}, "expected": expected}
          else:
            var expected = %*{"frame": row[5]}
            if row.len > 6: expected["then"] = row[6]
            documents.add %*{"kind": "opentui-tasks", "name": row[0],
              "input": {"width": row[1], "conceal": row[2], "markers": row[3],
                "source": row[4]}, "expected": expected}
        documents
      of "editor_controls.json", "input_max_length.json":
        var edits = newJArray()
        for row in source["rows"]:
          let last = if name == "editor_controls.json": 4 else: 5
          var args = newJArray()
          for i in 1..<last: args.add row[i]
          edits.add %*{"kind": "opentui-edit", "name": row[0], "input": args, "expected": row[last]}
        edits
      of "markdown_blocks.json":
        var blocks = newJArray()
        for row in source["rows"]:
          blocks.add %*{"kind": "opentui-block-rows", "name": row[0],
            "input": {"chunks": row[1], "width": row[2]},
            "expected": {"committed": row[3], "rows": row[4]}}
        blocks
      of "diff.json":
        var patches = newJArray()
        for row in source["rows"]:
          patches.add %*{"kind": "opentui-diff", "name": row[0], "input": row[1], "expected": row[2]}
        patches
      of "select.json":
        var selections = newJArray()
        for row in source["rows"]:
          if not row.hasKey("select"): continue
          for pair in row["select"]:
            selections.add %*{"kind": "opentui-select", "name": row["id"],
              "input": {"text": row["text"], "first": pair[0], "last": pair[1]},
              "expected": pair[2]}
        selections
      of "interaction_machines.json":
        var machines = newJArray()
        for name in ["scroll-top", "scroll-bottom", "selection"]:
          let machine = source["machines"][name]
          machines.add %*{"kind": "opentui-machine", "name": name,
            "input": {"depth": source["depth"], "initial": machine["initial"]},
            "expected": machine["states"]}
        machines
      of "terminal_replies.json": replyCases(source)
      of "stdin_parser.json": parserCases(source)
      of "paste.json": pasteCases(source)
      of "theme_mode.json": themeCases(source)
      else: tickCases(source)
    let fixture = %*{"schemaVersion": 1, "cases": cases, "format": source["format"],
      "dependencies": {"opentui": PinnedCommit},
      "generatedBy": {"command": "nim r tools/opentui/import.nim <opentui-checkout>",
        "source": path}}
    writeFile(output / name, fixture.pretty & "\n")
    echo name, ": ", cases.len, " cases"

main()
