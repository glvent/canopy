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

func write(path: string, content: string, ms = 600): Step =
  ## A risky Write step that creates a new file from its full text.
  var diff = @[DiffLine(sign: '@', text: "@@ new file @@")]
  for raw in content.dedent.strip(leading = false).splitLines:
    diff.add(DiffLine(sign: '+', number: diff.len, text: raw))
  Step(kind: StepKind.Tool, tool: ToolKind.Write, target: path, diff: diff, toolMs: ms,
    risky: true, summary: "new · " & $(diff.len - 1) & " lines")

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
      tool(ToolKind.Read, "tests/test_duration.nim", ms = 450, summary = "48 lines", output = [
        "38  test \"parses mixed units\":",
        "39    check parse(\"90s\") == 90",
        "40    check parse(\"5m\") == 300",
        "41    check parse(\"2h\") == 7200",
        "42    check parse(\"1h30m\") == 5400",
        "43    check parse(\"1m30s\") == 90"]),
      say("One test fails: `parse(\"1h30m\")` returns **3600** instead of **5400**, so the " &
        "minutes are lost. Single units pass, so the bug is in how units combine. Let me " &
        "read the parser."),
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
      write("tests/test_cli.nim", """
        import std/[json, osproc, unittest]

        suite "cli":
          test "--json prints one object per argument":
            let (output, code) = execCmdEx("nim r src/cli.nim --json 1h30m 90s")
            check code == 0
            let lines = output.strip.splitLines
            check lines.len == 2
            check parseJson(lines[0])["seconds"].getInt == 5400
            check parseJson(lines[1])["human"].getStr == "1m 30s"
      """),
      tool(ToolKind.Shell, "nim r src/cli.nim --json 1h30m 90s", ms = 2200, risky = true,
        summary = "exit 0", output = [
          "{\"input\":\"1h30m\",\"seconds\":5400,\"human\":\"1h 30m\"}",
          "{\"input\":\"90s\",\"seconds\":90,\"human\":\"1m 30s\"}"]),
      mark(3, PlanState.Done),
      say("Added `--json`. Each argument prints one object with the **input**, the " &
        "**seconds** and the **human** form, which makes the output easy to pipe into `jq`.\n" &
        "- `src/cli.nim`: new flag and output branch\n" &
        "- `README.md`: documented next to `--raw`\n" &
        "- `tests/test_cli.nim`: a new test that runs the CLI and parses its output")]),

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
      write("src/config.nim", """
        type Config* = object
          port*: int
          host*, dbPath*, timezone*: string

        proc loadConfig*(): Config =
          Config(port: getEnv("TIMER_PORT", "8080").parseInt,
            host: getEnv("TIMER_HOST", "127.0.0.1"),
            dbPath: getEnv("TIMER_DB", "timers.db"),
            timezone: getEnv("TIMER_TZ", "UTC"))
      """),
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
        "- `cli.nim` still reads `TIMER_TZ` directly; say the word and I'll move it too")]),

  Scenario(title: "Triage TODO comments", prompt: "Find every TODO in the codebase",
    keywords: @["todo", "find", "triage", "comments"],
    steps: @[
      plan("Search for TODO comments", "Group them by area"),
      mark(0, PlanState.Active),
      tool(ToolKind.Search, "TODO", ms = 900, summary = "20 matches", output = [
        "src/cli.nim:7        # TODO: read TIMER_TZ through loadConfig",
        "src/cli.nim:23       # TODO: exit with 2 on a parse error",
        "src/cli.nim:31       # TODO: --help should list --json",
        "src/duration.nim:12  # TODO: accept \"1.5h\"",
        "src/duration.nim:27  # TODO: reject an empty unit list",
        "src/duration.nim:30  # TODO: overflow check for huge hours",
        "src/format.nim:5     # TODO: localize unit names",
        "src/format.nim:18    # TODO: drop zero parts, so 1h 0m prints 1h",
        "src/format.nim:26    # TODO: pad seconds in compact mode",
        "src/server.nim:14    # TODO: graceful shutdown on SIGTERM",
        "src/server.nim:33    # TODO: request logging",
        "src/server.nim:47    # TODO: limit request body size",
        "src/router.nim:15    # TODO: return 405 for a wrong method",
        "src/router.nim:22    # TODO: validate :id before the store call",
        "src/router.nim:40    # TODO: pagination for GET /timers",
        "src/store.nim:11     # TODO: migrations",
        "src/store.nim:29     # TODO: wrap writes in a transaction",
        "src/store.nim:52     # TODO: close the database on exit",
        "tests/test_store.nim:8   # TODO: use a temporary database",
        "tests/test_router.nim:4  # TODO: cover the 404 path"]),
      mark(0, PlanState.Done), mark(1, PlanState.Active),
      think("Twenty comments across six modules and two tests. Most are small; the store " &
        "transaction and graceful shutdown are the ones that can lose data.", 1000),
      say("Found **20** TODO comments. By area:\n" &
        "- **Data safety**: wrap store writes in a transaction, close the database on exit, " &
        "shut the server down on `SIGTERM`\n" &
        "- **HTTP**: request logging, body size limit, 405 responses, `:id` validation, " &
        "pagination\n" &
        "- **Parsing and output**: fractional hours, overflow, empty units, zero parts\n" &
        "- **CLI and tests**: exit codes, `--help`, temporary test database, the 404 path\n" &
        "Expand the search above to see every match. I'd start with the store transaction."),
      mark(1, PlanState.Done)]),

  Scenario(title: "Speed up GET /timers", prompt: "Profile and speed up GET /timers",
    keywords: @["slow", "speed", "perf", "profile", "benchmark", "fast", "latency"],
    steps: @[
      plan("Measure the endpoint", "Find the hot path", "Fix it and measure again"),
      mark(0, PlanState.Active),
      think("Before changing anything I want a baseline, so I'll benchmark the endpoint " &
        "with a realistic number of timers in the store.", 1000),
      tool(ToolKind.Shell, "nimble bench -- GET /timers", ms = 2600, risky = true,
        summary = "p99 412.8ms", output = [
          "Seeding 200 timers · 32 connections · 10s",
          "",
          "  Latency    p50 187.4ms   p90 341.2ms   p99 412.8ms",
          "  Requests   168 total · 16.8 req/s",
          "  Queries    33,936 total · 202 per request"]),
      mark(0, PlanState.Done), mark(1, PlanState.Active),
      think("202 queries per request with 200 timers in the store: one to list the ids, " &
        "one per timer, and one more somewhere. That is an N+1 pattern in the handler.", 1500),
      tool(ToolKind.Read, "src/router.nim", summary = "64 lines", output = [
        "40  proc listTimers(req: Request, db: Store): Response =",
        "41    var items: seq[JsonNode]",
        "42    for id in db.timerIds():",
        "43      let timer = db.getTimer(id)",
        "44      items.add(%*{\"id\": id, \"label\": timer.label, \"remaining\": format(timer.left)})",
        "45    json(items)"]),
      say("Found it. `listTimers` loads the ids, then calls `getTimer` **once per id**, so the " &
        "query count grows with the store. One query can return every row."),
      mark(1, PlanState.Done), mark(2, PlanState.Active),
      edit("src/store.nim", 34, """
         proc timerIds*(db: Store): seq[int] =
           for row in db.fastRows(sql"SELECT id FROM timers"):
             result.add(row[0].parseInt)
        +
        +proc allTimers*(db: Store): seq[Timer] =
        +  ## Every timer in one query, ordered by id.
        +  for row in db.fastRows(sql"SELECT id, label, ends_at FROM timers ORDER BY id"):
        +    result.add(toTimer(row))
      """),
      edit("src/router.nim", 40, """
         proc listTimers(req: Request, db: Store): Response =
           var items: seq[JsonNode]
        -  for id in db.timerIds():
        -    let timer = db.getTimer(id)
        -    items.add(%*{"id": id, "label": timer.label, "remaining": format(timer.left)})
        +  for timer in db.allTimers():
        +    items.add(%*{"id": timer.id, "label": timer.label, "remaining": format(timer.left)})
           json(items)
      """, ms = 400),
      tool(ToolKind.Shell, "nimble bench -- GET /timers", ms = 2400, risky = true,
        summary = "p99 15.2ms", output = [
          "Seeding 200 timers · 32 connections · 10s",
          "",
          "  Latency    p50 9.1ms     p90 12.6ms    p99 15.2ms",
          "  Requests   3,412 total · 341.2 req/s",
          "  Queries    3,412 total · 1 per request"]),
      mark(2, PlanState.Done),
      say("`GET /timers` is about **20 times faster** with 200 timers, and it now makes one " &
        "query however many timers there are.\n" &
        "- p50 latency: 187.4ms before, **9.1ms** after\n" &
        "- p99 latency: 412.8ms before, **15.2ms** after\n" &
        "- Throughput: 16.8 req/s before, **341.2 req/s** after\n" &
        "`getTimer` still serves `GET /timers/:id`, so I left it in place.")]),

  Scenario(title: "Debug the Windows CI", prompt: "Why is CI failing on Windows?",
    keywords: @["windows", "pipeline", "workflow", "actions", "github"],
    steps: @[
      plan("Read the failing job", "Find the cause", "Fix and verify"),
      mark(0, PlanState.Active),
      tool(ToolKind.Shell, "gh run view 4182 --log-failed", ms = 1500, failed = true,
        summary = "windows-latest failed", output = [
          "test (windows-latest)  Run nimble test",
          "  [Suite] store",
          "    [FAILED] saves and loads a timer",
          "      tests/test_store.nim(9, 14): unable to open database file",
          "      path: /tmp/timers.db [DbError]",
          "  12 passed · 1 failed",
          "##[error]Process completed with exit code 1."]),
      mark(0, PlanState.Done), mark(1, PlanState.Active),
      think("Only the Windows job fails, and only in the store suite. The path in the error " &
        "is /tmp/timers.db, which exists on Linux and macOS runners but not on Windows.", 1300),
      tool(ToolKind.Search, "/tmp/", ms = 500, summary = "1 match",
        output = ["tests/test_store.nim:8  let db = openStore(\"/tmp/timers.db\")"]),
      tool(ToolKind.Read, "tests/test_store.nim", ms = 450, summary = "31 lines", output = [
        " 1  import std/unittest",
        " 2  import ../src/store",
        " 3",
        " 4  # TODO: use a temporary database",
        " 5",
        " 6  suite \"store\":",
        " 7    setup:",
        " 8      let db = openStore(\"/tmp/timers.db\")",
        " 9    test \"saves and loads a timer\":"]),
      mark(1, PlanState.Done), mark(2, PlanState.Active),
      say("The test hard-codes a **Unix path**. `getTempDir()` returns the right directory on " &
        "every platform, so I'll build the path from it."),
      edit("tests/test_store.nim", 1, """
        -import std/unittest
        +import std/[os, unittest]
         import ../src/store
         
        -# TODO: use a temporary database
        -
         suite "store":
           setup:
        -    let db = openStore("/tmp/timers.db")
        +    let db = openStore(getTempDir() / "timers.db")
      """),
      tool(ToolKind.Shell, "nimble test", ms = 1700, risky = true, summary = "13 passed",
        output = ["[Suite] duration parsing", "  [OK] 4 tests", "[Suite] store",
          "  [OK] saves and loads a timer", "  [OK] 4 more tests", "[Suite] router",
          "  [OK] 4 tests", "", "13 passed · 1.07s"]),
      mark(2, PlanState.Done),
      say("CI failed on Windows because `tests/test_store.nim` opened **/tmp/timers.db**, a " &
        "path that only exists on Unix runners.\n" &
        "- The test now uses `getTempDir() / \"timers.db\"`, which works on every OS\n" &
        "- The suite passes locally; push to confirm on `windows-latest`")]),

  Scenario(title: "Rate-limit the API", prompt: "Add rate limiting to the API",
    keywords: @["rate", "limit", "throttle", "abuse", "429"],
    steps: @[
      plan("Write a token bucket limiter", "Wire it into the server", "Test it"),
      mark(0, PlanState.Active),
      think("A token bucket per client address is simple and allows short bursts. It needs " &
        "no new dependencies: a table of buckets and the current time.", 1300),
      tool(ToolKind.Read, "src/server.nim", ms = 450, summary = "88 lines", output = [
        " 1  import std/asynchttpserver",
        " 2  import router, store",
        " 3",
        "12  proc serve*(port: Port, db: Store) {.async.} =",
        "13    let routes = initRouter(db)",
        "14    await newAsyncHttpServer().serve(port, routes.dispatch)"]),
      write("src/ratelimit.nim", """
        import std/[tables, times]

        type
          Bucket = object
            tokens, updated: float
          RateLimiter* = object
            rate, burst: float
            buckets: Table[string, Bucket]

        proc initRateLimiter*(perSecond, burst: float): RateLimiter =
          RateLimiter(rate: perSecond, burst: burst)

        proc allow*(limiter: var RateLimiter, client: string): bool =
          ## Takes one token from the client's bucket; false when it is empty.
          let now = epochTime()
          var bucket = limiter.buckets.getOrDefault(client, Bucket(tokens: limiter.burst, updated: now))
          bucket.tokens = min(limiter.burst, bucket.tokens + (now - bucket.updated) * limiter.rate)
          bucket.updated = now
          result = bucket.tokens >= 1
          if result: bucket.tokens -= 1
          limiter.buckets[client] = bucket
      """),
      mark(0, PlanState.Done), mark(1, PlanState.Active),
      edit("src/server.nim", 12, """
         proc serve*(port: Port, db: Store) {.async.} =
           let routes = initRouter(db)
        -  await newAsyncHttpServer().serve(port, routes.dispatch)
        +  var limiter = initRateLimiter(perSecond = 10, burst = 20)
        +  proc handle(req: Request) {.async.} =
        +    if limiter.allow(req.hostname): await routes.dispatch(req)
        +    else: await req.respond(Http429, "Too many requests",
        +      newHttpHeaders({"Retry-After": "1"}))
        +  await newAsyncHttpServer().serve(port, handle)
      """),
      mark(1, PlanState.Done), mark(2, PlanState.Active),
      write("tests/test_ratelimit.nim", """
        import std/unittest
        import ../src/ratelimit

        suite "rate limiter":
          test "allows a burst, then refuses":
            var limiter = initRateLimiter(perSecond = 1, burst = 3)
            for _ in 1..3: check limiter.allow("10.0.0.1")
            check not limiter.allow("10.0.0.1")

          test "keeps clients apart":
            var limiter = initRateLimiter(perSecond = 1, burst = 1)
            check limiter.allow("10.0.0.1")
            check limiter.allow("10.0.0.2")
      """, ms = 450),
      tool(ToolKind.Shell, "nimble test", ms = 1800, risky = true, summary = "15 passed",
        output = ["[Suite] duration parsing", "  [OK] 4 tests", "[Suite] store",
          "  [OK] 5 tests", "[Suite] router", "  [OK] 4 tests", "[Suite] rate limiter",
          "  [OK] allows a burst, then refuses", "  [OK] keeps clients apart", "",
          "15 passed · 1.18s"]),
      mark(2, PlanState.Done),
      say("Added a **token bucket** limiter: each client gets 10 requests a second with bursts " &
        "up to 20. Past the limit the server answers **429** with `Retry-After: 1`.\n" &
        "- `src/ratelimit.nim`: the limiter, no new dependencies\n" &
        "- `src/server.nim`: checks every request before the router\n" &
        "- `tests/test_ratelimit.nim`: 2 new tests; 15 pass in total\n" &
        "Buckets live in memory, so each server process counts on its own.")]),

  Scenario(title: "Draft release notes", prompt: "Summarize what changed since v1.2",
    keywords: @["summarize", "changelog", "release", "notes", "since", "changed"],
    steps: @[
      plan("Collect the commits", "Group the changes", "Update CHANGELOG.md"),
      mark(0, PlanState.Active),
      tool(ToolKind.Shell, "git log --oneline v1.2.0..HEAD", ms = 600, summary = "9 commits",
        output = [
          "a41c9e2 Return 429 when a client exceeds the rate limit",
          "7d03b18 Load every timer in one query for GET /timers",
          "c2e5f71 Use the platform temp directory in store tests",
          "9b8a0d4 Add --json output to the CLI",
          "5f17e63 Parse mixed units such as 1h30m",
          "e0d92ac Move environment reads into loadConfig",
          "38ab6f1 Drop zero parts when formatting durations",
          "1c4d7b9 Require Nim 2.2",
          "f6e2a05 Fix a typo in the README"]),
      tool(ToolKind.Shell, "git diff --stat v1.2.0..HEAD", ms = 500, summary = "11 files",
        output = [
          " README.md                |  3 +-",
          " src/cli.nim              | 16 ++++++----",
          " src/config.nim           | 14 ++++++++",
          " src/duration.nim         |  4 +-",
          " src/format.nim           |  9 +++--",
          " src/ratelimit.nim        | 22 +++++++++++",
          " src/router.nim           |  5 +--",
          " src/server.nim           | 13 ++++---",
          " src/store.nim            | 11 ++++--",
          " tests/test_ratelimit.nim | 13 +++++++",
          " tests/test_store.nim     |  6 +--",
          " 11 files changed, 98 insertions(+), 18 deletions(-)"]),
      mark(0, PlanState.Done), mark(1, PlanState.Active),
      think("Nine commits. Two add features, two fix bugs, two change behavior or speed, and " &
        "three are housekeeping that readers of a changelog don't need.", 1200),
      mark(1, PlanState.Done), mark(2, PlanState.Active),
      edit("CHANGELOG.md", 1, """
         # Changelog
         
        +## 1.3.0
        +
        +### Added
        +- `--json` prints one JSON object per argument
        +- Rate limiting: 10 requests a second per client, then 429
        +
        +### Fixed
        +- Mixed units such as `1h30m` parse to the full duration
        +- Store tests pass on Windows
        +
        +### Changed
        +- `GET /timers` makes one query, about 20 times faster
        +- Configuration loads in one place, `loadConfig`
        +- Durations drop zero parts: `1h 0m` prints as `1h`
        +
         ## 1.2.0
      """, ms = 450),
      mark(2, PlanState.Done),
      say("Drafted **1.3.0** in `CHANGELOG.md` from the 9 commits since `v1.2.0`: two " &
        "additions, two fixes and three changes. I left out the typo fix and the Nim version " &
        "bump.\n" &
        "- Review the wording, then tag with `git tag v1.3.0`")])]

proc fallback*(prompt: string): Scenario =
  ## The reply when no scenario matches: honest about being a scripted demo.
  Scenario(title: "Scripted demo", prompt: prompt, steps: @[
    think("This prompt doesn't match any of the scripted runs, so the demo can't act on it.",
      900),
    say(block:
      var text = "This harness replays **scripted** runs, so I can't really work on “" &
        prompt & "”. Try one of these:"
      for scenario in library: text.add("\n- " & scenario.prompt)
      text & "\nOr press `ctrl+p` and pick one of the **Run:** commands.")])

proc pick*(prompt: string): Scenario =
  ## The scenario whose suggested prompt this is, or else the one whose keywords appear most
  ## often in the prompt.
  let words = prompt.strip.toLowerAscii
  for scenario in library:
    if scenario.prompt.toLowerAscii == words: return scenario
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
