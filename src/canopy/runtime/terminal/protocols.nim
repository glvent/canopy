## Terminal packet encoders. Field rules follow OpenTUI c958ac5, packages/native/src/
## session.zig and terminal.zig (MIT). All encoders validate before writing any bytes.
import std/[base64, options, os, strutils, unicode]
import ../../core/util/sha256

type
  Passthrough* {.pure.} = enum Direct, Tmux, Screen
  NotificationProtocol* {.pure.} = enum Disabled, Osc99, Osc777, Osc9
  PointerShape* {.pure.} = enum
    Default, Pointer, Text, Crosshair, Move, Wait, Help, Progress, Grab, Grabbing,
    NotAllowed = "not-allowed", EwResize = "ew-resize", NsResize = "ns-resize"
  ProgramState* {.pure.} = enum Idle, Working, Done, Blocked, Error, Clear
  ProgramKind* {.pure.} = enum Permission, Question, Auth
  ProgramStatus* = object
    state*: ProgramState
    id*, app*, title*, message*: string
    kind*: Option[ProgramKind]
    progress*: Option[int]
  ProgramResume* = object
    pid*: uint32
    time*: uint64 ## Unix seconds.
    argv*: seq[string]
    cwd*: string
    clear*: bool

const ST = "\e\\"

func passthrough*(data: string, transport: Passthrough): string =
  ## Wrap a complete packet for a multiplexer. Screen accepts 252 payload bytes per DCS.
  if data.len == 0: return
  case transport
  of Passthrough.Direct: result = data
  of Passthrough.Tmux: result = "\ePtmux;" & data.replace("\e", "\e\e") & ST
  of Passthrough.Screen:
    var i = 0
    while i < data.len:
      var stop = min(i+252, data.len)
      # Do not split UTF-8 or let the contained ST end the wrapper.
      while stop < data.len and (ord(data[stop]) and 0xc0) == 0x80: dec stop
      if stop == i: raise newException(ValueError, "invalid screen payload")
      let endAt = data.find(ST, i)
      if endAt >= i and endAt < stop: stop = endAt+1
      result.add "\eP" & data[i..<stop] & ST
      i = stop

proc detectPassthrough*(): Passthrough =
  if getEnv("TMUX").len > 0: Passthrough.Tmux
  elif getEnv("STY").len > 0: Passthrough.Screen
  else: Passthrough.Direct

func pointerSequence*(shape: PointerShape): string =
  "\e]22;" & ($shape).toLowerAscii & ST

func clean(text: string, field = false): string =
  if validateUtf8(text) != -1: raise newException(ValueError, "invalid UTF-8")
  for rune in text.runes:
    if int(rune) in 0..31 or int(rune) in 127..159 or (field and int(rune) == 59):
      result.add ' '
    else: result.add rune

func notificationSequence*(protocol: NotificationProtocol, body: string, title = "",
    id = 1'u64, transport = Passthrough.Direct): string =
  ## Encode one notification. OSC 99 associates title and body by id.
  let a = clean(title, protocol == NotificationProtocol.Osc777)
  let b = clean(body, protocol == NotificationProtocol.Osc777)
  case protocol
  of NotificationProtocol.Disabled: return
  of NotificationProtocol.Osc99:
    let head = "\e]99;i=canopy-" & $id & ":p="
    if a.len > 0: result.add passthrough(head & "title:e=1:d=0;" & encode(a) & ST, transport)
    result.add passthrough(head & "body:e=1:d=1;" & encode(b) & ST, transport)
  of NotificationProtocol.Osc777:
    result = passthrough("\e]777;notify;" & a & ";" & b & ST, transport)
  of NotificationProtocol.Osc9:
    var msg = if a.len > 0: a & ": " & b else: b
    if msg.len > 0 and msg[0] in Digits: msg.insert(" ")
    result = passthrough("\e]9;" & msg & ST, transport)

func require(ok: bool, field: string) =
  if not ok: raise newException(ValueError, "invalid program report " & field)

func nameValid(s: string): bool =
  s.len in 1..32 and s.allCharsInSet(IdentChars + {'.', '+', '-'})

func textValid(s: string, limit: int): bool = s.len <= limit and s == clean(s)

func programStatusSequence*(status: ProgramStatus): string =
  ## An OSC 7501 report goes directly to the current terminal.
  result = "\e]7501;state=" & ($status.state).toLowerAscii
  if status.id.len > 0:
    require(status.id.len <= 128 and status.id.count('/') < 8, "id")
    for segment in status.id.split('/'): require(segment.nameValid, "id segment")
    result.add ":id=" & status.id
  if status.kind.isSome:
    require(status.state == ProgramState.Blocked, "kind")
    result.add ":kind=" & ($status.kind.get).toLowerAscii
  if status.progress.isSome:
    require(status.state in {ProgramState.Working, ProgramState.Blocked} and
      status.progress.get in 0..100, "progress")
    result.add ":progress=" & $status.progress.get
  if status.state == ProgramState.Clear:
    require(status.app == "" and status.title == "" and status.message == "", "clear")
  if status.app != "":
    require(status.app.nameValid, "app")
    result.add ":app=" & status.app
  require(status.title.textValid(192) and status.message.textValid(2048), "text")
  if status.title != "": result.add ":title=" & encode(status.title)
  if status.message != "": result.add ":msg=" & encode(status.message)
  result.add ST

func programResumeSequence*(report: ProgramResume, token: string): string =
  ## OSC 7577 rev 0.6. The MAC covers the exact report body, colon and token.
  require(token.len > 0 and report.pid > 0 and report.time > 0, "identity")
  require(report.argv.len <= 64 and report.clear == (report.argv.len == 0), "argv")
  var body = "pid=" & $report.pid & ":time=" & $report.time
  if report.clear:
    require(report.cwd == "", "clear")
    body.add ":clear=1"
  else:
    let cmd = report.argv[0]
    require(cmd.len > 0 and cmd[0] != '-' and (cmd.isAbsolute or
      ('/' notin cmd and '\\' notin cmd and (cmd.len < 2 or cmd[1] != ':'))), "command")
    for i, value in report.argv:
      require(value.textValid(2048), "argument")
      body.add (if i == 0: ":argv=" else: ",") & encode(value)
    if report.cwd != "":
      require(report.cwd.textValid(2048) and report.cwd.isAbsolute, "cwd")
      body.add ":cwd=" & encode(report.cwd)
  result = "\e]7577;" & body & ":mac=" & sha256Hex(body & ":" & token) & ST
  require(result.len <= 2048, "length")

proc programResumeSequence*(report: ProgramResume): string =
  ## Read the token only when the application explicitly requests a resume report.
  programResumeSequence(report, getEnv("OSC7577_TOKEN"))
