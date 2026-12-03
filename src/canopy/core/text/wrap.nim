## Word wrapping and truncation of styled lines: a native port of Ratatui 0.30.2's word wrapper.
## `wrapLine`, `wrap` and `wrappedHeight` all run the same row iterator, so a measured height
## always matches what a paragraph renders.
import std/options
import std/unicode as nimUnicode

import ../layout/geometry
import ../styling/style
import ./index as text
import ./unicode

type WrappedLine* = object
  ## One visual row. `start` is the index, among the source line's styled graphemes (control
  ## clusters excluded), of the row's first grapheme; an empty row gets the index of the next
  ## grapheme. Graphemes dropped by trimming belong to no row.
  graphemes*: seq[StyledGrapheme]
  width*: int
  alignment*: Alignment
  start*: int

proc whitespace(g: StyledGrapheme): bool =
  # Zero-width space breaks lines even though it is not White_Space; no-break space does not,
  # even though it is.
  if g.symbol.len == 1: return g.symbol[0] in {'\t'..'\r', ' '}
  if g.symbol == "​": return true
  if g.symbol == " ": return false
  for r in nimUnicode.runes(g.symbol):
    # Rust char::is_whitespace is Unicode White_Space, including NEL.
    if int(r) notin [9, 10, 11, 12, 13, 32, 0x85, 0xA0, 0x1680, 0x2028, 0x2029, 0x202F, 0x205F,
        0x3000] and int(r) notin 0x2000..0x200A: return false
  true

proc wrappedLine(gs: sink seq[StyledGrapheme], alignment: Alignment, start: int): WrappedLine =
  result = WrappedLine(graphemes: gs, alignment: alignment, start: start)
  for g in result.graphemes: result.width += cellWidth(g.symbol)

proc moveFrom(target, source: var seq[StyledGrapheme]) =
  ## Appends `source` to `target` by moving each grapheme, leaving `source` empty.
  for g in source.mitems: target.add move(g)
  source.setLen(0)

iterator wrappedRows*(line: Line, base: Style, alignment: Alignment, maxWidth: int,
    trim: bool): WrappedLine =
  ## Word-wraps to `maxWidth` cells, always producing at least one row when `maxWidth > 0`. With
  ## `trim`, leading whitespace of a wrapped row is dropped; without it, indentation is preserved.
  ## Graphemes wider than `maxWidth` are skipped, since they can never fit. Callers that need only
  ## the first rows can stop early.
  if maxWidth > 0:
    # `pending` is the row being built, `word` the current word, and `spaces` the run of
    # whitespace between them, held back so it can be dropped at a wrap point. The `*Start`
    # values are the source indices of their first graphemes.
    var pending, word, spaces: seq[StyledGrapheme]
    var pendingStart, wordStart = -1
    var spaceStarts: seq[int]
    var lineWidth, wordWidth, spaceWidth: int
    var previousNonspace = false
    var index = -1
    var emitted = false
    for g in line.styledGraphemes(base):
      inc index
      let isSpace = whitespace(g)
      let w = cellWidth(g.symbol)
      if w > maxWidth: continue
      let wordFound = previousNonspace and isSpace
      let trimmedOverflow = pending.len == 0 and trim and wordWidth + w > maxWidth
      let whitespaceOverflow = pending.len == 0 and trim and spaceWidth + w > maxWidth
      let untrimmedOverflow = pending.len == 0 and not trim and wordWidth + spaceWidth + w > maxWidth
      if wordFound or trimmedOverflow or whitespaceOverflow or untrimmedOverflow:
        if pending.len != 0 or not trim:
          if pending.len == 0 and spaces.len > 0: pendingStart = spaceStarts[0]
          pending.moveFrom spaces
          lineWidth += spaceWidth
        if pending.len == 0 and word.len > 0: pendingStart = wordStart
        pending.moveFrom word
        lineWidth += wordWidth
        spaces.setLen(0)
        spaceStarts.setLen(0)
        spaceWidth = 0
        wordWidth = 0
      if lineWidth >= maxWidth or (w > 0 and lineWidth + spaceWidth + wordWidth >= maxWidth):
        var remaining = max(0, maxWidth-lineWidth)
        let rowStart = if pending.len > 0: pendingStart
          elif spaces.len > 0: spaceStarts[0]
          elif word.len > 0: wordStart
          else: index
        yield wrappedLine(move(pending), alignment, rowStart)
        emitted = true
        pending = @[]
        lineWidth = 0
        var consumed = 0
        while consumed < spaces.len:
          let width = cellWidth(spaces[consumed].symbol)
          if width > remaining: break
          spaceWidth -= width
          remaining -= width
          inc consumed
        if consumed > 0:
          spaces = spaces[consumed..<spaces.len]
          spaceStarts = spaceStarts[consumed..<spaceStarts.len]
        if isSpace and spaces.len == 0: continue
      if isSpace:
        spaceWidth += w
        spaces.add g
        spaceStarts.add index
      else:
        wordWidth += w
        if word.len == 0: wordStart = index
        word.add g
      previousNonspace = not isSpace
    if pending.len == 0 and word.len == 0 and spaces.len > 0 and trim:
      yield wrappedLine(@[], alignment, spaceStarts[0])
      emitted = true
    if pending.len != 0 or not trim:
      if pending.len == 0 and spaces.len > 0: pendingStart = spaceStarts[0]
      pending.moveFrom spaces
    if pending.len == 0 and word.len > 0: pendingStart = wordStart
    pending.moveFrom word
    if pending.len > 0:
      yield wrappedLine(move(pending), alignment, pendingStart)
      emitted = true
    if not emitted: yield wrappedLine(@[], alignment, 0)

proc wrapLine*(line: Line, base: Style, alignment: Alignment, maxWidth: int,
    trim: bool, maxRows = high(int)): seq[WrappedLine] =
  ## Collects `wrappedRows`, stopping after `maxRows` rows; empty when `maxWidth <= 0`.
  if maxRows <= 0: return
  for row in wrappedRows(line, base, alignment, maxWidth, trim):
    result.add row
    if result.len >= maxRows: break

func toLine*(line: WrappedLine): Line =
  ## Rebuilds a `Line`, merging neighbouring graphemes of equal style into one span.
  result.alignment = some(line.alignment)
  for g in line.graphemes:
    if result.spans.len > 0 and result.spans[^1].style == g.style:
      result.spans[^1].content.add g.symbol
    else: result.spans.add initSpan(g.symbol, g.style)

func wrappedHeight*(line: Line, maxWidth: int, trim = true): int =
  ## Rows `line` occupies when wrapped at `maxWidth`; 0 when `maxWidth <= 0`.
  for _ in wrappedRows(line, initStyle(), Alignment.Left, maxWidth, trim): inc result

func wrappedHeight*(text: Text, maxWidth: int, trim = true): int =
  for line in text.lines: result += wrappedHeight(line, maxWidth, trim)

proc wrap*(text: Text, maxWidth: int, trim = true): seq[Line] =
  ## Wraps every line of `text` and returns the rows as lines that keep their styles. The text's
  ## style is patched into each grapheme; alignment comes from the line, then the text.
  for line in text.lines:
    let alignment = line.alignment.get(text.alignment.get(Alignment.Left))
    for row in wrappedRows(line, text.style, alignment, maxWidth, trim): result.add row.toLine

proc truncateLine*(line: Line, base: Style, alignment: Alignment, maxWidth: int,
    horizontalOffset = 0): WrappedLine =
  ## Cuts the line to `maxWidth` cells. `horizontalOffset` scrolls left-aligned content by
  ## replacing the skipped graphemes with empty symbols, keeping styles positioned.
  result.alignment = alignment
  if maxWidth <= 0: return
  var offset = max(0, horizontalOffset)
  for g in line.styledGraphemes(base):
    let w = cellWidth(g.symbol)
    if w > maxWidth: continue
    if result.width + w > maxWidth: break
    var symbol = g.symbol
    if offset != 0 and alignment == Alignment.Left:
      if w > offset:
        # A wide grapheme spanning the offset is retained in full.
        offset = 0
      else:
        offset -= w
        symbol = ""
    result.width += cellWidth(symbol)
    result.graphemes.add StyledGrapheme(symbol: symbol, style: g.style)
