## The agent session: a time-driven state machine that plays a scripted scenario into transcript
## entries. `update` advances it to the current time and says when it next needs to run, so the
## event loop sleeps between steps instead of polling.
import std/[monotimes, options, strutils, times]

import scenarios, style
export scenarios

const
  contextLimit* = 200_000
  baseContext = 14_200 ## System prompt and tool definitions, counted before the first message.
  streamRate = 180.0 ## Characters per second while the reply streams.
  thoughtRate = 140.0
  stepGapMs = 260 ## Pause between steps, so a run reads as work rather than a dump.
  sampleMs = 400 ## Width of one bar in the token-rate sparkline.
  models* = [("canopy-large", 15.0), ("canopy-swift", 3.0), ("canopy-mini", 0.8)]
    ## Made-up model names with a price per million output tokens.

type
  EntryKind* {.pure.} = enum User, Thinking, Assistant, Tool, Notice, Summary
  ToolStatus* {.pure.} = enum Pending, Awaiting, Running, Done, Failed, Denied, Interrupted
  Phase* {.pure.} = enum Idle, Thinking, Streaming, Running, Awaiting
  Entry* = object
    kind*: EntryKind
    text*: string ## User prompt, thought, reply, notice or summary text.
    shown*: int ## Bytes of `text` revealed so far.
    started*, finished*: MonoTime
    done*: bool
    expanded*: bool
    step*: Step ## The scripted tool call, for Tool entries.
    status*: ToolStatus
  FileChange* = object
    path*: string
    added*, removed*: int
  Session* = object
    entries*: seq[Entry]
    title*: string
    scenario: Scenario
    stepIndex: int
    phase*: Phase
    phaseStart: MonoTime
    running*: bool
    plan*: seq[tuple[text: string, state: PlanState]]
    autoApprove*: bool
    model*: int
    files*: seq[FileChange]
    tokensIn*, tokensOut*: int
    tokenSamples*: seq[int] ## Output tokens per sample window, newest last.
    sampleStart: MonoTime
    sampleTokens: float
    pendingTokens: float
    started*: MonoTime ## Start of the session, for the header clock.
    runStarted: MonoTime
    runTools: int
    runTokens: int
    toolsRun*: int
    revision*: int ## Bumps on every visible change, so views know when to rebuild.

func contextUsed*(s: Session): int = baseContext + s.tokensIn + s.tokensOut
func cost*(s: Session): float =
  float(s.tokensOut) * models[s.model][1] / 1e6 + float(s.tokensIn) * models[s.model][1] / 5e6

proc initSession*(now: MonoTime): Session =
  Session(title: "New session", started: now, sampleStart: now,
    tokenSamples: newSeq[int](32))

func lastEntry(s: var Session): var Entry = s.entries[^1]

proc touch(s: var Session) = inc s.revision

proc addEntry(s: var Session, kind: EntryKind, now: MonoTime, text = "") =
  s.entries.add(Entry(kind: kind, text: text, started: now, finished: now))
  s.touch()

proc countTokens(s: var Session, output: float, input = 0) =
  s.pendingTokens += output
  let whole = int(s.pendingTokens)
  s.pendingTokens -= float(whole)
  s.tokensOut += whole
  s.runTokens += whole + input
  s.sampleTokens += float(whole)
  s.tokensIn += input

proc sample(s: var Session, now: MonoTime) =
  ## Rolls the sparkline forward one bar per elapsed sample window.
  while (now - s.sampleStart).inMilliseconds >= sampleMs:
    s.tokenSamples.delete(0)
    s.tokenSamples.add(int(s.sampleTokens))
    s.sampleTokens = 0
    s.sampleStart = s.sampleStart + initDuration(milliseconds = sampleMs)

func utf8Boundary(text: string, index: int): int =
  ## Moves `index` forward to the start of a UTF-8 sequence, so a reveal never splits one.
  result = min(index, text.len)
  while result < text.len and (ord(text[result]) and 0xC0) == 0x80: inc result

proc beginPhase(s: var Session, phase: Phase, now: MonoTime) =
  s.phase = phase
  s.phaseStart = now
  s.touch()

proc finishRun(s: var Session, now: MonoTime) =
  s.running = false
  s.phase = Phase.Idle
  let elapsed = now - s.runStarted
  var parts = @["Worked for " & formatDuration(elapsed)]
  if s.runTools > 0: parts.add($s.runTools & (if s.runTools == 1: " tool" else: " tools"))
  parts.add((if s.runTokens < 1000: $s.runTokens
    else: formatFloat(s.runTokens / 1000, ffDecimal, 1) & "k") & " tokens")
  s.addEntry(EntryKind.Summary, now, parts.join(" · "))

proc recordFile(s: var Session, step: Step) =
  var added, removed: int
  for line in step.diff:
    if line.sign == '+': inc added
    elif line.sign == '-': inc removed
  for file in s.files.mitems:
    if file.path == step.target:
      file.added += added
      file.removed += removed
      return
  s.files.add(FileChange(path: step.target, added: added, removed: removed))

proc startStep(s: var Session, now: MonoTime) =
  ## Begins the current step, or ends the run when none are left.
  if s.stepIndex >= s.scenario.steps.len:
    s.finishRun(now)
    return
  let step = s.scenario.steps[s.stepIndex]
  case step.kind
  of StepKind.Plan:
    s.plan.setLen(0)
    for item in step.items: s.plan.add((item, PlanState.Todo))
    inc s.stepIndex
    s.touch()
    s.startStep(now)
  of StepKind.Mark:
    if step.index < s.plan.len: s.plan[step.index].state = step.state
    inc s.stepIndex
    s.touch()
    s.startStep(now)
  of StepKind.Think:
    s.addEntry(EntryKind.Thinking, now, step.thought)
    s.beginPhase(Phase.Thinking, now)
  of StepKind.Say:
    s.addEntry(EntryKind.Assistant, now, step.text)
    s.beginPhase(Phase.Streaming, now)
  of StepKind.Tool:
    s.entries.add(Entry(kind: EntryKind.Tool, step: step, started: now, finished: now,
      status: ToolStatus.Pending,
      expanded: step.tool in {ToolKind.Edit, ToolKind.Write} or step.failed))
    if step.risky and not s.autoApprove:
      s.lastEntry.status = ToolStatus.Awaiting
      s.beginPhase(Phase.Awaiting, now)
    else:
      s.lastEntry.status = ToolStatus.Running
      s.beginPhase(Phase.Running, now)

proc nextStep(s: var Session, now: MonoTime) =
  inc s.stepIndex
  s.phase = Phase.Idle
  s.phaseStart = now
  s.touch()

proc submit*(s: var Session, prompt: string, now: MonoTime, scenario = none(Scenario)) =
  ## Starts a run for `prompt`, using `scenario` or the one its words match best.
  let picked = if scenario.isSome: scenario.get else: pick(prompt)
  s.scenario = picked
  if s.title == "New session": s.title = picked.title
  s.stepIndex = 0
  s.running = true
  s.runStarted = now
  s.runTools = 0
  s.runTokens = 0
  s.addEntry(EntryKind.User, now, prompt)
  s.countTokens(0, prompt.len div 4 + 8)
  s.phase = Phase.Idle
  s.phaseStart = now

proc stop*(s: var Session, now: MonoTime) =
  ## Esc: cuts the run short where it is and says so in the transcript.
  if not s.running: return
  if s.entries.len > 0:
    let entry = addr s.lastEntry
    if not entry.done:
      entry.done = true
      entry.finished = now
      case entry.kind
      of EntryKind.Tool:
        if entry.status in {ToolStatus.Running, ToolStatus.Awaiting, ToolStatus.Pending}:
          entry.status = ToolStatus.Interrupted
      of EntryKind.Assistant, EntryKind.Thinking:
        entry.text = entry.text[0..<entry.shown] & (if entry.shown > 0: "…" else: "")
        entry.shown = entry.text.len
      else: discard
  for item in s.plan.mitems:
    if item.state == PlanState.Active: item.state = PlanState.Todo
  s.running = false
  s.phase = Phase.Idle
  s.addEntry(EntryKind.Notice, now, "Interrupted. What should I do instead?")

proc approve*(s: var Session, now: MonoTime, always = false) =
  if s.phase != Phase.Awaiting: return
  if always: s.autoApprove = true
  s.lastEntry.status = ToolStatus.Running
  s.lastEntry.started = now
  s.beginPhase(Phase.Running, now)

proc deny*(s: var Session, now: MonoTime) =
  ## The tool never runs; the agent acknowledges and hands control back.
  if s.phase != Phase.Awaiting: return
  let target = s.lastEntry.step.target
  s.lastEntry.status = ToolStatus.Denied
  s.lastEntry.done = true
  s.lastEntry.finished = now
  for item in s.plan.mitems:
    if item.state == PlanState.Active: item.state = PlanState.Todo
  let verb = if s.lastEntry.step.tool == ToolKind.Shell: "run" else: "touch"
  s.addEntry(EntryKind.Assistant, now, "Understood, I won't " & verb & " `" & target &
    "`. Tell me how you'd like to proceed, or suggest a different approach.")
  s.stepIndex = s.scenario.steps.len
  s.beginPhase(Phase.Streaming, now)

proc awaiting*(s: Session): Option[Step] =
  ## The tool call waiting for permission, if any.
  if s.phase == Phase.Awaiting and s.entries.len > 0: some(s.entries[^1].step)
  else: none(Step)

proc update*(s: var Session, now: MonoTime): int =
  ## Advances the run to `now`. Returns milliseconds until the next change, or -1 when idle.
  s.sample(now)
  if not s.running:
    return -1
  let elapsed = int((now - s.phaseStart).inMilliseconds)
  case s.phase
  of Phase.Idle:
    if elapsed < stepGapMs and s.entries.len > 0 and s.entries[^1].kind != EntryKind.User:
      return stepGapMs - elapsed
    s.startStep(now)
    return 0
  of Phase.Awaiting:
    return -1
  of Phase.Thinking, Phase.Streaming:
    let entry = addr s.lastEntry
    let rate = if s.phase == Phase.Thinking: thoughtRate else: streamRate
    let target = utf8Boundary(entry.text, int(float(elapsed) * rate / 1000))
    if target > entry.shown:
      s.countTokens(float(target - entry.shown) / 4)
      entry.shown = target
      s.touch()
    var minimum = 0
    if s.phase == Phase.Thinking and s.stepIndex < s.scenario.steps.len and
        s.scenario.steps[s.stepIndex].kind == StepKind.Think:
      minimum = s.scenario.steps[s.stepIndex].thinkMs
    if entry.shown >= entry.text.len and elapsed >= minimum:
      entry.done = true
      entry.finished = now
      s.nextStep(now)
    return 16
  of Phase.Running:
    let entry = addr s.lastEntry
    if elapsed >= entry.step.toolMs:
      entry.status = if entry.step.failed: ToolStatus.Failed else: ToolStatus.Done
      entry.done = true
      entry.finished = now
      inc s.toolsRun
      inc s.runTools
      # Tool results land in the context window: file reads cost far more than a status line.
      var input = case entry.step.tool
        of ToolKind.Read: 2400
        of ToolKind.Search: 600
        of ToolKind.List: 300
        of ToolKind.Shell: 900
        of ToolKind.Edit, ToolKind.Write: 700
      for line in entry.step.output: input += line.len div 4 + 1
      for line in entry.step.diff: input += line.text.len div 4 + 1
      s.countTokens(0, input + 40)
      if entry.step.diff.len > 0: s.recordFile(entry.step)
      s.nextStep(now)
      return stepGapMs
    return min(entry.step.toolMs - elapsed, 80)

proc clear*(s: var Session, now: MonoTime) =
  ## New session: keeps the model and the auto-approve choice.
  let model = s.model
  let autoApprove = s.autoApprove
  s = initSession(now)
  s.model = model
  s.autoApprove = autoApprove
  s.touch()

proc setExpanded*(s: var Session, expanded: bool) =
  for entry in s.entries.mitems:
    if entry.kind in {EntryKind.Tool, EntryKind.Thinking}: entry.expanded = expanded
  s.touch()
