## What the terminal supports (Canopy extension). Import
## `canopy/runtime/terminal/capabilities` explicitly.
##
## `fromEnvironment` reads environment variables only. `queryCapabilities` asks the terminal and
## is the only call here that does terminal I/O; nothing queries by default.
import std/[options, os, monotimes, times, strutils]

import ../../core/styling/[style, colordepth]
import ../backends/ansi
import ./input
export colordepth

type
  CapabilityQuery* {.pure.} = enum
    ## What `queryCapabilities` asks for. Each adds one query; DA1 is always sent last.
    SynchronizedOutput ## DECRQM for mode 2026.
    KittyKeyboard      ## `CSI ? u`: the Kitty keyboard protocol's current flags.
    KittyGraphics      ## A Kitty graphics query action, which draws nothing.
    Version            ## XTVERSION: the terminal's name and version.
    Background         ## OSC 11: the default background color.
  TerminalCapabilities* = object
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

proc fromEnvironment*(lookup: proc(name: string): string): TerminalCapabilities =
  ## Color depth from `detectColorDepth`; the rest stays unknown, because the environment cannot
  ## prove support for it.
  TerminalCapabilities(colorDepth: detectColorDepth(lookup))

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

proc applyReply*(capabilities: var TerminalCapabilities, reply: string): bool =
  ## Records what one raw reply says. Returns true for the DA1 reply that ends a query; other
  ## and unknown replies return false.
  if reply.startsWith("\e[?") and reply.endsWith("c"): return true
  if reply.startsWith("\e[?2026;") and reply.endsWith("$y"):
    # 1 and 2 are set and reset; 3 is permanently set. 0 and 4 mean unsupported or off for good.
    capabilities.synchronizedOutput = reply[8..^3] in ["1", "2", "3"]
  elif reply.startsWith("\e[?") and reply.endsWith("u"):
    try: capabilities.kittyKeyboard = some(parseInt(reply[3..^2]))
    except ValueError: discard
  elif reply.startsWith("\e_G"):
    let body = reply.stringBody
    capabilities.kittyGraphics = body.startsWith("Gi=31;") and body.endsWith(";OK")
  elif reply.startsWith("\eP>|"):
    capabilities.version = reply.stringBody[2..^1]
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
