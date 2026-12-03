## Pills and key hints (Canopy extension): text on a filled run with a cap at each end, built as
## spans for a `Line`. The caller chooses the cap glyphs; the library never guesses the terminal
## or font from the environment.
import std/options

import ../../core/styling/style
import ../../core/text/index as text

type
  PillCaps* = object
    ## Glyphs that close each end of a pill, drawn in the fill color on the terminal background.
    ## An empty glyph pads that end with a filled space instead.
    left*, right*: string
  KeyHint* = tuple[key, action: string]

const
  SquareCaps* = PillCaps()
    ## Filled spaces: works with every font.
  RoundCaps* = PillCaps(left: "", right: "")
    ## Powerline half circles. Ghostty, Kitty and WezTerm draw them without a Nerd Font; other
    ## terminals need one.

func cap(glyph: string, fill: Option[Color]): Span =
  if fill.isNone: initSpan(" ")
  elif glyph.len == 0: initSpan(" ", initStyle().withBg(fill.get))
  else: initSpan(glyph, initStyle().withFg(fill.get).withBg(ColorKind.Reset))

func leftCap*(caps: PillCaps, fill: Color): Span = cap(caps.left, some(fill))
  ## The left end of a run filled with `fill`, for runs drawn without `pill`.
func rightCap*(caps: PillCaps, fill: Color): Span = cap(caps.right, some(fill))

func pill*(text: string, style: Style, caps = SquareCaps): seq[Span] =
  ## `text` in `style` with a cap at each end. The fill is the style's background; without one,
  ## both ends are plain spaces, so the pill keeps its width.
  @[cap(caps.left, style.bg), initSpan(text, style), cap(caps.right, style.bg)]

func keyHints*(hints: openArray[KeyHint], keyStyle, textStyle: Style, caps = SquareCaps,
    separator = "  "): seq[Span] =
  ## Help text such as `[enter] send  [ctrl+p] commands`: each key as a pill in `keyStyle`
  ## followed by its action in `textStyle`, with `separator` (in `textStyle`) between hints. A
  ## hint with an empty key shows only its action.
  for i, hint in hints:
    if i > 0: result.add initSpan(separator, textStyle)
    if hint.key.len == 0:
      result.add initSpan(hint.action, textStyle)
    else:
      result.add pill(hint.key, keyStyle, caps)
      if hint.action.len > 0: result.add initSpan(" " & hint.action, textStyle)
