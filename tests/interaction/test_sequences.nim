import std/[unittest, monotimes, times, options]
import canopy/ui/controls/index
import canopy/ui/timers

suite "layered key sequences":
  setup:
    var layer = initKeyLayer()
    var state: KeySequenceState
    var timers: Timers
    let now = getMonoTime()
    let go = actionId("go")
    let save = actionId("save")
    template press(s: string): untyped =
      state.resolve([layer], ["app"], keyEvent(KeyCode.Character, s), timers, now)

  test "prefix hints, backspace, mismatch and escape":
    layer.bindKey("app", "g g x", go)
    check press("g").pending
    check state.pendingHints == @["G  go"]
    check press("g").pending
    check state.resolve([layer], ["app"], keyEvent(KeyCode.Backspace), timers, now).pending
    check press("g").pending
    check press("x").action == some(go)
    check press("g").pending
    check press("z").consumed
    check not state.pending and timers.len == 0
    check press("g").pending
    check state.resolve([layer], ["app"], keyEvent(KeyCode.Escape), timers, now).consumed
    check not state.pending

  test "leader and count":
    layer.bindKey("app", "<leader> f", go)
    layer.bindKey("app", "{count}j", save)
    check press(" ").pending
    check timers.nextDue == some(now + initDuration(milliseconds = 1500))
    check press("f").action == some(go)
    check press("1").pending
    check press("2").pending
    let answer = press("j")
    check answer.action == some(save) and answer.count == 12
    check parseChord("mod+x") == parseChord(when defined(macosx): "cmd+x" else: "ctrl+x")

  test "prefix conflicts and timer disambiguation":
    layer.bindKey("app", "g", go)
    expect KeymapConflictError: layer.bindKey("app", "g g", save)
    layer.timeoutMs = 300
    layer.bindKey("app", "g g", save)
    check press("g").pending
    check timers.takeDue(now + initDuration(milliseconds = 299)).isNone
    let due = timers.takeDue(now + initDuration(milliseconds = 300)).get
    check state.expire(timers, [due.id]).action == some(go)
    check press("g").pending
    check press("g").action == some(save)
    check timers.len == 0

  test "newest first, higher priority and handler pass-through":
    layer.bindKey("app", "g", go)
    var other = initKeyLayer()
    other.bindKey("app", "g", save)
    template send(): untyped =
      state.resolve([layer, other], ["app"], keyEvent(KeyCode.Character, "g"), timers, now)
    check send().action == some(save)
    layer.priority = 1
    check send().action == some(go)
    layer.handler = proc(a: ActionId, n: int): bool = false
    check send().action == some(save)
    check conflicts([layer, other]).len == 1

  test "routing through an enclosing focus scope":
    var fm = initFocusManager()
    fm.beginFrame()
    fm.beginScope(controlId("parent"))
    fm.register(controlId("child"), initRect(0,0,4,1))
    fm.endScope()
    fm.endFrame()
    fm.focus(controlId("child"))
    layer = initKeyLayer(target = controlId("parent"), within = true)
    layer.bindKey("app", "g", go)
    check state.resolve([layer], ["app"], keyEvent(KeyCode.Character, "g"),
      timers, now, fm).action == some(go)
    check press("g").action.isNone

  test "colon command aliases, completion and arity":
    var line = initExLine(controlId("cmd"), [
      ExCommand(name: "write", aliases: @["w"], action: save, nargs: "1"),
      ExCommand(name: "go", action: go, nargs: "0")])
    line.input.setText(":wr")
    check line.complete()
    check line.input.text == ":write "
    check line.execute.error == "invalid-args"
    line.input.setText(":w file")
    check line.execute.action == some(save)
    check line.execute.args == @["file"]
