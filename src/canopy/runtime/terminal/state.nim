## What the terminal has said about itself (Canopy extension). Import
## `canopy/runtime/terminal/state` explicitly.
##
## A terminal answers queries (colors, clipboard, capabilities) on the same byte stream as keys,
## some time after the query. `TerminalState` is where those answers land: `apply` records one
## raw reply and says in `changed` what it touched. `App.next` feeds it every reply the parser
## queued, so an application reads `app.terminalState` and never sees a reply as an event.
##
## The dark or light rule and the reply forms follow OpenTUI's theme mode detection
## (packages/rust/crates/opentui/src/theme.rs at the commit tools/opentui/README.md pins, MIT);
## tests/fixtures/opentui/theme_mode.json is the oracle.
import std/[base64, options, strutils]

import ../../core/styling/[style, colors]
import ./capabilities
export capabilities, colors, options

type
  ThemeMode* {.pure.} = enum Dark, Light
  TerminalChange* {.pure.} = enum
    ## What one or more replies changed.
    Theme        ## `themeMode`.
    Palette      ## `palette` and the `known` sets.
    Clipboard    ## `clipboard`.
    Capabilities ## `capabilities`.
  TerminalQuery* {.pure.} = enum
    ## What `stateQuerySequence` asks for. DA1 is always sent last, so the end of the answers
    ## is known.
    CursorColor ## OSC 12: the cursor color.
    Foreground  ## OSC 10: the default foreground color.
    Background  ## OSC 11: the default background color, which also gives the theme mode.
    AnsiColors  ## OSC 4 for colors 0..15.
    Clipboard   ## OSC 52: the clipboard's text. Many terminals refuse or ask the user.
    Theme       ## `CSI ? 996 n`: the color scheme the terminal reports.
    Features    ## Everything `queryCapabilities` asks.
  TerminalState* = object
    themeMode*: Option[ThemeMode]
      ## From the terminal's color scheme report, or else from the background color.
    palette*: TerminalPalette
      ## `defaultTerminalPalette` with every color the terminal reported put in. Pass it to
      ## `setTerminalPalette` to blend against the real colors.
    cursorColor*: Option[Rgb]
    foregroundKnown*, backgroundKnown*: bool
    ansiKnown*: set[0..15]
      ## Which `palette` entries the terminal reported.
    clipboard*: Option[string]
      ## The clipboard text of the last OSC 52 reply.
    capabilities*: TerminalCapabilities
    changed*: set[TerminalChange]
      ## What changed since this was last cleared; `App.next` clears it before each poll.
    reported: bool # the theme mode came from a color scheme report, which a color does not override

const AllTerminalQueries* = {TerminalQuery.low..TerminalQuery.high}

func initTerminalState*(capabilities = TerminalCapabilities()): TerminalState =
  TerminalState(palette: defaultTerminalPalette(), capabilities: capabilities)

func themeModeOf*(background: Rgb): ThemeMode =
  ## Light when the brightness `(299 R + 587 G + 114 B) / 1000` is above 128, else dark.
  if int(background[0])*299 + int(background[1])*587 + int(background[2])*114 > 128_000:
    ThemeMode.Light
  else: ThemeMode.Dark

func parseReplyColor*(text: string): Option[Rgb] =
  ## A color as a terminal writes it in an OSC reply: `rgb:R/G/B` or `rgba:R/G/B/A` with 1 to 4
  ## hex digits per channel, scaled to 0..255, or `#rrggbb`. None for anything else.
  func channel(part: string): int =
    if part.len notin 1..4: return -1
    var value = 0
    for c in part:
      if c notin HexDigits: return -1
      value = value*16 + parseHexInt($c)
    let maximum = (1 shl (4*part.len)) - 1
    (value*255 + maximum div 2) div maximum
  var parts: seq[string]
  if text.startsWith("rgb:"): parts = text[4..^1].split('/')
  elif text.startsWith("rgba:"): parts = text[5..^1].split('/')
  elif text.len == 7 and text[0] == '#':
    parts = @[text[1..2], text[3..4], text[5..6]]
  if parts.len notin 3..4: return
  var rgb: Rgb
  for i in 0..2:
    let value = channel(parts[i])
    if value < 0: return
    rgb[i] = uint8(value)
  some(rgb)

func stateQuerySequence*(queries: set[TerminalQuery], transport = Passthrough.Direct): string =
  ## The bytes that ask for `queries`, ending with DA1. Empty for no query.
  if queries == {}: return
  if TerminalQuery.CursorColor in queries: result.add "\e]12;?\e\\"
  if TerminalQuery.Foreground in queries: result.add "\e]10;?\e\\"
  if TerminalQuery.Background in queries: result.add "\e]11;?\e\\"
  if TerminalQuery.AnsiColors in queries:
    for i in 0..15: result.add "\e]4;" & $i & ";?\e\\"
  if TerminalQuery.Clipboard in queries: result.add passthrough("\e]52;c;?\e\\", transport)
  if TerminalQuery.Theme in queries: result.add "\e[?996n"
  if TerminalQuery.Features in queries:
    # Without its own DA1 and without OSC 11, which Background asks.
    let features = querySequence(AllCapabilityQueries - {CapabilityQuery.Background})
    result.add features[0..^4]
  result.add "\e[c"

func clipboardSequence*(text: string): string =
  ## OSC 52: asks the terminal to put `text` on the system clipboard.
  "\e]52;c;" & encode(text) & "\e\\"

func body(reply: string): string =
  result = reply[2..^1]
  if result.endsWith("\e\\"): result.setLen(result.len - 2)
  elif result.endsWith("\a"): result.setLen(result.len - 1)

proc apply*(state: var TerminalState, reply: string): bool =
  ## Records what one raw reply says and adds what it changed to `changed`. Returns true for a
  ## DA1 reply, which ends a query; unknown replies change nothing.
  if reply.startsWith("\e]"):
    let fields = reply.body.split(';')
    if fields.len >= 2 and fields[0] in ["10", "11", "12"]:
      let color = parseReplyColor(fields[1])
      if color.isNone: return
      state.changed.incl TerminalChange.Palette
      if fields[0] == "12": state.cursorColor = color
      elif fields[0] == "10":
        state.palette.fg = color.get; state.foregroundKnown = true
      else:
        state.palette.bg = color.get; state.backgroundKnown = true
        state.capabilities.background = some(rgbColor(color.get))
        state.changed.incl TerminalChange.Capabilities
        if not state.reported:
          let mode = themeModeOf(color.get)
          if state.themeMode != some(mode):
            state.themeMode = some(mode); state.changed.incl TerminalChange.Theme
    elif fields.len >= 3 and fields[0] == "4":
      # One reply may carry several index;color pairs.
      for i in countup(1, fields.len-2, 2):
        let color = parseReplyColor(fields[i+1])
        var index = -1
        try: index = parseInt(fields[i])
        except ValueError: discard
        if color.isSome and index in 0..15:
          state.palette.ansi[index] = color.get; state.ansiKnown.incl index
          state.changed.incl TerminalChange.Palette
    elif fields.len >= 3 and fields[0] == "52":
      try:
        state.clipboard = some(decode(fields[2])); state.changed.incl TerminalChange.Clipboard
      except ValueError: discard
  elif reply in ["\e[?997;1n", "\e[?997;2n"]:
    let mode = if reply[7] == '2': ThemeMode.Light else: ThemeMode.Dark
    state.reported = true
    if state.themeMode != some(mode):
      state.themeMode = some(mode); state.changed.incl TerminalChange.Theme
  else:
    let before = state.capabilities
    result = state.capabilities.applyReply(reply)
    if state.capabilities != before: state.changed.incl TerminalChange.Capabilities
