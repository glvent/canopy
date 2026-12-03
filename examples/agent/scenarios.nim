## Scripted agent runs. Each scenario is plain data: the session plays its steps with realistic
## pacing. Nothing here touches the file system or the network.
import std/strutils

type
  StepKind* {.pure.} = enum Think, Say, Tool, Plan, Mark
  PlanState* {.pure.} = enum Todo, Active, Done
  ToolKind* {.pure.} = enum Read, Search, List, Shell, Edit, Write
  DiffLine* = object
    sign*: char ## '+', '-', ' ' or '@' for a hunk header.
    number*: int ## Line number in the new file; 0 for removed lines and headers.
    text*: string
  Step* = object
    case kind*: StepKind
    of StepKind.Think:
      thought*: string
      thinkMs*: int
    of StepKind.Say:
      text*: string
    of StepKind.Tool:
      tool*: ToolKind
      target*: string ## Path, command or pattern shown in the card header.
      output*: seq[string]
      diff*: seq[DiffLine]
      toolMs*: int
      risky*: bool ## Asks for permission unless auto-approve is on.
      failed*: bool
      summary*: string ## Short result shown at the right of the header.
    of StepKind.Plan:
      items*: seq[string]
    of StepKind.Mark:
      index*: int
      state*: PlanState
  Scenario* = object
    title*: string ## Short name for the session header and the palette.
    prompt*: string ## Suggested prompt that triggers it.
    keywords*: seq[string]
    steps*: seq[Step]

func think(thought: string, ms = 1400): Step = Step(kind: StepKind.Think, thought: thought, thinkMs: ms)
func say(text: string): Step = Step(kind: StepKind.Say, text: text)
func plan(items: varargs[string]): Step = Step(kind: StepKind.Plan, items: @items)
func mark(index: int, state: PlanState): Step = Step(kind: StepKind.Mark, index: index, state: state)

func tool(kind: ToolKind, target: string, output: openArray[string] = [], ms = 700,
    risky = false, failed = false, summary = ""): Step =
  Step(kind: StepKind.Tool, tool: kind, target: target, output: @output, toolMs: ms,
    risky: risky, failed: failed, summary: summary)

func edit(path: string, firstLine: int, hunk: string, ms = 500): Step =
  ## A risky Edit step from a unified-diff style hunk: lines start with '+', '-' or ' '.
  var diff: seq[DiffLine]
  var number = firstLine
  var added, removed: int
  for raw in hunk.dedent.strip(leading = false).splitLines:
    let sign = if raw.len > 0: raw[0] else: ' '
    let text = if raw.len > 1: raw[1..^1] else: ""
    case sign
    of '+':
      diff.add(DiffLine(sign: '+', number: number, text: text)); inc number; inc added
    of '-':
      diff.add(DiffLine(sign: '-', number: 0, text: text)); inc removed
    else:
      diff.add(DiffLine(sign: ' ', number: number, text: text)); inc number
  let header = DiffLine(sign: '@', text: "@@ -" & $firstLine & " +" & $firstLine & " @@")
  Step(kind: StepKind.Tool, tool: ToolKind.Edit, target: path, diff: @[header] & diff,
    toolMs: ms, risky: true, summary: "+" & $added & " -" & $removed)

let library* = @[
  Scenario(title: "Fix duration parsing", prompt: "Fix the failing duration test",
    keywords: @["fix", "test", "fail", "bug", "broken", "duration"],
    steps: @[
      plan("Reproduce the failure", "Find the root cause", "Patch and re-run the suite"),
      mark(0, PlanState.Active),
      think("The user wants the failing test fixed. I should run the suite first to see " &
        "which test fails and how, instead of guessing from the code."),
      tool(ToolKind.Shell, "nimble test", ms = 1800, risky = true, failed = true,
        summary = "1 failed", output = [
          "[Suite] duration parsing",
          "  [OK] parses plain seconds",
          "  [OK] rejects unknown units",
          "  [FAILED] parses mixed units",
          "    tests/test_duration.nim(42, 12): Check failed: parse(\"1h30m\") == 5400",
          "    parse(\"1h30m\") was 3600",
          "",
          "12 passed · 1 failed · 0.84s"]),
      mark(0, PlanState.Done), mark(1, PlanState.Active),
      say("One test fails: `parse(\"1h30m\")` returns **3600** instead of **5400**, so the " &
        "minutes are lost. Let me read the parser."),
      tool(ToolKind.Search, "proc parse", summary = "1 match",
        output = ["src/duration.nim:18  proc parse*(text: string): int ="]),
      tool(ToolKind.Read, "src/duration.nim", summary = "34 lines", output = [
        "18  proc parse*(text: string): int =",
        "19    ## Parses \"90s\", \"5m\" or \"1h30m\" into seconds.",
        "20    var total, value = 0",
        "21    for c in text:",
        "22      case c",
        "23      of '0'..'9': value = value * 10 + (ord(c) - ord('0'))",
        "24      of 'h': return value * 3600",
        "25      of 'm': return value * 60",
        "26      of 's': total += value; value = 0",
        "27      else: raise newException(ValueError, \"bad unit: \" & c)",
        "28    total"]),
      think("Lines 24 and 25 return as soon as they see an hour or minute unit, so anything " &
        "after the first unit is dropped. Seconds already accumulate into total; hours and " &
        "minutes should do the same and reset value.", 1600),
      mark(1, PlanState.Done), mark(2, PlanState.Active),
      edit("src/duration.nim", 22, """
         case c
         of '0'..'9': value = value * 10 + (ord(c) - ord('0'))
        -of 'h': return value * 3600
        -of 'm': return value * 60
        +of 'h': total += value * 3600; value = 0
        +of 'm': total += value * 60; value = 0
         of 's': total += value; value = 0
      """),
      tool(ToolKind.Shell, "nimble test", ms = 1600, risky = true, summary = "13 passed",
        output = ["[Suite] duration parsing", "  [OK] parses plain seconds",
          "  [OK] rejects unknown units", "  [OK] parses mixed units", "",
          "13 passed · 0.81s"]),
      mark(2, PlanState.Done),
      say("Fixed. `parse` returned as soon as it met an `h` or `m` unit, so everything after " &
        "it was dropped. Both units now **accumulate** into `total` like seconds already did.\n" &
        "- `src/duration.nim`: 2 lines changed\n" &
        "- All 13 tests pass")]),

  Scenario(title: "Add a --json flag", prompt: "Add a --json flag to the CLI",
    keywords: @["add", "flag", "json", "feature", "cli", "option"],
    steps: @[
      plan("Read the CLI entry point", "Add the flag and JSON output", "Document it",
        "Try it end to end"),
      mark(0, PlanState.Active),
      think("A new output mode. I need to see how the CLI parses arguments today so the " &
        "flag fits the existing style.", 1100),
      tool(ToolKind.Read, "src/cli.nim", summary = "41 lines", output = [
        " 9  proc main() =",
        "10    var human = true",
        "11    for kind, key, value in getopt():",
        "12      case kind",
        "13      of cmdLongOption:",
        "14        if key == \"raw\": human = false",
        "15      of cmdArgument:",
        "16        let seconds = parse(key)",
        "17        echo if human: pretty(seconds) else: $seconds",
        "18      else: discard"]),
      mark(0, PlanState.Done), mark(1, PlanState.Active),
      say("Options are parsed with `getopt`. I'll add `--json` next to `--raw` and print one " &
        "object per argument."),
      edit("src/cli.nim", 10, """
         var human = true
        +var json = false
         for kind, key, value in getopt():
           case kind
           of cmdLongOption:
             if key == "raw": human = false
        +    elif key == "json": json = true
           of cmdArgument:
             let seconds = parse(key)
        -    echo if human: pretty(seconds) else: $seconds
        +    if json: echo %*{"input": key, "seconds": seconds, "human": pretty(seconds)}
        +    else: echo if human: pretty(seconds) else: $seconds
      """),
      mark(1, PlanState.Done), mark(2, PlanState.Active),
      edit("README.md", 27, """
         | `--raw` | Print plain seconds |
        +| `--json` | Print one JSON object per argument |
      """, ms = 350),
      mark(2, PlanState.Done), mark(3, PlanState.Active),
      tool(ToolKind.Shell, "nim r src/cli.nim --json 1h30m 90s", ms = 2200, risky = true,
        summary = "exit 0", output = [
          "{\"input\":\"1h30m\",\"seconds\":5400,\"human\":\"1h 30m\"}",
          "{\"input\":\"90s\",\"seconds\":90,\"human\":\"1m 30s\"}"]),
      mark(3, PlanState.Done),
      say("Added `--json`. Each argument prints one object with the **input**, the " &
        "**seconds** and the **human** form, which makes the output easy to pipe into `jq`.\n" &
        "- `src/cli.nim`: new flag and output branch\n" &
        "- `README.md`: documented next to `--raw`")]),

  Scenario(title: "Explain the architecture", prompt: "Explain how this project is organized",
    keywords: @["explain", "how", "architecture", "overview", "organized", "what", "why"],
    steps: @[
      plan("Map the source tree", "Read the core modules", "Summarize"),
      mark(0, PlanState.Active),
      tool(ToolKind.List, "src/**/*.nim", ms = 400, summary = "6 files", output = [
        "src/cli.nim", "src/duration.nim", "src/format.nim", "src/server.nim",
        "src/router.nim", "src/store.nim"]),
      mark(0, PlanState.Done), mark(1, PlanState.Active),
      tool(ToolKind.Read, "src/server.nim", summary = "88 lines", output = [
        " 1  import std/asynchttpserver",
        " 2  import router, store",
        " 3",
        "12  proc serve*(port: Port, db: Store) {.async.} =",
        "13    let routes = initRouter(db)",
        "14    await newAsyncHttpServer().serve(port, routes.dispatch)"]),
      tool(ToolKind.Read, "src/router.nim", summary = "64 lines", output = [
        " 8  proc initRouter*(db: Store): Router =",
        " 9    result.get(\"/timers\", listTimers)",
        "10    result.post(\"/timers\", createTimer)",
        "11    result.delete(\"/timers/:id\", deleteTimer)"]),
      think("Two entry points share the same core: the CLI formats durations directly, and " &
        "the server exposes timers over HTTP through the router and store.", 1200),
      mark(1, PlanState.Done), mark(2, PlanState.Active),
      say("The project is a small timer service with **two front ends** over one core.\n" &
        "- `duration.nim` and `format.nim` are the pure core: parsing and pretty-printing\n" &
        "- `cli.nim` is a thin command line wrapper around that core\n" &
        "- `server.nim` starts an async HTTP server and hands requests to `router.nim`\n" &
        "- `router.nim` maps `/timers` routes to handlers that read and write `store.nim`\n" &
        "Data flows one way: request, router, store, then `format.nim` for the response. " &
        "Nothing in the core imports the server, so it stays easy to test."),
      mark(2, PlanState.Done)]),

  Scenario(title: "Refactor config loading", prompt: "Refactor config loading into one place",
    keywords: @["refactor", "clean", "config", "tidy", "simplify"],
    steps: @[
      plan("Find every config read", "Introduce loadConfig", "Replace the call sites",
        "Run the tests"),
      mark(0, PlanState.Active),
      tool(ToolKind.Search, "getEnv(\"TIMER_", summary = "4 matches", output = [
        "src/server.nim:20   let port = getEnv(\"TIMER_PORT\", \"8080\").parseInt",
        "src/server.nim:21   let host = getEnv(\"TIMER_HOST\", \"127.0.0.1\")",
        "src/store.nim:9     let path = getEnv(\"TIMER_DB\", \"timers.db\")",
        "src/cli.nim:7       let tz = getEnv(\"TIMER_TZ\", \"UTC\")"]),
      think("Four modules read environment variables directly, each with its own default. " &
        "A single Config object loaded once keeps the defaults in one place and makes " &
        "tests able to pass a config instead of mutating the environment.", 1700),
      mark(0, PlanState.Done), mark(1, PlanState.Active),
      Step(kind: StepKind.Tool, tool: ToolKind.Write, target: "src/config.nim", toolMs: 600,
        risky: true, summary: "new · 14 lines", diff: @[
          DiffLine(sign: '@', text: "@@ new file @@"),
          DiffLine(sign: '+', number: 1, text: "type Config* = object"),
          DiffLine(sign: '+', number: 2, text: "  port*: int"),
          DiffLine(sign: '+', number: 3, text: "  host*, dbPath*, timezone*: string"),
          DiffLine(sign: '+', number: 4, text: ""),
          DiffLine(sign: '+', number: 5, text: "proc loadConfig*(): Config ="),
          DiffLine(sign: '+', number: 6, text: "  Config(port: getEnv(\"TIMER_PORT\", \"8080\").parseInt,"),
          DiffLine(sign: '+', number: 7, text: "    host: getEnv(\"TIMER_HOST\", \"127.0.0.1\"),"),
          DiffLine(sign: '+', number: 8, text: "    dbPath: getEnv(\"TIMER_DB\", \"timers.db\"),"),
          DiffLine(sign: '+', number: 9, text: "    timezone: getEnv(\"TIMER_TZ\", \"UTC\"))")]),
      mark(1, PlanState.Done), mark(2, PlanState.Active),
      edit("src/server.nim", 19, """
         proc main() =
        -  let port = getEnv("TIMER_PORT", "8080").parseInt
        -  let host = getEnv("TIMER_HOST", "127.0.0.1")
        -  waitFor serve(Port(port), host, openStore())
        +  let config = loadConfig()
        +  waitFor serve(Port(config.port), config.host, openStore(config.dbPath))
      """),
      edit("src/store.nim", 8, """
        -proc openStore*(): Store =
        -  let path = getEnv("TIMER_DB", "timers.db")
        +proc openStore*(path: string): Store =
           result = Store(db: open(path, "", "", ""))
      """, ms = 400),
      mark(2, PlanState.Done), mark(3, PlanState.Active),
      tool(ToolKind.Shell, "nimble test", ms = 1900, risky = true, summary = "13 passed",
        output = ["[Suite] duration parsing", "  [OK] 4 tests", "[Suite] store",
          "  [OK] 5 tests", "[Suite] router", "  [OK] 4 tests", "", "13 passed · 1.12s"]),
      mark(3, PlanState.Done),
      say("Config now loads in **one place**. `src/config.nim` owns every variable and its " &
        "default; `server.nim` loads it once and passes values down.\n" &
        "- `openStore` takes the path, so tests no longer set `TIMER_DB`\n" &
        "- `cli.nim` still reads `TIMER_TZ` directly; say the word and I'll move it too")])]

func fallback*(prompt: string): Scenario =
  ## The reply when no scenario matches: honest about being a scripted demo.
  Scenario(title: "Scripted demo", prompt: prompt, steps: @[
    think("This prompt doesn't match any of the scripted runs, so the demo can't act on it.",
      900),
    say("This harness replays **scripted** runs, so I can't really work on “" & prompt &
      "”. Try one of these:\n" &
      "- Fix the failing duration test\n" &
      "- Add a --json flag to the CLI\n" &
      "- Explain how this project is organized\n" &
      "- Refactor config loading into one place\n" &
      "Or press `ctrl+p` and pick **Run scenario**.")])

proc pick*(prompt: string): Scenario =
  ## The scenario whose keywords appear most often in the prompt.
  let words = prompt.toLowerAscii
  var best = -1
  var bestScore = 0
  for i, scenario in library:
    var score = 0
    for keyword in scenario.keywords:
      if keyword in words: inc score
    if score > bestScore:
      best = i
      bestScore = score
  if best < 0: fallback(prompt) else: library[best]
