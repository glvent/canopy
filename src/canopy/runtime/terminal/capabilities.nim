## What the terminal supports (Canopy extension). Import
## `canopy/runtime/terminal/capabilities` explicitly.
##
## `fromEnvironment` reads environment variables only. `queryCapabilities` asks the terminal and
## is the only call here that does terminal I/O; nothing queries by default.
import std/[options, os, monotimes, times, strutils]

import ../../core/styling/[style, colordepth]
import ../backends/ansi
import ./[input, protocols]
export colordepth, protocols

type
  WidthMethod* {.pure.} = enum
    Unicode = "unicode", Wcwidth = "wcwidth", UnicodeWide = "unicode_wide", NoZwj = "no_zwj"
  CapabilityQuery* {.pure.} = enum
    ## What `queryCapabilities` asks for. Each adds one query; DA1 is always sent last.
    SynchronizedOutput ## DECRQM for mode 2026.
    KittyKeyboard      ## `CSI ? u`: the Kitty keyboard protocol's current flags.
    KittyGraphics      ## A Kitty graphics query action, which draws nothing.
    Version            ## XTVERSION: the terminal's name and version.
    Background         ## OSC 11: the default background color.
    Modes              ## Focus, pixel mouse, paste, Unicode and theme reports.
    Termcap            ## XTGETTCAP Ms, RGB and Tc.
    Cursor             ## Cursor position report.
    SixelGeometry      ## Sixel graphics dimensions.
    Notifications      ## OSC 99 and iTerm2 capabilities.
    ProgramStatus      ## OSC 7501 support.
  TerminalCapabilities* = object
    focusTracking*, sgrPixels*, bracketedPaste*, unicodeMode*, themeUpdates*: bool
    osc52*, trueColor*, sixel*, programStatus*: bool
    cursor*: Option[Position] ## Zero-based position.
    sixelSize*: Option[Size]
    notification*: NotificationProtocol
    notificationRank: int
    zellij, graphicsDisabled, kittyProbed, sixelProbed, rgbProbed, noLinks: bool
    widthOverride: Option[WidthMethod]
    widthMode: Option[int]
    envName, envVersion: string
    explicitDisabled: bool
    probePending, firstProbe: int
    explicitWidth*, scaledText*: bool
    terminalName*, terminalVersion*, multiplexer*: string
    hyperlinks*, explicitCursorPositioning*, osc52Confirmed*: bool
    complete*: bool
      ## The terminal answered DA1, which every terminal answers after the queries before it, so
      ## an unanswered query means the feature is missing. False when the wait timed out or the
      ## value only comes from the environment.
    colorDepth*: ColorDepth
    synchronizedOutput*: bool
    kittyKeyboard*: Option[int]
      ## The protocol's active flags; some(0) when supported but off, none when unsupported.
    kittyGraphics*: bool
    version*: string ## XTVERSION's text, such as "kitty(0.35.2)"; empty when unknown.
    background*: Option[Color] ## The default background as RGB.

const AllCapabilityQueries* = {CapabilityQuery.low..CapabilityQuery.high}

func byTerminal(value: string): NotificationProtocol =
  let s = value.toLowerAscii
  for term in ["kitty", "foot"]:
    if term in s: return NotificationProtocol.Osc99
  for term in ["wezterm", "ghostty", "vte", "warp", "hterm", "terminology"]:
    if term in s: return NotificationProtocol.Osc777
  if "iterm" in s or "apple_terminal" in s or "apple terminal" in s: return NotificationProtocol.Osc9

proc choose(caps: var TerminalCapabilities, protocol: NotificationProtocol, rank: int) =
  if caps.zellij and rank < 3: return
  if rank >= caps.notificationRank:
    caps.notification = protocol
    caps.notificationRank = rank

proc fromEnvironment*(lookup: proc(name: string): string): TerminalCapabilities =
  ## Environment hints have lower priority than probes, except an explicit protocol override.
  result.colorDepth = detectColorDepth(lookup)
  result.zellij = lookup("ZELLIJ") != "" or lookup("ZELLIJ_PANE_ID") != ""
  if lookup("CANOPY_FORCE_NOZWJ") != "": result.widthOverride = some(WidthMethod.NoZwj)
  elif lookup("CANOPY_FORCE_UNICODE") != "": result.widthOverride = some(WidthMethod.Unicode)
  elif lookup("CANOPY_FORCE_WCWIDTH") != "": result.widthOverride = some(WidthMethod.Wcwidth)
  let explicit = lookup("CANOPY_FORCE_EXPLICIT_WIDTH").toLowerAscii
  result.explicitDisabled = explicit in ["0","false","off"]
  result.explicitWidth = explicit in ["1","true","on"]
  if lookup("SSH_CONNECTION") == "" and lookup("SSH_TTY") == "":
    result.envName = lookup("TERM_PROGRAM").toLowerAscii
    result.envVersion = lookup("TERM_PROGRAM_VERSION")
    if lookup("TERM") == "xterm-kitty": result.envName = "kitty"
  result.graphicsDisabled = lookup("CANOPY_GRAPHICS") == "0"
  result.noLinks = lookup("FORCE_HYPERLINK") == "0"
  if result.zellij:
    result.multiplexer = "zellij"
    result.terminalName = "Zellij"
  elif lookup("STY") != "": result.multiplexer = "screen"
  elif lookup("TMUX") != "": result.multiplexer = "tmux"
  elif lookup("TERM").startsWith("screen"): result.multiplexer = "screen"
  case lookup("CANOPY_NOTIFICATION_PROTOCOL").toLowerAscii
  of "osc99", "99": result.choose(NotificationProtocol.Osc99, 4)
  of "osc777", "777": result.choose(NotificationProtocol.Osc777, 4)
  of "osc9", "9": result.choose(NotificationProtocol.Osc9, 4)
  of "off", "none", "0": result.choose(NotificationProtocol.Disabled, 4)
  else:
    if result.zellij: return
    result.notification = byTerminal(lookup("TERM_PROGRAM") & " " & lookup("TERM"))
    if result.notification == NotificationProtocol.Disabled and lookup("VTE_VERSION") != "":
      result.notification = NotificationProtocol.Osc777

proc fromEnvironment*(): TerminalCapabilities =
  fromEnvironment(proc(name: string): string = getEnv(name))

func querySequence*(queries: set[CapabilityQuery]): string =
  ## The bytes `queryCapabilities` writes: the chosen queries, then DA1.
  if CapabilityQuery.SynchronizedOutput in queries: result.add "\e[?2026$p"
  if CapabilityQuery.KittyKeyboard in queries: result.add "\e[?u"
  if CapabilityQuery.KittyGraphics in queries:
    result.add "\e_Gi=31,s=1,v=1,a=q,t=d,f=24;AAAA\e\\"
  if CapabilityQuery.Version in queries: result.add "\e[>0q"
  if CapabilityQuery.Background in queries: result.add "\e]11;?\e\\"
  if CapabilityQuery.Modes in queries:
    for mode in [1004, 1016, 2004, 2027, 2031]: result.add "\e[?" & $mode & "$p"
  if CapabilityQuery.Termcap in queries:
    for code in ["4d73", "524742", "5463"]: result.add "\eP+q" & code & "\e\\"
  if CapabilityQuery.Cursor in queries: result.add "\e[6n"
  if CapabilityQuery.SixelGeometry in queries: result.add "\e[?2;1;0S"
  if CapabilityQuery.Notifications in queries:
    result.add "\e]99;i=canopy-notifications:p=?;\e\\\e]1337;Capabilities\e\\"
  if CapabilityQuery.ProgramStatus in queries: result.add "\e]7501;?\e\\"
  result.add "\e[c"

# The body of a string reply: between its introducer and its ST or BEL terminator.
func stringBody(reply: string): string =
  result = reply[2..^1]
  if result.endsWith("\e\\"): result.setLen(result.len - 2)
  elif result.endsWith("\a"): result.setLen(result.len - 1)

# One `rgb:` component of 1 to 4 hex digits, scaled to 0..255.
func colorComponent(text: string): int =
  if text.len notin 1..4: return -1
  var value = 0
  for c in text:
    if c notin HexDigits: return -1
    value = value * 16 + parseHexInt($c)
  let maximum = (1 shl (4 * text.len)) - 1
  (value * 255 + maximum div 2) div maximum

# Terminal identity hints follow OpenTUI packages/native/src/terminal.zig
# at c958ac51041445e0ba03ddfa9487d48846f948a5 (MIT). Direct replies take precedence.
func atLeast(version: string, major, minor: int): bool =
  let parts = version.split('-')
  let numbers = parts[0].split('.')
  if numbers.len != 3: return
  var values: array[3,int]
  for i,n in numbers:
    if n.len notin 1..9 or not n.allCharsInSet(Digits): return
    values[i] = parseInt(n)
  if values[0] != major: return values[0] > major
  if values[1] != minor: return values[1] > minor
  if values[2] > 0 or parts.len == 1: return true
  parts.len == 3 and parts[1].len > 0 and parts[1].allCharsInSet(Digits) and
    parts[2].len > 1 and parts[2][0] == 'g' and parts[2][1..^1].allCharsInSet(HexDigits)

func wezSixel(version: string): bool =
  let parts = version.split({'-','.','_'})
  if parts.len < 3 or parts[0].len != 8 or parts[1].len != 6 or parts[2].len != 8 or
      not parts[0].allCharsInSet(Digits) or not parts[1].allCharsInSet(Digits) or
      not parts[2].allCharsInSet(HexDigits) or "" in parts: return
  let date = parseInt(parts[0])
  let time = parseInt(parts[1])
  if date < 20200620 or time div 10000 > 23 or time div 100 mod 100 > 59 or time mod 100 > 59: return
  let month = date div 100 mod 100
  month in 1..12 and date mod 100 in 1..getDaysInMonth(Month(month),date div 10000)

func tmuxGraphemes(version: string): bool =
  let release = if version.startsWith("next-"): version[5..^1] else: version
  let dot = release.find('.')
  if dot notin 1..9 or not release[0..<dot].allCharsInSet(Digits): return
  var stop = dot+1
  while stop < release.len and release[stop] in Digits: inc stop
  if stop-dot notin 2..10: return
  let major = parseInt(release[0..<dot])
  major > 3 or (major == 3 and parseInt(release[dot+1..<stop]) >= 6)

func widthMethod*(c: TerminalCapabilities): WidthMethod =
  ## The terminal's advertised width behavior. Measurement remains application-owned.
  if c.widthOverride.isSome: return c.widthOverride.get
  let known = c.version.len > 0
  let name = if known: c.terminalName.toLowerAscii else: c.envName
  let version = if known: c.terminalVersion else: c.envVersion
  if c.multiplexer == "tmux":
    if known or c.widthMode.isNone:
      if name == "tmux" and tmuxGraphemes(version): return WidthMethod.Unicode
      return WidthMethod.Wcwidth
  elif c.multiplexer != "": return WidthMethod.Wcwidth
  if c.widthMode.isSome:
    if c.widthMode.get in [0,4] and name notin ["kitty","iterm2"]: return WidthMethod.Wcwidth
  elif name in ["xterm","xterm.js","vte"]: return WidthMethod.Wcwidth
  if name == "libghostty" or (name == "ghostty" and version.atLeast(1,3)):
    return WidthMethod.UnicodeWide
  WidthMethod.Unicode

proc widthProbeSequence*(c: var TerminalCapabilities): string =
  ## Only on a fresh alternate screen with at least three rows. Request a startup
  ## cursor report, then probe explicit width and scale on row two. DA1 ends the probe.
  if c.explicitDisabled: return
  c.probePending = 3
  c.firstProbe = 0
  "\e[6n\e[s\e[2H\e]66;w=1; \e\\\e[6n\e[2H\e]66;s=2; \e\\\e[6n\e[u\e[c"

proc refreshGraphics(c: var TerminalCapabilities) =
  let name = c.terminalName.toLowerAscii
  let endpoint = not c.graphicsDisabled and c.multiplexer == ""
  c.kittyGraphics = endpoint and (c.kittyProbed or name in ["kitty","ghostty"])
  c.sixel = endpoint and (c.sixelProbed or (name == "foot" and c.terminalVersion.atLeast(1,2)) or
    (name == "wezterm" and wezSixel(c.terminalVersion)))

proc identify(c: var TerminalCapabilities, value: string) =
  if value == "": return
  c.version = value
  let split = value.find({' ','('})
  c.terminalName = if split < 0: value else: value[0..<split]
  c.terminalVersion = if split < 0: "" else: value[split+1..^1].strip(chars = {' ',')'})
  let name = c.terminalName.toLowerAscii
  if name in ["tmux","zellij","screen"]: c.multiplexer = name
  if name == "zellij":
    c.zellij = true
    if c.notificationRank < 3: c.notification = NotificationProtocol.Disabled
  if name == "tmux": c.focusTracking = true
  if name == "kitty" and c.kittyKeyboard.isNone: c.kittyKeyboard = some(0)
  c.osc52 = c.osc52Confirmed or name in ["kitty","ghostty","foot","iterm2","wezterm","tmux"]
  c.hyperlinks = not c.noLinks and name in ["kitty","ghostty","foot","iterm2","wezterm",
    "tmux","terminology","xterm.js","rex","vte","alacritty"]
  c.explicitCursorPositioning = name in ["tmux","alacritty"]
  c.trueColor = c.multiplexer != "screen" and (c.rgbProbed or name in
    ["kitty","ghostty","foot","iterm2","wezterm","tmux","xterm"])
  if c.trueColor: c.colorDepth = ColorDepth.TrueColor
  if not c.explicitDisabled and c.multiplexer == "":
    if name == "kitty" and c.terminalVersion.atLeast(0,40):
      c.explicitWidth = true
      c.scaledText = true
    elif name == "foot" and c.terminalVersion.atLeast(1,21): c.explicitWidth = true
  c.refreshGraphics()
  let protocol = byTerminal(c.terminalName)
  if protocol != NotificationProtocol.Disabled: c.choose(protocol,1)

proc applyReply*(capabilities: var TerminalCapabilities, reply: string): bool =
  ## Records what one raw reply says. Returns true for the DA1 reply that ends a query; other
  ## and unknown replies return false.
  if reply.len < 3: return
  if reply.startsWith("\e[?") and reply.endsWith("c"):
    let fields = reply[3..^2].split(';')
    if not reply[3..^2].allCharsInSet(Digits + {';'}): return
    capabilities.probePending = 0
    if fields.len > 1 and "4" in fields[1..^1]:
      capabilities.sixelProbed = true
      capabilities.refreshGraphics()
    return true
  if reply.startsWith("\e[?") and reply.endsWith("$y"):
    let parts = reply[3..^3].split(';')
    if parts.len != 2 or parts[1] notin ["0", "1", "2", "3", "4"]: return
    let enabled = parts[1] in ["1", "2", "3"]
    case parts[0]
    of "1004": capabilities.focusTracking = enabled
    of "1016": capabilities.sgrPixels = parts[1] == "2"
    of "2004": capabilities.bracketedPaste = enabled
    of "2026": capabilities.synchronizedOutput = enabled
    of "2027":
      capabilities.unicodeMode = enabled
      capabilities.widthMode = some(ord(parts[1][0])-ord('0'))
    of "2031": capabilities.themeUpdates = enabled
    else: discard
  elif reply.startsWith("\eP1+r"):
    let fields = reply.stringBody[3..^1].split('=', 1)
    if fields.len == 2 and (fields[1].len == 0 or fields[1].len mod 2 != 0 or
        not fields[1].allCharsInSet(HexDigits)): return
    case fields[0].toLowerAscii
    of "4d73":
      if fields.len == 2:
        capabilities.osc52Confirmed = true
        capabilities.osc52 = true
    of "524742", "5463":
      capabilities.rgbProbed = true
      if capabilities.multiplexer != "screen":
        capabilities.trueColor = true
        capabilities.colorDepth = ColorDepth.TrueColor
    else: discard
  elif reply.startsWith("\e[") and reply.endsWith("R"):
    let parts = reply[2..^2].split(';')
    if parts.len == 2:
      try:
        let y = parseInt(parts[0])
        let x = parseInt(parts[1])
        if x in 1..MaxCoordinate and y in 1..MaxCoordinate:
          if capabilities.probePending == 3 or capabilities.probePending == 0:
            capabilities.cursor = some(initPosition(x-1,y-1))
            if capabilities.probePending == 3: dec capabilities.probePending
          elif y == 2 and x <= 3:
            dec capabilities.probePending
            if capabilities.probePending == 1: capabilities.firstProbe = x
            elif capabilities.firstProbe == 2 and x >= 2:
              capabilities.explicitWidth = true
              capabilities.scaledText = x == 3
      except ValueError: discard
  elif reply.startsWith("\e[?2;0;") and reply.endsWith("S"):
    let parts = reply[7..^2].split(';')
    if parts.len == 2:
      try:
        let w = parseInt(parts[0])
        let h = parseInt(parts[1])
        if w in 1..MaxCoordinate and h in 1..MaxCoordinate:
          capabilities.sixelSize = some(initSize(w,h))
          capabilities.sixelProbed = true
          capabilities.refreshGraphics()
      except ValueError: discard
  elif reply.startsWith("\e]99;"):
    let data = reply.stringBody
    if ("i=canopy-notifications" in data or "i=opentui-notifications" in data) and
        "p=?" in data and "title" in data: capabilities.choose(NotificationProtocol.Osc99, 3)
  elif reply.startsWith("\e]1337;Capabilities="):
    let data = reply.stringBody[18..^1]
    var i = 0
    while i < data.len and data[i] in Letters + Digits:
      let start = i
      inc i
      while i < data.len and data[i] in {'a'..'z'}: inc i
      if data[start..<i] == "No": capabilities.choose(NotificationProtocol.Osc9, 2)
  elif reply.startsWith("\e]7501;"):
    if reply.stringBody[5..^1].split(':', 1)[0].strip == "?": capabilities.programStatus = true
  elif reply.startsWith("\e[?") and reply.endsWith("u"):
    try: capabilities.kittyKeyboard = some(parseInt(reply[3..^2]))
    except ValueError: discard
  elif reply.startsWith("\e_G"):
    let body = reply.stringBody
    if body.startsWith("Gi=31;") or body.startsWith("Gi=31337;"):
      capabilities.kittyProbed = body.endsWith(";OK")
      capabilities.refreshGraphics()
      if not capabilities.kittyProbed: capabilities.kittyGraphics = false
  elif reply.startsWith("\eP>|"):
    capabilities.identify(reply.stringBody[2..^1])
  elif reply.startsWith("\e]11;"):
    let body = reply.stringBody
    var parts: seq[string]
    if body.startsWith("11;rgb:"): parts = body[7..^1].split('/')
    elif body.len == 10 and body.startsWith("11;#"): parts = @[body[4..5], body[6..7], body[8..9]]
    if parts.len == 3:
      let (r, g, b) = (colorComponent(parts[0]), colorComponent(parts[1]), colorComponent(parts[2]))
      if r >= 0 and g >= 0 and b >= 0:
        capabilities.background = some(rgbColor(r, g, b))

proc queryCapabilities*(input: var Input, queries = AllCapabilityQueries,
    timeoutMs = 100): TerminalCapabilities =
  ## Asks the terminal for `queries`, then waits up to `timeoutMs` for its replies; DA1's reply
  ## ends the wait early. Starts from `fromEnvironment()`. Call it after `input.init()`, so the
  ## replies are not echoed, and before the first frame. Keys typed meanwhile stay queued for
  ## `poll` in order; a reply arriving after the timeout goes to the reply queue, or for a string
  ## reply may decode as Alt keys.
  result = fromEnvironment()
  let sequence = querySequence(queries)
  input.write(sequence)
  let deadline = getMonoTime() + initDuration(milliseconds = timeoutMs)
  input.parser.awaitReplies(true)
  input.parser.queryCursor(CapabilityQuery.Cursor in queries)
  try:
    var done = false
    while not done:
      # Replies after DA1 answer someone else's query, so they stay queued.
      while not done and input.parser.hasReplies:
        done = result.applyReply(input.parser.nextReply.get)
      if done or input.eof: break
      let remaining = (deadline - getMonoTime()).inMilliseconds
      if remaining <= 0: break
      discard input.receive(int(remaining))
    result.complete = done
  finally:
    input.parser.awaitReplies(false)
